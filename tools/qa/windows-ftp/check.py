"""Build upstream ProFTPD on Cygwin and exercise only its local FTP listener."""

import argparse
import contextlib
import ftplib
import hashlib
import io
import json
import os
from pathlib import Path, PureWindowsPath
import secrets
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request


SOURCE_COMMIT = "d06d978448e2f58007873f30ac14ce74873b00ae"
SOURCE_SHA256 = "bed4262b7e2dc5e2e98b2c6793d1fc9732c611be60834bd8b8d3eda601245ac8"
PROFTPD_VERSION = "1.3.9f"
SOURCE_FILENAME = f"proftpd-{PROFTPD_VERSION}-source.tar.gz"
SOURCE_URL = f"https://codeload.github.com/proftpd/proftpd/tar.gz/{SOURCE_COMMIT}"
PROJECT_ORIGIN = (
    "https://raw.githubusercontent.com/thinksyncs/nmap/"
    "ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage"
)
PROFTPD_LICENSE_SHA256 = "391a473d755c29b5326fb726326ff3c37e42512f53a8f5789fc310232150bf80"
PROFILE_LICENSE_SHA256 = "476d02b4fb69b227573aaaa9a3f68fbadb78215cc50d5ceba1cebdbf2d256dd3"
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
BUNDLE = Path(__file__).resolve().parent
EXECUTABLE = Path("bin/proftpd.exe")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def verify(path, digest):
    if sha256(path) != digest:
        raise ValueError(f"SHA-256 mismatch for {path.name}")


def copy_verified(source, target, digest):
    shutil.copyfile(source, target)
    verify(target, digest)


def fetch(destination, url, digest, limit):
    with urllib.request.urlopen(url, timeout=60) as response:
        raw = response.read(limit + 1)
    if len(raw) > limit or hashlib.sha256(raw).hexdigest() != digest:
        raise ValueError(f"Source size or SHA-256 mismatch for {destination.name}")
    destination.write_bytes(raw)


def prepare_assets(assets, self_test, source_tarball):
    local_bundle = self_test or (BUNDLE / "build.json").is_file()
    for filename, digest in PROFILES.items():
        if local_bundle:
            copy_verified(BUNDLE / filename, assets / filename, digest)
        else:
            fetch(assets / filename, f"{PROJECT_ORIGIN}/native/{filename}", digest, 8192)
    if self_test:
        verify(BUNDLE / SOURCE_FILENAME, SOURCE_SHA256)
        verify(BUNDLE / "COPYING.proftpd", PROFTPD_LICENSE_SHA256)
        verify(BUNDLE / "LICENSE.profiles", PROFILE_LICENSE_SHA256)
    elif source_tarball is not None:
        copy_verified(source_tarball, assets / "source.tar.gz", SOURCE_SHA256)
    else:
        fetch(assets / "source.tar.gz", SOURCE_URL, SOURCE_SHA256, 35_000_000)


def checked_executable(path):
    image = path.read_bytes()
    if len(image) < 64 or image[:2] != b"MZ":
        raise ValueError(f"Not a Windows executable: {path}")
    pe_header = int.from_bytes(image[60:64], "little")
    if image[pe_header:pe_header + 6] != b"PE\0\0\x64\x86":
        raise ValueError(f"Not a Windows x64 executable: {path}")
    version = f"ProFTPD Version {PROFTPD_VERSION}".encode("ascii")
    if not any(version + ending in image for ending in (b"\0", b"\n")):
        raise ValueError(f"Windows executable lacks the compiled ProFTPD {PROFTPD_VERSION} version: {path}")
    return hashlib.sha256(image).hexdigest()


