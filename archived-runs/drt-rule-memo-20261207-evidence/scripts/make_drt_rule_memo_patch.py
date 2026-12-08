#!/usr/bin/env python3
"""Generate an exact, per-maze memoization experiment for tech rule queries."""
import argparse
from pathlib import Path

from make_drt_gc_corner_patch import diff
from make_drt_tail_patch import replace_once

RELATIVE = 'src/drt/src/dr/FlexGridGraph_maze.cpp'

RULE_MEMO = r'''struct RuleMemoKey
{
  int layer;
  frCoord length;
  unsigned char kind;
  unsigned char flags;
  bool operator==(const RuleMemoKey&) const = default;
};

struct RuleMemoEntry
{
  RuleMemoKey key{};
  uint32_t generation = 0;
  bool value = false;
};

class RuleMemo
{
 public:
  void begin(bool trace)
  {
    trace_ = trace;
    requests_ = 0;
    hits_ = 0;
    if (++generation_ == 0) {
      for (auto& entry : entries_) {
        entry.generation = 0;
      }
      ++generation_;
    }
  }

  template <class Fn>
  bool query(const RuleMemoKey& key, Fn&& compute)
  {
    ++requests_;
    const auto raw = (static_cast<uint64_t>(static_cast<uint32_t>(key.layer))
                      * 0x9e3779b97f4a7c15ULL)
                     ^ (static_cast<uint64_t>(static_cast<uint32_t>(key.length))
                        * 0xd1342543de82ef95ULL)
                     ^ (static_cast<uint64_t>(key.kind) << 8) ^ key.flags;
    auto& entry = entries_[raw & (entries_.size() - 1)];
    if (entry.generation == generation_ && entry.key == key) {
      ++hits_;
      return entry.value;
    }
    const bool value = compute();
    entry = RuleMemoEntry{key, generation_, value};
    return value;
  }

  void report() const
  {
    if (trace_) {
      std::fprintf(stderr, "HW2_DRT_RULE_MEMO requests=%llu hits=%llu\\n",
                   requests_, hits_);
    }
  }

 private:
  std::vector<RuleMemoEntry> entries_ = std::vector<RuleMemoEntry>(1u << 12);
  uint32_t generation_ = 0;
  unsigned long long requests_ = 0;
  unsigned long long hits_ = 0;
  bool trace_ = false;
};

thread_local RuleMemo* active_rule_memo = nullptr;

class ScopedRuleMemo
{
 public:
  explicit ScopedRuleMemo(bool trace)
      : previous_(active_rule_memo)
  {
    static const bool enabled = [] {
      const char* value = std::getenv("HW2_DRT_RULE_MEMO");
      return value && value[0] == '1' && value[1] == '\\0';
    }();
    active_rule_memo = nullptr;
    if (enabled) {
      thread_local RuleMemo storage;
      storage.begin(trace);
      active_rule_memo = &storage;
    }
  }
  ~ScopedRuleMemo()
  {
    if (active_rule_memo) {
      active_rule_memo->report();
    }
    active_rule_memo = previous_;
  }

 private:
  RuleMemo* previous_;
};

template <class Fn>
bool queryRuleMemo(unsigned char kind,
                   int layer,
                   frCoord length,
                   unsigned char flags,
                   Fn&& compute)
{
  if (!active_rule_memo) {
    return compute();
  }
  return active_rule_memo->query(
      RuleMemoKey{layer, length, kind, flags}, std::forward<Fn>(compute));
}

'''


