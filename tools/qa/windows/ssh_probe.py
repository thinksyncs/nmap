"""Exercise the published AsyncSSH application on one owned loopback port."""
import asyncio
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import asyncssh


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def notice(title, value):
    line = json.dumps(value, ensure_ascii=True, separators=(",", ":"))
    print(f"::notice title=Windows SSH {title}::" + line.replace("%", "%25"), flush=True)


def error(exc):
    return {"type": type(exc).__name__, "detail": str(exc)[:450]}


def nmap_data_dir(nmap):
    value = os.environ.get("TEST_NMAP_DATADIR")
    return Path(value).resolve() if value else nmap.parent


def nmap_inventory(nmap, port, output):
    xml_file = output.resolve()
    args = [str(nmap)]
    data = nmap_data_dir(nmap)
    if os.environ.get("TEST_NMAP_DATADIR") and not (data / "nmap-service-probes").is_file():
        raise ValueError("Provided Nmap data directory has no nmap-service-probes")
    if (data / "nmap-service-probes").is_file():
        args.extend(["--datadir", str(data)])
    args.extend(["--unprivileged", "-sT", "-Pn", "-n", "-sV", "--version-intensity", "7",
                 "-p", str(port), "-oX", xml_file.name, "127.0.0.1"])
    run = subprocess.run(args, cwd=xml_file.parent, capture_output=True, timeout=120)
    if run.returncode:
        tail = run.stderr.decode(errors="replace").strip().splitlines()
        raise RuntimeError(f"Nmap exit {run.returncode}: {tail[-1] if tail else 'no diagnostic'}")
    root = ET.parse(xml_file).getroot()
    hosts, ports = root.findall("host"), root.findall("host/ports/port")
    if (root.find("runstats/finished").get("exit") != "success" or len(hosts) != 1 or len(ports) != 1
            or hosts[0].find("address").get("addr") != "127.0.0.1"
            or ports[0].get("portid") != str(port) or ports[0].get("protocol") != "tcp"
            or ports[0].find("state").get("state") != "open"):
        raise RuntimeError("Nmap did not inventory the intended open loopback port")
    svc = ports[0].find("service")
    if svc is None or svc.get("method") != "probed" or svc.get("name") != "ssh":
        return {"outcome": "inconclusive", "service": {} if svc is None else svc.attrib}
    return {"outcome": "observed", "product": svc.get("product"), "version": svc.get("version"),
            "confidence": svc.get("conf"), "xml_sha256": digest(xml_file), "nmap_version": root.get("version")}


