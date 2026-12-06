"""Build upstream ProFTPD on Cygwin and exercise only its local FTP listener."""

import argparse
import contextlib
import ftplib
import hashlib
import io
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request


SOURCE_COMMIT = "d06d978448e2f58007873f30ac14ce74873b00ae"
SOURCE_SHA256 = "bed4262b7e2dc5e2e98b2c6793d1fc9732c611be60834bd8b8d3eda601245ac8"
PROFILES_ORIGIN = (
    "https://raw.githubusercontent.com/thinksyncs/nmap/"
    "ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/native"
)
PROFILES = {
    "proftpd.conf": "812934c2a0611e34abb18970c0502b0859c4546d56ed0fa6df0b690555039f30",
    "proftpd-normal.conf": "5ecf61a1efce484edd6ca3319b2ae0dcf57d1bcc2b0fca246805f61a0d8e0a9a",
    "proftpd-nepenthes.conf": "8819f5d5b72829969c2ab47c4402f6698ce8040fc3451606d94fb44f31aa1cd3",
}
LOOPBACK = "127.0.0.1"
NORMAL = "220 ProFTPD Server (LocalFTP) [127.0.0.1]"
GREETINGS = {
    "normal": NORMAL,
    "active": "220 Welcome to the ftp service",
    "nepenthes": "220 ---freeFTPd 1.0---warFTPd 1.65---",
    "restored": NORMAL,
}
TRANSFER_BYTES = 65_536


def fetch(destination, url, digest, limit):
    with urllib.request.urlopen(url, timeout=60) as response:
        raw = response.read(limit + 1)
    if len(raw) > limit or hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError(f"Source size or SHA-256 mismatch for {destination.name}")
    destination.write_bytes(raw)


def connect(port):
    client = ftplib.FTP()
    try:
        client.connect(LOOPBACK, port, timeout=5)
        client.set_pasv(True)
        client.trust_server_pasv_ipv4_address = False
    except BaseException:
        client.close()
        raise
    return client


def wait_for_greeting(port, expected, daemon):
    deadline = time.monotonic() + 20
    last = "no control connection"
    while time.monotonic() < deadline and daemon.poll() is None:
        try:
            with connect(port) as client:
                last = client.getwelcome()
            if last == expected:
                return
        except (OSError, ftplib.Error) as error:
            last = str(error)
        time.sleep(0.15)
    raise AssertionError(f"Expected {expected!r}, last result {last!r}, exit={daemon.poll()}")


def retrieve(client):
    output = io.BytesIO()
    client.retrbinary("RETR object.bin", output.write)
    return output.getvalue()


def check_transfers(port, password, daemon, helper):
    previous = None
    with contextlib.ExitStack() as sessions:
        for phase, greeting in GREETINGS.items():
            if phase != "normal":
                helper("select", phase)
            wait_for_greeting(port, greeting, daemon)
            with connect(port) as wrong:
                try:
                    wrong.login("qa", secrets.token_hex(24))
                except ftplib.error_perm as error:
                    if not str(error).startswith("530 "):
                        raise
                else:
                    raise AssertionError("Wrong FTP password accepted")
            with connect(port) as fresh:
                if not fresh.login("qa", password).startswith("230 "):
                    raise AssertionError("Invalid login response")
                if previous is None:
                    held = sessions.enter_context(connect(port))
                    held.login("qa", password)
                elif retrieve(fresh) != previous:
                    raise AssertionError("Data from previous phase was changed")
                payload = secrets.token_bytes(TRANSFER_BYTES)
                fresh.storbinary("STOR object.bin", io.BytesIO(payload))
                if retrieve(fresh) != payload or retrieve(held) != payload:
                    raise AssertionError("New or held control session returned different bytes")
            previous = payload
            digest = hashlib.sha256(payload).hexdigest()
            print(f"::notice title=FTP Cygwin {phase}::port={port}, wrong=530, "
                  f"STOR/RETR={TRANSFER_BYTES}, held=pass, sha256={digest}", flush=True)


def exercise(cygwin, assets):
    bash = cygwin / "bin" / "bash.exe"
    cygpath = cygwin / "bin" / "cygpath.exe"
    for dependency in (bash, cygpath, *(cygwin / "bin" / (name + ".exe")
                                      for name in ("gcc", "make", "openssl"))):
        if not dependency.is_file():
            raise FileNotFoundError(f"Missing Cygwin prerequisite {dependency}")
    launcher = Path(__file__).with_name("foreground.sh")
    env = {**os.environ, "HOME": str(assets), "LC_ALL": "C", "BASH_ENV": "/dev/null"}
    script = subprocess.check_output([cygpath, "-au", launcher], text=True, env=env, timeout=10).strip()
    args = (bash, "--noprofile", "--norc", script)

    def helper(action, *other, data=None, timeout=20):
        run = subprocess.run([*args, action, assets, *other], input=data, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, cwd=assets, env=env, timeout=timeout)
        if run.returncode:
            log = run.stdout.decode(errors="replace").strip()
            raise RuntimeError(f"{action} exited {run.returncode}\n{log}")
        return run.stdout.decode(errors="replace").strip()

    for filename, digest in PROFILES.items():
        fetch(assets / filename, f"{PROFILES_ORIGIN}/{filename}", digest, 8192)
    fetch(assets / "source.tar.gz", f"https://codeload.github.com/proftpd/proftpd/tar.gz/{SOURCE_COMMIT}",
          SOURCE_SHA256, 35_000_000)
    password = secrets.token_hex(24)
    try:
        helper("build", SOURCE_COMMIT, timeout=480)
        version = (assets / "version").read_text().strip()
        print(f"::notice title=FTP Cygwin build::{version}, stock source {SOURCE_COMMIT}, sha256={SOURCE_SHA256}",
              flush=True)
        with socket.socket() as reserved:
            reserved.bind((LOOPBACK, 0))
            port = reserved.getsockname()[1]
        helper("prepare", str(port), data=(password + "\n").encode())
        with (assets / "startup.log").open("wb") as log:
            process = subprocess.Popen([*args, "run", assets], cwd=assets, env=env, stdout=log, stderr=log)
            try:
                check_transfers(port, password, process, helper)
            finally:
                if process.poll() is None:
                    with contextlib.suppress(OSError, RuntimeError, subprocess.SubprocessError):
                        helper("stop", timeout=5)
                    try:
                        process.wait(5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(5)
    except Exception:
        with contextlib.suppress(OSError, RuntimeError, subprocess.SubprocessError):
            print(helper("diagnostics", timeout=5), file=sys.stderr)
        raise
    finally:
        if (assets / "work.path").is_file():
            helper("clean", timeout=15)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cygwin-root", type=Path, required=True)
    args = parser.parse_args()
    if os.name != "nt":
        parser.error("Run this check with Windows CPython")
    with tempfile.TemporaryDirectory(prefix="proftpd-qa-") as scratch:
        exercise(args.cygwin_root.resolve(strict=True), Path(scratch))


if __name__ == "__main__":
    main()