def update_source(source):
    source = replace_once(source, '#include <vector>\n', '#include <vector>\n#include <utility>\n')
    source = replace_once(source, 'struct EdgeMemoEntry\n{', RULE_MEMO + 'struct EdgeMemoEntry\n{')
    source = replace_once(
        source,
        '    const ScopedEdgeMemo edge_memo(\n',
        '    const ScopedRuleMemo rule_memo(trace);\n'
        '    const ScopedEdgeMemo edge_memo(\n')
    # Wrap exact technology predicates, keying every scalar argument. NDR is
    # fixed for the lifetime of one maze search, and the memo is reset per try.
    for name, kind, flags_expr in [
        ('isVia2ViaForbiddenLen', 1, '((prev ? 1 : 0) | (curr ? 2 : 0) | (along_x ? 4 : 0))'),
        ('isVia2ViaPRL', 2, '((prev ? 1 : 0) | (curr ? 2 : 0) | (along_x ? 4 : 0))'),
        ('isViaForbiddenTurnLen', 3, '((up ? 1 : 0) | (along_x ? 2 : 0))'),
    ]:
        # Calls use multiline formatting; capture balanced parenthesized calls
        # with a conservative expression scanner and replace only this method's
        # direct getTech() invocation.
        token = f'getTech()->{name}('
        replacements = []
        search_from = 0
        while token in source[search_from:]:
            start = source.index(token, search_from)
            open_paren = start + len(token) - 1
            depth = 0
            end = None
            for i in range(open_paren, len(source)):
                if source[i] == '(':
                    depth += 1
                elif source[i] == ')':
                    depth -= 1
                    if depth == 0:
                        end = i + 1
                        break
            if end is None:
                raise ValueError(f'unclosed {name} call')
            call = source[start:end]
            # Calls have 5 args for via2via, 4 args for turn; parse top-level
            # argument slices so the memo key is derived from source args.
            args_text = call[len(token):-1]
            args, depth, last = [], 0, 0
            for i, ch in enumerate(args_text):
                if ch == '(':
                    depth += 1
                elif ch == ')':
                    depth -= 1
                elif ch == ',' and depth == 0:
                    args.append(args_text[last:i].strip())
                    last = i + 1
            args.append(args_text[last:].strip())
            if name == 'isVia2ViaForbiddenLen':
                if len(args) != 6:
                    raise ValueError(f'{name}: expected six args, got {len(args)}')
                layer, prev, curr, along_x, length, ndr = args
                flags = '((static_cast<unsigned char>(' + prev + ') ? 1 : 0) | '
                flags += '(static_cast<unsigned char>(' + curr + ') ? 2 : 0) | '
                flags += '(static_cast<unsigned char>(' + along_x + ') ? 4 : 0))'
                wrapped = ('queryRuleMemo(' + str(kind) + ', ' + layer + ', ' + length
                           + ', ' + flags + ', [&] { return ' + call + '; })')
            elif name == 'isVia2ViaPRL':
                if len(args) != 5:
                    raise ValueError(f'{name}: expected five args, got {len(args)}')
                layer, prev, curr, along_x, length = args
                flags = '((static_cast<unsigned char>(' + prev + ') ? 1 : 0) | '
                flags += '(static_cast<unsigned char>(' + curr + ') ? 2 : 0) | '
                flags += '(static_cast<unsigned char>(' + along_x + ') ? 4 : 0))'
                wrapped = ('queryRuleMemo(' + str(kind) + ', ' + layer + ', ' + length
                           + ', ' + flags + ', [&] { return ' + call + '; })')
            else:
                if len(args) != 5:
                    raise ValueError(f'{name}: expected five args, got {len(args)}')
                layer, up, along_x, length, ndr = args
                flags = '((static_cast<unsigned char>(' + up + ') ? 1 : 0) | '
                flags += '(static_cast<unsigned char>(' + along_x + ') ? 2 : 0))'
                wrapped = ('queryRuleMemo(' + str(kind) + ', ' + layer + ', ' + length
                           + ', ' + flags + ', [&] { return ' + call + '; })')
            replacements.append((start, end, wrapped))
            search_from = end
        for start, end, wrapped in reversed(replacements):
            source = source[:start] + wrapped + source[end:]
    return source


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, RELATIVE, update_source))