async def observe(phase, mode, port, host, client, wrong, directory, previous, nmap, out):
    def connect(pin, identity):
        return asyncssh.connect("127.0.0.1", port=port, username="demo", config=None,
                                known_hosts=([pin.convert_to_public()], [], []),
                                client_keys=[identity], client_certs=[], agent_path=None,
                                x509_trusted_certs=None, x509_trusted_cert_paths=[],
                                gss_auth=False, gss_kex=False, preferred_auth="publickey",
                                connect_timeout=6, login_timeout=6)

    facts = {}
    try:
        async with connect(host, client) as conn:
            banner = conn.get_extra_info("server_version")
            result = await conn.run("status", check=True, timeout=6)
            expected = ("SSH-2.0-SSHTroll" if mode == "active" else f"SSH-2.0-AsyncSSH_{asyncssh.__version__}")
            facts["ssh"] = {"outcome": "pass" if banner == expected and result.stdout == "ready\n" and not result.stderr else "fail",
                            "identification": banner, "status_reply": result.stdout.strip()}
    except Exception as exc:
        facts["ssh"] = {"outcome": "error", **error(exc)}
    for label, pin, key, expected_error in (
            ("unknown_client_key", host, wrong, asyncssh.PermissionDenied),
            ("wrong_host_pin", wrong, client, asyncssh.HostKeyNotVerifiable)):
        try:
            async with connect(pin, key):
                facts[label] = {"outcome": "fail", "reason": "Unexpectedly accepted"}
        except expected_error as exc:
            facts[label] = {"outcome": "pass", "type": type(exc).__name__}
        except Exception as exc:
            facts[label] = {"outcome": "error", **error(exc)}

    data = phase.encode("ascii") + b"\x00" + bytes(range(256)) * 16
    latest = previous
    stage = "start SFTP"
    try:
        async with connect(host, client) as conn, conn.start_sftp_client() as sftp:
            if previous is not None:
                stage = "read previous phase"
                async with sftp.open("/sample.bin", "rb") as stream:
                    if await stream.read() != previous:
                        raise ValueError("Previous phase's binary data changed")
            stage = "open/write binary file"
            async with sftp.open("/sample.bin", "wb") as stream:
                await stream.write(data)
        stage = "read after reconnect"
        async with connect(host, client) as conn, conn.start_sftp_client() as sftp:
            async with sftp.open("/sample.bin", "rb") as stream:
                if await stream.read() != data or (directory / "sample.bin").read_bytes() != data:
                    raise ValueError("SFTP and backing file did not contain the uploaded binary data")
        latest = data
        facts["sftp"] = {"outcome": "pass", "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                         "matched_after_reconnect": True, "verified_previous_phase": previous is not None}
    except Exception as exc:
        facts["sftp"] = {"outcome": "fail", "stage": stage, **error(exc)}
    if nmap:
        try:
            facts["nmap"] = await asyncio.to_thread(nmap_inventory, nmap, port, out / f"{phase}.xml")
        except Exception as exc:
            facts["nmap"] = {"outcome": "error", **error(exc)}
    else:
        facts["nmap"] = {"outcome": "not_run", "reason": "TEST_NMAP not provided"}
    return facts, latest


async def start_listener(api, port, host, client, directory, mode):
    # Windows may take a moment to release the previous listener. Never change
    # the port between phases or make requests to an unknown listener.
    for attempt in range(10):
        try:
            return await api.start_service(port, host, client.convert_to_public(), directory, mode)
        except OSError as exc:
            if not port or getattr(exc, "winerror", None) != 10048 or attempt == 9:
                raise
            await asyncio.sleep(0.5)


async def main(demo, out):
    source = demo / "camouflage" / "ssh_service.py"
    source_hash = digest(source)
    if source_hash != "42d3426fbce19e18703263eb1df6948b018efa72cc114ef56ff21197511802fc":
        raise ValueError("Service source differs from the released ZIP")
    spec = importlib.util.spec_from_file_location("released_ssh_service", source)
    api = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(api)
    nmap = Path(os.environ["TEST_NMAP"]).resolve() if os.environ.get("TEST_NMAP") else None
    host, client, wrong = (asyncssh.generate_private_key("ssh-ed25519") for _ in range(3))
    report = {"platform": platform.system(), "os_version": platform.version(), "python": platform.python_version(),
              "asyncssh": asyncssh.__version__, "release_source_sha256": source_hash, "host_key_fingerprint": host.get_fingerprint(),
              "has_O_NOFOLLOW": hasattr(os, "O_NOFOLLOW"), "has_O_NONBLOCK": hasattr(os, "O_NONBLOCK"), "phases": {}}
    if nmap and nmap.is_file():
        report["nmap_exe_sha256"] = digest(nmap)
        probes = nmap_data_dir(nmap) / "nmap-service-probes"
        if probes.is_file():
            report["nmap_service_probes_sha256"] = digest(probes)
    port = 0
    latest = None
    with tempfile.TemporaryDirectory(prefix="windows-demo-ssh-files-") as files:
        directory = Path(files)
        for phase, mode in (("normal", "normal"), ("active", "active"), ("restored", "normal")):
            try:
                async with await start_listener(api, port, host, client, directory, mode) as listener:
                    port = listener.get_port()
                    facts, latest = await asyncio.wait_for(
                        observe(phase, mode, port, host, client, wrong, directory, latest, nmap, out), 180)
                facts["port"] = port
            except Exception as exc:
                facts = {"listener_or_phase_error": error(exc)}
            report["phases"][phase] = facts
            notice(phase, facts)
    apps_pass = all(all(facts.get(k, {}).get("outcome") == "pass"
                        for k in ("ssh", "unknown_client_key", "wrong_host_pin", "sftp"))
                    for facts in report["phases"].values())
    expected_products = {"normal": "AsyncSSH sshd", "active": "SSHTroll ssh honeypot", "restored": "AsyncSSH sshd"}
    report["application"] = "pass" if apps_pass else "fail"
    if nmap:
        report["inventory"] = "pass" if all(report["phases"][p].get("nmap", {}).get("product") == product
                                           for p, product in expected_products.items()) else "fail_or_inconclusive"
    else:
        report["inventory"] = "not_run"
    report["outcome"] = "pass" if apps_pass and report["inventory"] in ("pass", "not_run") else "fail"
    (out / "summary.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    notice("result", {key: report[key] for key in ("application", "inventory", "outcome", "has_O_NOFOLLOW", "has_O_NONBLOCK")})
    return 0 if report["outcome"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main(Path(sys.argv[1]), Path(sys.argv[2]))))
