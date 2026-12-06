"""Disposable Windows/Cygwin ProFTPD trial. Clients only connect to IPv4 loopback."""
import contextlib
import ftplib
import hashlib
import io
import lzma
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
LOOP = "127.0.0.1"
SOURCE = "30eef4d42d9efbc4aafada28130abca993af99a2"
DEB = "https://raw.githubusercontent.com/thinksyncs/nmap/ec950189098c1d0a80d59f267a31c94169a9edf9/camouflage/downloads/service-camouflage_1.6.0_amd64.deb"
FILES = {
    "proftpd.conf": "812934c2a0611e34abb18970c0502b0859c4546d56ed0fa6df0b690555039f30",
    "proftpd-normal.conf": "5ecf61a1efce484edd6ca3319b2ae0dcf57d1bcc2b0fca246805f61a0d8e0a9a",
    "proftpd-nepenthes.conf": "8819f5d5b72829969c2ab47c4402f6698ce8040fc3451606d94fb44f31aa1cd3",
}
PROFILES = {"normal": "220 ProFTPD Server (LocalFTP) [127.0.0.1]",
            "active": "220 Welcome to the ftp service",
            "nepenthes": "220 ---freeFTPd 1.0---warFTPd 1.65---",
            "restored": "220 ProFTPD Server (LocalFTP) [127.0.0.1]"}


def note(title, text, level="notice"):
    value = str(text).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level} title={title}::{value}", flush=True)


def download(url, digest, limit):
    with urllib.request.urlopen(url, timeout=45) as resp:
        raw = resp.read(limit + 1)
    if len(raw) > limit or hashlib.sha256(raw).hexdigest() != digest:
        raise RuntimeError(f"Size/digest mismatch for {url}")
    return raw


def profiles(work, archive):
    if not archive.startswith(b"!<arch>\n"):
        raise ValueError("Expected a Debian ar archive")
    pos = 8
    while pos + 60 <= len(archive):
        head = archive[pos:pos + 60]
        size = int(head[48:58])
        data = pos + 60
        if head[:16].strip().rstrip(b"/") == b"data.tar.xz":
            with tarfile.open(fileobj=io.BytesIO(archive[data:data + size]), mode="r:xz") as tf:
                for name, digest in FILES.items():
                    item = tf.extractfile("./usr/share/service-camouflage/" + name).read()
                    if hashlib.sha256(item).hexdigest() != digest:
                        raise ValueError(f"Different FTP include: {name}")
                    (work / name).write_bytes(item)
            return
        pos = data + size + size % 2
    raise ValueError("Missing data.tar.xz")


def catalog():
    # Inspect the publisher's catalog independently of this job's installed package set.
    url = "https://mirrors.kernel.org/sourceware/cygwin/x86_64/setup.xz"
    try:
        with urllib.request.urlopen(url, timeout=14) as response:
            data = response.read(8_000_001)
        if len(data) > 8_000_000:
            raise ValueError("Unexpected compressed index size")
        text = lzma.decompress(data).decode("utf-8", "replace")
        names = re.findall(r"^@ ([^\r\n]+)", text, re.M)
        if "cygwin" not in names or len(names) < 1000:
            raise ValueError("Incomplete index")
        entries = [name for name in names if "proftpd" in name.lower()]
        note("FTP Cygwin catalog", f"{len(names)} packages, proftpd entries={entries}, setup.xz SHA256={hashlib.sha256(data).hexdigest()}")
    except (OSError, ValueError, lzma.LZMAError) as err:
        note("FTP Cygwin catalog unavailable", f"{url} | {err}", "warning")


def inventory(work, phase, port):
    nmap, db = os.getenv("TEST_NMAP"), os.getenv("TEST_NMAP_DATADIR")
    if not nmap or not db:
        note(f"FTP {phase} inventory unavailable", os.getenv("TEST_NMAP_REASON", "Nmap or its data directory unavailable"), "warning")
        return
    path = work / (phase + ".xml")
    run = subprocess.run([nmap, "--datadir", db, "--unprivileged", "-sT", "-Pn", "-n", "-sV",
                          "--version-intensity", "7", "-p", str(port), "-oX", str(path), LOOP],
                         capture_output=True, timeout=90)
    if run.returncode:
        raise RuntimeError("Nmap exited " + str(run.returncode) + " " + run.stderr.decode(errors="replace")[-320:])
    root = ET.parse(path).getroot()
    hosts = root.findall("host")
    if (len(hosts) != 1 or hosts[0].find("address").get("addr") != LOOP or
            root.find("runstats/finished").get("exit") != "success"):
        raise RuntimeError("Incomplete Nmap observation")
    ports = hosts[0].findall("ports/port")
    if len(ports) != 1 or ports[0].get("portid") != str(port) or ports[0].find("state").get("state") != "open":
        raise RuntimeError("Expected a single open owned FTP port")
    s = ports[0].find("service")
    note("FTP Windows Nmap " + phase, f"port={port}, version={root.get('version')}, service={s.get('name')}, product={s.get('product', '(none)')}, method={s.get('method')}, confidence={s.get('conf')}")