def publish_payload(assets, destination):
    sha = checked_executable(assets / "proftpd.exe")
    dependencies = sorted({PureWindowsPath(line.strip()).name.lower()
                           for line in (assets / "runtime-dependencies.txt").read_text(errors="replace").splitlines()
                           if line.strip().lower().endswith(".dll")})
    if "cygwin1.dll" not in dependencies:
        raise RuntimeError("Cygwin did not report a linked runtime for the ProFTPD binary")

    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".ftp-payload-", dir=destination.parent) as scratch:
        stage = Path(scratch) / "ftp-demo"
        (stage / "bin").mkdir(parents=True)
        copy_verified(assets / "proftpd.exe", stage / EXECUTABLE, sha)
        copy_verified(assets / "source.tar.gz", stage / SOURCE_FILENAME, SOURCE_SHA256)
        with tarfile.open(stage / SOURCE_FILENAME, "r:gz") as source:
            license_info = source.getmember(f"proftpd-{SOURCE_COMMIT}/COPYING")
            if not license_info.isfile() or license_info.size > 64_000:
                raise ValueError("Unexpected ProFTPD license in the source archive")
            with source.extractfile(license_info) as license_file:
                (stage / "COPYING.proftpd").write_bytes(license_file.read())
        verify(stage / "COPYING.proftpd", PROFTPD_LICENSE_SHA256)
        if (BUNDLE / "LICENSE.profiles").is_file():
            copy_verified(BUNDLE / "LICENSE.profiles", stage / "LICENSE.profiles", PROFILE_LICENSE_SHA256)
        else:
            fetch(stage / "LICENSE.profiles", f"{PROJECT_ORIGIN}/LICENSE", PROFILE_LICENSE_SHA256, 8192)
        for name, digest in PROFILES.items():
            copy_verified(assets / name, stage / name, digest)
        for name in ("check.py", "foreground.sh", "BUILD.md"):
            shutil.copyfile(BUNDLE / name, stage / name)
        manifest = {
            "proftpd_version": PROFTPD_VERSION,
            "target": "Windows x86_64 / Cygwin",
            "executable": {"file": EXECUTABLE.as_posix(), "sha256": sha},
            "source": {"file": SOURCE_FILENAME, "sha256": SOURCE_SHA256, "commit": SOURCE_COMMIT, "url": SOURCE_URL},
            "profiles": {"origin": f"{PROJECT_ORIGIN}/native", "files": PROFILES},
            "licenses": {"COPYING.proftpd": PROFTPD_LICENSE_SHA256, "LICENSE.profiles": PROFILE_LICENSE_SHA256},
            "linked_dlls": dependencies,
        }
        (stage / "build.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        stage.rename(destination)
    print(f"::notice title=Windows FTP payload::ProFTPD {PROFTPD_VERSION}; binary sha256={sha}; "
          f"linked DLLs={','.join(dependencies)}", flush=True)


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


def exercise(cygwin, assets, *, destination=None, self_test=False, source_tarball=None):
    bash = cygwin / "bin" / "bash.exe"
    cygpath = cygwin / "bin" / "cygpath.exe"
    programs = ("bash", "cygpath", "openssl") if self_test else ("bash", "cygpath", "openssl", "gcc", "make")
    for name in programs:
        dependency = cygwin / "bin" / (name + ".exe")
        if not dependency.is_file():
            raise FileNotFoundError(f"Missing Cygwin prerequisite {dependency}")
    if destination is not None and os.path.lexists(destination):
        raise FileExistsError(f"Choose an unused FTP payload destination: {destination}")
    launcher = Path(__file__).with_name("foreground.sh")
    env = {**os.environ, "HOME": str(assets), "LC_ALL": "C.UTF-8", "BASH_ENV": "/dev/null"}
    env["PATH"] = os.pathsep.join((str(cygwin / "bin"), os.environ.get("PATH", os.defpath)))
    script = subprocess.check_output([cygpath, "-au", launcher], encoding="utf-8", env=env, timeout=10).rstrip("\r\n")
    args = (bash, "--noprofile", "--norc", script)

    def helper(action, *other, data=None, timeout=20):
        run = subprocess.run([*args, action, assets, *other], input=data, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, cwd=assets, env=env, timeout=timeout)
        if run.returncode:
            log = run.stdout.decode(errors="replace").strip()
            raise RuntimeError(f"{action} exited {run.returncode}\n{log}")
        return run.stdout.decode(errors="replace").strip()

    prepare_assets(assets, self_test, source_tarball)
    password = secrets.token_hex(24)
    try:
        if self_test:
            binary = BUNDLE / EXECUTABLE
            manifest = json.loads((BUNDLE / "build.json").read_text(encoding="utf-8"))
            digest = checked_executable(binary)
            if (manifest.get("proftpd_version") != PROFTPD_VERSION or
                    manifest.get("executable") != {"file": EXECUTABLE.as_posix(), "sha256": digest}):
                raise ValueError("Installed ProFTPD does not match its archived build record")
            # Keep the Cygwin program image in its private work directory.
            # Windows Python reads the installed path with native Unicode APIs.
            copy_verified(binary, assets / "proftpd.exe", digest)
            helper("use", digest)
            print(f"::notice title=Installed Windows FTP::ProFTPD {PROFTPD_VERSION}; binary sha256={digest}; "
                  "verified staging copy of the installed Cygwin-linked executable", flush=True)
        else:
            helper("build", SOURCE_COMMIT, timeout=480)
            version = (assets / "version").read_text().strip()
            print(f"::notice title=FTP Cygwin build::{version}, stock source {SOURCE_COMMIT}, sha256={SOURCE_SHA256}",
                  flush=True)
        if destination is not None:
            helper("export")
            publish_payload(assets, destination)
            return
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
        if self_test:
            verify(binary, digest)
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
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--build-payload", type=Path, help="Build a new FTP distribution directory")
    mode.add_argument("--self-test", action="store_true", help="Run the installed ProFTPD binary on loopback")
    parser.add_argument("--source-tarball", type=Path, help="Use a local copy of the exact source when rebuilding")
    args = parser.parse_args()
    if os.name != "nt":
        parser.error("Run this check with Windows CPython")
    if args.self_test and args.source_tarball is not None:
        parser.error("--source-tarball is only used when compiling ProFTPD")
    with tempfile.TemporaryDirectory(prefix="proftpd-qa-") as scratch:
        exercise(args.cygwin_root.resolve(strict=True), Path(scratch), destination=args.build_payload,
                 self_test=args.self_test, source_tarball=args.source_tarball)


if __name__ == "__main__":
    main()
