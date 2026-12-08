#!/usr/bin/env python3
"""Profile only a private OpenROAD child in selected routing log windows."""
import argparse
from bisect import bisect_right
from collections import Counter
import ctypes as c
import errno
import json
import os
from pathlib import Path
import platform
import random
import subprocess
import time


def classify(stack):
    if any('drt::FlexPA::' in frame for frame in stack):
        return 'pin_access'
    for frame in stack:
        if 'drt::FlexGCWorker' in frame:
            return 'rule_check'
        if any(name in frame for name in ('drt::FlexGridGraph::search(',
                                           'drt::FlexGridGraph::expandWavefront(',
                                           'drt::FlexGridGraph::getNextPathCost(',
                                           'drt::FlexWavefrontGrid::operator<(')):
            return 'maze_search'
        if 'drt::FlexDRConnectivityChecker::' in frame:
            return 'connectivity'
    if any('drt::FlexDRWorker::init(' in frame for frame in stack):
        return 'worker_init'
    if any('drt::FlexDR' in frame for frame in stack):
        return 'other_routing'
    if any(frame != '<unresolved>' for frame in stack):
        return 'outside_routing'
    return 'unresolved'


class Symbols:
    def __init__(self, binary):
        with binary.open('rb') as executable:
            header = executable.read(20)
        if header[:6] != b'\x7fELF\x02\x01' or header[16:18] != b'\x02\x00':
            raise ValueError('expected a non-PIE 64-bit ELF')
        output = subprocess.check_output(['nm', '-n', '-S', '-C', '--defined-only', binary], text=True)
        self.ranges = {}
        for line in output.splitlines():
            fields = line.split(maxsplit=3)
            if len(fields) == 4 and fields[2] in ('T', 't', 'W', 'w'):
                start, length = (int(value, 16) for value in fields[:2])
                if length:
                    self.ranges[start] = (start + length, fields[3])
        self.starts = sorted(self.ranges)

    def name(self, address):
        index = bisect_right(self.starts, address) - 1
        if index >= 0:
            end, name = self.ranges[self.starts[index]]
            if address < end:
                return name
        return '<unresolved>'


class Unwinder:
    def __init__(self):
        self.libc = c.CDLL(None, use_errno=True)
        self.arch = c.CDLL('libunwind-x86_64.so.8', mode=c.RTLD_GLOBAL)
        self.remote = c.CDLL('libunwind-ptrace.so.0')

        def bind(library, name, result, *arguments):
            method = getattr(library, name)
            method.restype, method.argtypes = result, arguments
            return method

        ptr = c.c_void_p
        self.ptrace = bind(self.libc, 'ptrace', c.c_long, c.c_ulong, c.c_int, ptr, ptr)
        create_space = bind(self.arch, '_Ux86_64_create_addr_space', ptr, ptr, c.c_int)
        self.destroy_space = bind(self.arch, '_Ux86_64_destroy_addr_space', None, ptr)
        self.create_context = bind(self.remote, '_UPT_create', ptr, c.c_int)
        self.destroy_context = bind(self.remote, '_UPT_destroy', None, ptr)
        self.init_remote = bind(self.arch, '_Ux86_64_init_remote', c.c_int, ptr, ptr, ptr)
        self.get_register = bind(self.arch, '_Ux86_64_get_reg', c.c_int, ptr, c.c_int, ptr)
        self.step = bind(self.arch, '_Ux86_64_step', c.c_int, ptr)
        accessors = c.c_char.in_dll(self.remote, '_UPT_accessors')
        self.space = create_space(c.byref(accessors), 0)
        if not self.space:
            raise RuntimeError('cannot initialize libunwind remote address space')
        self.contexts = {}

    def close(self):
        for ctx in self.contexts.values():
            self.destroy_context(ctx)
        self.destroy_space(self.space)

    def request(self, operation, tid, argument=None):
        if self.ptrace(operation, tid, None, argument) < 0:
            error = c.get_errno()
            raise OSError(error, os.strerror(error))

    def sample(self, task, tid, symbols):
        try:
            self.request(0x4206, tid, 0x100000)  # PTRACE_SEIZE + EXITKILL
            self.request(0x4207, tid)  # PTRACE_INTERRUPT
            deadline = time.monotonic() + 0.25
            while True:
                stopped, status = os.waitpid(tid, os.WNOHANG | 0x40000000)
                if stopped:
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError('timed out pausing private profile child')
                time.sleep(0.0005)
            if not os.WIFSTOPPED(status):
                if tid == task.pid:
                    task.returncode = os.waitstatus_to_exitcode(status)
                return []
            try:
                ctx = self.contexts.get(tid)
                if not ctx:
                    ctx = self.create_context(tid)
                    if not ctx:
                        return []
                    self.contexts[tid] = ctx
                cursor = (c.c_ulong * 127)()  # x86-64 libunwind ABI
                if self.init_remote(c.byref(cursor), self.space, ctx) < 0:
                    return []
                stack = []
                for i in range(48):
                    rip = c.c_ulong()
                    if self.get_register(c.byref(cursor), 16, c.byref(rip)) < 0 or not rip.value:
                        break
                    stack.append(symbols.name(rip.value - (i != 0)))
                    if self.step(c.byref(cursor)) <= 0:
                        break
                return stack
            finally:
                self.request(17, tid)  # PTRACE_DETACH
        except OSError as error:
            if error.errno not in (errno.ESRCH, errno.ECHILD):
                raise
            return []