def connect(port):
    f = ftplib.FTP()
    try:
        f.connect(LOOP, port, timeout=6)
        f.set_pasv(True)
        return f
    except BaseException:
        f.close()
        raise


def ready(port, expected, process):
    deadline = time.monotonic() + 18
    seen = "not listening"
    while time.monotonic() < deadline and process.poll() is None:
        try:
            with connect(port) as f:
                seen = f.getwelcome()
                if seen == expected:
                    return
        except (OSError, ftplib.Error) as err:
            seen = str(err)
        time.sleep(0.15)
    raise RuntimeError(f"Expected {expected!r}, last observation {seen!r}, daemon exit {process.poll()}")


def get_data(client):
    out = io.BytesIO()
    client.retrbinary("RETR qa-data.bin", out.write)
    return out.getvalue()


def run(work):
    catalog()
    root = Path(os.environ.get("FTP_CYGWIN_ROOT", r"D:\cygwin-ftp"))
    bash, cygpath = root / "bin/bash.exe", root / "bin/cygpath.exe"
    if not bash.is_file() or not cygpath.is_file():
        raise RuntimeError("Missing isolated Cygwin runtime in " + str(root))
    profiles(work, download(DEB, "12bcdc4be26b0020ef7893826ab9221434086281e50f3abfcf3ce69987593164", 8_000_000))
    if not (root / "usr/sbin/proftpd.exe").is_file():
        raw = download(f"https://codeload.github.com/proftpd/proftpd/tar.gz/{SOURCE}",
                       "61e1383f5b982e1867e0ee87480cd2e87329b3502857b62f9db28d966e60435c", 35_000_000)
        (work / "source.tgz").write_bytes(raw)
    script = subprocess.check_output([cygpath, "-au", HERE / "ftp_cygwin.sh"], text=True).strip()
    args = [str(bash), "--noprofile", "--norc", script]
    env = {**os.environ, "HOME": str(work), "LC_ALL": "C", "BASH_ENV": "/dev/null"}
    def helper(action, *values, data=None, timeout=30):
        result = subprocess.run([*args, action, str(work), *values], input=data,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                cwd=work, env=env, timeout=timeout)
        output = result.stdout.decode(errors="replace").strip()
        if result.returncode:
            raise RuntimeError(f"{action} exit {result.returncode}: {output[-2200:]}")
        return output
    password = secrets.token_hex(22)
    with socket.socket() as listener:
        listener.bind((LOOP, 0))
        port = listener.getsockname()[1]
    info = helper("prepare", str(port), data=(password + "\n").encode(), timeout=900)
    note("FTP Cygwin runtime", info)
    with (work / "daemon-start.log").open("wb") as log:
        proc = subprocess.Popen([*args, "run", str(work)], cwd=work, env=env, stdout=log, stderr=log)
        held = None
        previous = None
        try:
            for phase, expected in PROFILES.items():
                if phase != "normal":
                    helper("select", phase)
                ready(port, expected, proc)
                with connect(port) as wrong:
                    try:
                        wrong.login("qa", secrets.token_hex(24))
                    except ftplib.error_perm as err:
                        if not str(err).startswith("530"):
                            raise
                    else:
                        raise RuntimeError("Invalid FTP password accepted")
                with connect(port) as fresh:
                    login = fresh.login("qa", password)
                    if held is None:
                        held = connect(port)
                        held.login("qa", password)
                    if previous is not None and get_data(fresh) != previous:
                        raise RuntimeError("Previous upload was not retained")
                    payload = secrets.token_bytes(65536)
                    fresh.storbinary("STOR qa-data.bin", io.BytesIO(payload))
                    if get_data(fresh) != payload:
                        raise RuntimeError("Passive round-trip mismatch")
                try:
                    inventory(work, phase, port)
                except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, ET.ParseError) as err:
                    note(f"FTP {phase} inventory failed", err, "warning")
                if get_data(held) != payload:
                    raise RuntimeError("File differs on held authenticated control connection")
                digest = hashlib.sha256(payload).hexdigest()
                note("FTP Windows application " + phase, f"ProFTPD/Cygwin; port={port}; greeting={expected}; login={login[:3]}; wrong=530; STOR/RETR=65536; held=pass; sha256={digest}")
                previous = payload
        except Exception:
            with contextlib.suppress(Exception):
                note("FTP diagnostics", helper("diagnostics"), "warning")
            raise
        finally:
            if held:
                held.close()
            with contextlib.suppress(Exception):
                helper("stop")
            try:
                proc.wait(6)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


if __name__ == "__main__":
    work = Path(tempfile.mkdtemp(prefix="ftp-windows-", dir=os.environ.get("RUNNER_TEMP")))
    try:
        run(work)
    except Exception as err:
        note("FTP Windows Cygwin incomplete", err, "warning")
        sys.exit(1)
    note("FTP Windows Cygwin", f"PASS all four application phases on Windows; evidence={work}")
