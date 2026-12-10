"""Pair the bot interactively on the Oak host using its loopback API."""

import json
import os
from pathlib import Path
import socket
import subprocess
import sys


def pair():
    # oak ssh expects TLS on TCP. The host's token-authenticated listener uses
    # plain HTTP on loopback. Its /ssh endpoint switches to a guest PTY after 200.
    token = (Path.home() / ".oak/token").read_text().strip()
    with socket.create_connection(("127.0.0.1", 7000), timeout=10) as sock:
        sock.sendall((
            "POST /apps/devsnorte-wa/ssh HTTP/1.1\r\nHost: localhost\r\n"
            f"Authorization: Bearer {token}\r\nContent-Length: 0\r\n\r\n"
        ).encode())
        with sock.makefile("rb") as stream:
            status = stream.readline()
            if status.split()[1:2] != [b"200"]:
                sys.exit(f"Oak could not open the guest terminal: {status.decode().strip()}")
            while stream.readline() not in (b"\r\n", b""):
                pass
            sock.settimeout(240)
            command = ["sh", "-c", "wa-bridge link && echo WA_LINK_COMPLETE || echo WA_LINK_FAILED"]
            sock.sendall(json.dumps({"cmd": command, "rows": 60, "cols": 100}).encode() + b"\n")
            for line in stream:
                if line.strip() == b"WA_LINK_COMPLETE":
                    return
                if line.strip() == b"WA_LINK_FAILED":
                    break
                sys.stdout.buffer.write(line)
                sys.stdout.buffer.flush()
    sys.exit("WhatsApp pairing did not complete. Run again for a fresh QR.")


if __name__ == "__main__":
    pair()
    subprocess.run(
        ["oak", "restart", "devsnorte-wa"],
        env={**os.environ, "OAK_API": "http://127.0.0.1:7000"},
        check=True,
    )