def runnable(pid):
    for thread in Path(f'/proc/{pid}/task').iterdir():
        try:
            state = (thread / 'stat').read_text().rsplit(')', 1)[1].split()[0]
        except (FileNotFoundError, ProcessLookupError):
            continue
        if state == 'R':
            yield int(thread.name)


def collect(task, logfile, sampler, symbols, marker, duration, max_wait):
    deadline = time.monotonic() + max_wait
    while task.poll() is None and time.monotonic() < deadline:
        if any(marker in row for row in logfile):
            break
        time.sleep(0.1)
    else:
        raise RuntimeError(f'OpenROAD did not reach marker {marker!r}; see its log')

    counts, stacks = Counter(), Counter()
    jitter = random.Random(7)
    started = time.monotonic()
    overhead = 0.0
    while task.poll() is None and time.monotonic() - started < duration:
        before = time.monotonic()
        for tid in list(runnable(task.pid)):
            stack = sampler.sample(task, tid, symbols)
            if stack:
                counts[classify(stack)] += 1
                stacks[tuple(stack)] += 1
            else:
                counts['unwind_failed'] += 1
        overhead += time.monotonic() - before
        time.sleep(jitter.uniform(0.065, 0.105))
    if not counts:
        raise RuntimeError('no runnable stack samples captured')
    return {'marker': marker, 'window_s': time.monotonic() - started,
            'sampler_elapsed_s': overhead, 'samples': sum(counts.values()),
            'by_component': counts, 'stacks': [(n, stack) for stack, n in stacks.most_common()]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('binary', type=Path)
    parser.add_argument('tcl', type=Path)
    parser.add_argument('log', type=Path)
    parser.add_argument('output_dir', type=Path)
    parser.add_argument('--window', action='append', nargs=3, metavar=('NAME', 'MARKER', 'SECONDS'), required=True)
    parser.add_argument('--max-wait', type=float, default=1500)
    args = parser.parse_args()
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        parser.error('requires Linux x86-64 with libunwind')
    binary = args.binary.resolve(strict=True)
    symbols = Symbols(binary)
    sampler = Unwinder()
    with args.log.open('xb') as log, args.log.open() as reader:
        child = subprocess.Popen([binary, '-exit', '-no_init', args.tcl.resolve(strict=True)],
                                 stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        try:
            for name, marker, duration in args.window:
                result = collect(child, reader, sampler, symbols, marker, float(duration), args.max_wait)
                with (args.output_dir / f'{name}.json').open('x') as destination:
                    json.dump(result, destination, indent=2)
                    destination.write('\n')
                print(name, result['by_component'], flush=True)
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait(timeout=4)
            sampler.close()


if __name__ == '__main__':
    main()
