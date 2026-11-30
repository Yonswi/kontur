"""Unauthenticated Telegram health check through the local MTProto proxy."""
import hashlib
import os
import socket
import struct
import sys
import time

from proxy._aes import Cipher, algorithms, modes
from proxy.utils import RESERVED_CONTINUE, RESERVED_FIRST_BYTES, RESERVED_STARTS

port = int(sys.argv[2])
secret = bytes.fromhex(sys.argv[3])
deadline = time.monotonic() + 6


def stream(key_iv):
    key = hashlib.sha256(key_iv[:32] + secret).digest()
    return Cipher(algorithms.AES(key), modes.CTR(key_iv[32:])).encryptor()


def read_exact(connection, length):
    chunks = bytearray()
    while len(chunks) < length:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError
        connection.settimeout(remaining)
        block = connection.recv(length - len(chunks))
        if not block:
            raise EOFError
        chunks.extend(block)
    return bytes(chunks)


while True:
    header = os.urandom(64)
    if (header[0] not in RESERVED_FIRST_BYTES and header[:4] not in RESERVED_STARTS
            and header[4:8] != RESERVED_CONTINUE):
        break
outbound = stream(header[8:56])
inbound = stream(header[8:56][::-1])
encrypted = outbound.update(header[:56] + b"\xdd" * 4 + struct.pack("<h", 2) + header[62:])
nonce = os.urandom(16)
payload = struct.pack("<QQII", 0, time.time_ns() * (1 << 32) // 1_000_000_000 & ~3,
                      20, 0xBE7E8EF1) + nonce
try:
    with socket.create_connection(("127.0.0.1", port), timeout=2) as wire:
        wire.sendall(header[:56] + encrypted[56:] + outbound.update(struct.pack("<I", len(payload)) + payload))
        size = struct.unpack("<I", inbound.update(read_exact(wire, 4)))[0]
        if not 40 <= size <= 4096:
            sys.exit(1)
        response = inbound.update(read_exact(wire, size))
        sys.exit(0 if response[:8] == bytes(8) and response[20:40] == struct.pack("<I", 0x05162463) + nonce else 1)
except (OSError, EOFError):
    sys.exit(1)
