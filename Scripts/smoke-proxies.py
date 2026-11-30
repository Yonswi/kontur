#!/usr/bin/env python3
"""Exercise the packaged proxies on unused loopback ports."""
from contextlib import contextmanager
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import time


@contextmanager
def running(runner, arguments, **extra_env):
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    env = dict(os.environ, MENUBAR_SUPERVISED="1", **extra_env)
    process = subprocess.Popen(
        [runner, *arguments(port)], env=env, stdin=subprocess.PIPE,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.monotonic() + 8
        while True:
            if process.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError(f"Proxy did not listen on {port}, exit={process.poll()}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.25):
                    break
            except ConnectionRefusedError:
                time.sleep(0.1)
        yield process, port
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    with socket.socket() as test:
        test.settimeout(1)
        if test.connect_ex(("127.0.0.1", port)) == 0:
            raise RuntimeError(f"Port {port} remained open after stopping the engine")


def receive_exact(sock, count):
    data = bytearray()
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            raise EOFError("Proxy closed the SOCKS5 connection before replying")
        data.extend(chunk)
    return bytes(data)


def socks_hostname(port, host):
    with socket.create_connection(("127.0.0.1", port), timeout=4) as wire:
        wire.sendall(bytes([5, 1, 0]))
        if receive_exact(wire, 2) != bytes([5, 0]):
            raise RuntimeError("SOCKS5 authentication negotiation failed")
        request = bytes([5, 1, 0, 3, len(host)]) + host + bytes([1, 187])
        wire.sendall(request)
        reply = receive_exact(wire, 4)
        # The reserved hostname cannot resolve, and tpws rejects loopback destinations.
        if reply[0] != 5 or reply[1] == 0:
            raise RuntimeError(f"Unexpected SOCKS5 response: {reply.hex()}")


def main():
    bundle = Path(sys.argv[1]).resolve() / "Contents"
    runner = bundle / "MacOS" / "EngineRunner"
    resources = bundle / "Resources"

    def zapret(port):
        return ["--exec", resources / "tpws", "--socks", "--bind-addr=127.0.0.1",
                f"--port={port}", "--split-pos=1,midsld", "--disorder"]

    with running(runner, zapret) as (process, port):
        try:
            socks_hostname(port, b"kontur-smoke.invalid")
            socks_hostname(port, b"localhost")
        except (OSError, EOFError) as error:
            raise RuntimeError(f"SOCKS5 hostname test failed, tpws exit={process.poll()}") from error
        if process.poll() is not None:
            raise RuntimeError(f"tpws crashed after DNS lookup: {process.returncode}")
    print("Zapret: hostname request twice, process survived, port released", flush=True)

    def telegram(port):
        return [resources / "TG", "--host", "127.0.0.1", "--port", str(port)]

    with running(runner, telegram, MENUBAR_TG_SECRET=secrets.token_hex(16)):
        pass
    print("TG WS Proxy: listener ready, port released", flush=True)


if __name__ == "__main__":
    main()
