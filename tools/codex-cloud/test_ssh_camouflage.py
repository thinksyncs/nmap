#!/usr/bin/env python3
"""Measure the native SSH presentation on a single, harness-owned loopback port."""

import asyncio
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import traceback

import asyncssh

from ssh_application_checks import FILE_CONTENTS, check_application
from test_camouflage import PROBES_SHA256, ROOT, digest, parse_scan, require, write_json

sys.path.insert(0, str(ROOT / "camouflage"))
from ssh_service import start_service  # noqa: E402

RUNTIME = ROOT / ".codex-cache/runtime"
NMAP = RUNTIME / "bin/nmap"
DATA = RUNTIME / "share/nmap"
CASES = (("direct", None), ("passthrough", "normal"),
         ("active", "active"), ("restored", None))


def hashes():
    return {str(path.relative_to(ROOT)): digest(path) for path in (
        NMAP, DATA / "nmap-service-probes", DATA / "scripts/script.db",
        ROOT / "camouflage/ssh_service.py", ROOT / "camouflage/requirements-ssh.txt",
        Path(__file__).resolve(), Path(__file__).with_name("ssh_application_checks.py"),
        Path(__file__).with_name("test_camouflage.py"))}


def scan(port, output):
    command = [str(NMAP), "--datadir", str(DATA), "--unprivileged", "-sT", "-Pn",
               "-n", "-sV", "--version-intensity", "7", "-p", str(port),
               "-oX", str(output / "scan.xml"), "127.0.0.1"]
    write_json(output / "command.json", command)
    with (output / "stdout.log").open("w") as out, (output / "stderr.log").open("w") as err:
        run = subprocess.run(command, stdout=out, stderr=err, timeout=120, check=False)
    return parse_scan(output / "scan.xml", (output / "stdout.log").read_text(),
                      (output / "stderr.log").read_text(), run.returncode,
                      expected_port=port)["service_identity"]


async def measure(report, output):
    report["inputs_before"] = hashes()
    require(digest(DATA / "nmap-service-probes") == PROBES_SHA256, "Detector database changed")
    report["engine_source_commit"] = json.loads((RUNTIME / ".build-stamp.json").read_text())["source_commit"]
    host, user, rejected = (asyncssh.generate_private_key("ssh-ed25519") for _ in range(3))
    report["host_key_fingerprint"] = host.get_fingerprint()
    port = 0
    with tempfile.TemporaryDirectory() as directory:
        for name, mode in CASES:
            result = {"condition": name, "status": "incomplete"}
            report["cases"].append(result)
            case_dir = output / name
            case_dir.mkdir()
            async with await start_service(port, host, user.convert_to_public(), directory, mode) as server:
                port = server.get_port()
                result["port"] = port
                result["before"] = await asyncio.wait_for(check_application(
                    port, host, user, rejected, expected_file=FILE_CONTENTS if name != "direct" else None), 30)
                identity = await asyncio.to_thread(scan, port, case_dir)
                result["nmap_service"] = identity
                result["after"] = await asyncio.wait_for(check_application(
                    port, host, user, rejected, expected_file=FILE_CONTENTS), 30)
                expected = "SSHTroll ssh honeypot" if mode == "active" else "AsyncSSH sshd"
                require(identity.get("name") == "ssh" and identity.get("method") == "probed" and
                        identity.get("product") == expected, f"{name}: unexpected classification {identity}")
            result["status"] = "pass"
            write_json(output / "summary.json", report)
            print(f"{name}: {identity['product']}", flush=True)
    require(report["cases"][0]["nmap_service"] == report["cases"][-1]["nmap_service"],
            "Restored classification differs from direct classification")
    report["inputs_after"] = hashes()
    report["inputs_unchanged"] = report["inputs_after"] == report["inputs_before"]
    require(report["inputs_unchanged"], "Experiment inputs changed during measurement")
    report["status"] = "pass"


def main():
    cache = ROOT / ".codex-cache"
    cache.mkdir(exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="ssh-camouflage-", dir=cache))
    report = {"status": "incomplete", "cases": [], "asyncssh_version": asyncssh.__version__,
              "started_at": datetime.now(timezone.utc).isoformat(),
              "scope": "Single loopback AsyncSSH reference service; no measurement of attacker behavior"}
    try:
        asyncio.run(measure(report, output))
    except Exception as exc:
        report.update(status="fail", error=f"{type(exc).__name__}: {exc}")
        traceback.print_exc()
    finally:
        report["finished_at"] = datetime.now(timezone.utc).isoformat()
        write_json(output / "summary.json", report)
        print(f"{report['status']}: {output / 'summary.json'}", flush=True)
    return 0 if report["status"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(main())
