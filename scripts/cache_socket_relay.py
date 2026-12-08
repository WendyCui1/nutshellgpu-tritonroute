#!/usr/bin/env python3
"""Owner-only Unix socket to the upstream cache over the SSH SOCKS tunnel.

The destination is fixed. TLS is passed through unchanged and Bazel verifies
both TLS and artifact digests. No listener is exposed on a network interface.
"""
import os
import select
import socket
import socketserver
import struct
import sys


def read_exact(sock, n):
    out = b''
    while len(out) < n:
        part = sock.recv(n - len(out))
        if not part:
            raise ConnectionError('SOCKS connection closed')
        out += part
    return out


class Relay(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            with socket.create_connection(('127.0.0.1', 18808), timeout=30) as upstream:
                upstream.sendall(b'\x05\x01\x00')
                if read_exact(upstream, 2) != b'\x05\x00':
                    raise ConnectionError('SOCKS handshake failed')
                host = b'bazel.precisioninno.com'
                upstream.sendall(b'\x05\x01\x00\x03' + bytes([len(host)]) + host + struct.pack('!H', 443))
                reply = read_exact(upstream, 4)
                if reply[:2] != b'\x05\x00':
                    raise ConnectionError('SOCKS connect failed')
                sizes = {1: 4, 4: 16}
                length = read_exact(upstream, 1)[0] if reply[3] == 3 else sizes[reply[3]]
                read_exact(upstream, length + 2)
                self.request.settimeout(30)
                peers = [self.request, upstream]
                while True:
                    ready, _, _ = select.select(peers, [], [], 60)
                    if not ready:
                        break
                    for peer in ready:
                        data = peer.recv(65536)
                        if not data:
                            return
                        (upstream if peer is self.request else self.request).sendall(data)
        except (OSError, ConnectionError) as error:
            print(error, file=sys.stderr, flush=True)


class Server(socketserver.ThreadingUnixStreamServer):
    daemon_threads = True


if __name__ == '__main__':
    path = sys.argv[1]
    os.umask(0o177)
    # Refuse to overwrite an existing socket or any other file.
    with Server(path, Relay) as server:
        try:
            server.serve_forever()
        finally:
            os.unlink(path)
