"""Record the stock Windows service inventory of this local test fixture."""
import argparse
import asyncio
from contextlib import asynccontextmanager
import hashlib
import importlib
import json
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
from xml.etree import ElementTree

import asyncssh


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "windows-native"))
from check_demo import (HOST, PAYLOAD, create_tls_contexts, notice, relay,
                        reject_wrong_tls_name, require, serve, web_application)

PORTS = {"http": 38980, "https": 39443, "ssh": 38222}
NMAP_VERSION = "7.993"
PROBE_SHA256 = "57cc029b3610a55124e35bf1cb4830010ecf19d678298bafbee2ed8482bb4239"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def observe_stock(exe, data, root, phase, ports):
    # Every port must belong to one of the listeners held by inventory().
    require(ports == PORTS, "The owned loopback ports are unavailable")
    xml = root / f"{phase}.xml"
    argv = [str(exe), "--datadir", str(data), "--unprivileged", "-sT", "-Pn", "-n", "-sV",
            "--version-intensity", "7", "--host-timeout", "90s",
            "-p", ",".join(str(port) for port in ports.values()), "-oX", str(xml), HOST]
    env = {key: value for key, value in os.environ.items() if key.upper() not in {"NMAP_ARGS", "NMAPDIR"}}
    run = subprocess.run(argv, cwd=root, env=env, capture_output=True, timeout=110)
    (root / f"{phase}.stdout.txt").write_bytes(run.stdout)
    (root / f"{phase}.stderr.txt").write_bytes(run.stderr)
    require(run.returncode == 0, f"Nmap exited {run.returncode}")
    result = ElementTree.parse(xml).getroot()
    require(result.get("version") == NMAP_VERSION, "Unexpected Nmap version")
    finished = result.find("runstats/finished")
    require(finished is not None and finished.get("exit") == "success", "Incomplete Nmap result")
    hosts = result.findall("host")
    require(len(hosts) == 1, "Expected exactly one Nmap host result")
    host = hosts[0]
    require(host.find("address").get("addr") == HOST and host.find("status").get("state") == "up",
            "Nmap did not report the owned loopback host as up")
    by_port = {int(node.get("portid")): node for node in host.findall("ports/port")}
    require(set(by_port) == set(ports.values()), "Unexpected Nmap port set")
    rows = {}
    for protocol, port in ports.items():
        node = by_port[port]
        state = node.find("state")
        require(node.get("protocol") == "tcp" and state is not None and state.get("state") == "open",
                f"The {protocol} listener did not remain open")
        service = node.find("service")
        rows[protocol] = {"port": port, "state": "open", "service": dict(service.attrib) if service is not None else {}}
    return {"rows": rows, "xml_sha256": sha256(xml)}


async def app_check(ports, tls, host, client, expected_banner, write):
    http = await asyncio.to_thread(web_application, ports["http"])
    https = await asyncio.to_thread(web_application, ports["https"], tls)
    bad_name = await asyncio.to_thread(reject_wrong_tls_name, ports["https"], tls)
    async with asyncssh.connect(
        HOST, ports["ssh"], username="demo", config=None,
        known_hosts=([host.convert_to_public()], [], []), client_keys=[client], client_certs=[], agent_path=None,
        x509_trusted_certs=None, x509_trusted_cert_paths=[], gss_auth=False, gss_kex=False,
        preferred_auth="publickey", connect_timeout=5, login_timeout=5,
    ) as ssh:
        banner = ssh.get_extra_info("server_version")
        status = await ssh.run("status", check=True, timeout=5)
        require(banner == expected_banner and status.stdout == "ready\n" and not status.stderr,
                f"Unexpected result from authenticated SSH demo: {banner!r}")
        async with ssh.start_sftp_client() as sftp:
            if write:
                async with sftp.open("/sample.bin", "wb") as stream:
                    await stream.write(PAYLOAD)
            async with sftp.open("/sample.bin", "rb") as stream:
                require(await stream.read() == PAYLOAD, "The SFTP fixture changed")
    return {"http_bytes": http["bytes"], "https_bytes": https["bytes"],
            "tls_wrong_host_error": bad_name, "ssh_banner": banner,
            "sftp_bytes": len(PAYLOAD), "sftp_sha256": hashlib.sha256(PAYLOAD).hexdigest()}


@asynccontextmanager
async def nginx_tls(nginx, work, backend_port, trust):
    (work / "logs").mkdir()
    conf = (
        "daemon off;\nworker_processes 1;\npid logs/nginx.pid;\n"
        "error_log logs/error.log notice;\n"
        "events { worker_connections 128; }\n"
        f"stream {{ server {{ listen {HOST}:{PORTS['https']} ssl;\n"
        "ssl_certificate leaf.pem;\nssl_certificate_key leaf-key.pem;\n"
        "ssl_protocols TLSv1.2 TLSv1.3;\n"
        f"proxy_pass {HOST}:{backend_port}; }} }}\n"
    )
    (work / "nginx.conf").write_text(conf, encoding="ascii")
    # Windows Nginx uses its working directory as a prefix. Use the runner's
    # canonical path, since its default TEMP can be an 8.3 alias.
    args = [str(nginx), "-c", "nginx.conf"]
    validation = subprocess.run([*args, "-t"], cwd=work, capture_output=True, text=True, timeout=10)
    require(validation.returncode == 0, f"Nginx stream config failed: {validation.stderr[-850:]}")
    log_path = work / "nginx-stdout.log"
    with log_path.open("wb") as log:
        process = subprocess.Popen(args, cwd=work, stdout=log, stderr=log)
        try:
            deadline = asyncio.get_running_loop().time() + 10
            while process.poll() is None and asyncio.get_running_loop().time() < deadline:
                try:
                    _, writer = await asyncio.wait_for(
                        asyncio.open_connection(HOST, PORTS["https"], ssl=trust, server_hostname=HOST), 2
                    )
                except (OSError, TimeoutError):
                    await asyncio.sleep(0.2)
                else:
                    writer.close()
                    await writer.wait_closed()
                    break
            else:
                detail = log_path.read_text(encoding="utf-8", errors="replace")
                nginx_log = work / "logs" / "error.log"
                if nginx_log.is_file():
                    detail += nginx_log.read_text(encoding="utf-8", errors="replace")
                raise RuntimeError(f"Nginx TLS listener did not start: {detail[-1000:]}")
            yield PORTS["https"]
        finally:
            if process.poll() is None:
                try:
                    subprocess.run([*args, "-s", "quit"], cwd=work, capture_output=True, check=False, timeout=8)
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"],
                                   capture_output=True, check=False, timeout=8)
                    process.wait(timeout=8)


async def inventory(adapter, ssh_api, work, out, exe, data, result, nginx):
    context, client_context = create_tls_contexts(work)
    directory = work / "files"
    directory.mkdir()
    host, client = (asyncssh.generate_private_key("ssh-ed25519") for _ in range(2))
    https_listener = nginx_tls(nginx, work, adapter.server_address[1], client_context) if nginx else await asyncio.start_server(
        lambda r, w: relay(r, w, adapter.server_address[1]),
        HOST, PORTS["https"], ssl=context, ssl_handshake_timeout=4,
    )
    async with https_listener as https:
        async with await ssh_api.start_service(PORTS["ssh"], host, client.convert_to_public(), directory, "normal") as ssh:
            https_port = https if nginx else https.sockets[0].getsockname()[1]
            ports = {"http": adapter.server_address[1], "https": https_port, "ssh": ssh.get_port()}
            result["ports"] = ports
            result["tls_sha256"] = hashlib.sha256(
                ssl.PEM_cert_to_DER_cert((work / "leaf.pem").read_text(encoding="ascii"))
            ).hexdigest()
            result["ssh_host_key"] = host.get_fingerprint()
            for phase in ("normal", "active", "restored"):
                mode = "active" if phase == "active" else "normal"
                adapter.mode = "dionaea-sip" if mode == "active" else "passthrough"
                version = ssh_api.presentation_options(mode).get("server_version", ())
                ssh.update(server_version=version)
                expected = "SSH-2.0-" + (version or "AsyncSSH_" + asyncssh.__version__)
                evidence = result["phases"][phase] = {}
                evidence["before"] = await asyncio.wait_for(
                    app_check(ports, client_context, host, client, expected, write=phase == "normal"), timeout=15)
                before_metrics = adapter.metrics_snapshot()
                evidence["inventory"] = await asyncio.to_thread(observe_stock, exe, data, out, phase, ports)
                evidence["after"] = await asyncio.wait_for(
                    app_check(ports, client_context, host, client, expected, write=False), timeout=15)
                policy_errors = adapter.metrics_snapshot()["policy_errors"] - before_metrics["policy_errors"]
                evidence["policy_errors"] = policy_errors
                notice(f"stock inventory {phase}", evidence["inventory"])
                notice(f"stock app {phase}", {**evidence["after"], "policy_errors": policy_errors})
                require(policy_errors == 0, f"Lua policy errors during {phase}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--demo", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--nginx", type=Path)
    args = parser.parse_args()
    result = {"passed": False, "nmap": NMAP_VERSION, "phases": {}}
    args.output.mkdir()
    out = args.output.resolve()
    try:
        require(sys.platform == "win32", "Run this fixture on the Windows test VM")
        require(os.environ.get("TEST_NMAP_VERSION") == NMAP_VERSION, "Stock Windows Nmap was not prepared")
        exe = Path(os.environ["TEST_NMAP"]).resolve(strict=True)
        data = Path(os.environ["TEST_NMAP_DATADIR"]).resolve(strict=True)
        result["nmap_sha256"] = sha256(exe)
        result["probe_sha256"] = sha256(data / "nmap-service-probes")
        require(result["probe_sha256"] == PROBE_SHA256, "Stock service-probe file changed")
        nginx = None
        if args.nginx:
            nginx = args.nginx.resolve(strict=True)
            build = subprocess.run([str(nginx), "-V"], capture_output=True, text=True, check=True, timeout=10)
            build_info = build.stdout + build.stderr
            require("--with-stream_ssl_module" in build_info, "Nginx does not provide stream TLS")
            result["tls_terminator"] = build_info.splitlines()[0]
            notice("TLS terminator", {"version": result["tls_terminator"], "sha256": sha256(nginx)})
        demo = args.demo.resolve(strict=True)
        sys.path.insert(0, str(demo / "camouflage"))
        web = importlib.import_module("reference_app")
        proxy = importlib.import_module("adapter")
        ssh_api = importlib.import_module("ssh_service")
        with tempfile.TemporaryDirectory(prefix="demo-inventory-", dir=os.environ["RUNNER_TEMP"]) as scratch:
            with serve(web.ReferenceServer(port=0, presentation="basehttp")) as backend:
                adapter = proxy.AdapterServer(listen_port=PORTS["http"], backend_port=backend,
                                              lua=demo / "liblua" / "lua.exe", mode="dionaea-sip")
                with serve(adapter):
                    asyncio.run(inventory(adapter, ssh_api, Path(scratch), out, exe, data, result, nginx))
        result["passed"] = True
    except Exception as exc:
        result["error"] = f"{type(exc).__name__}: {exc}"
        notice("stock inventory failure", result["error"])
    finally:
        (out / "inventory.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
