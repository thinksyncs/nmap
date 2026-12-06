"""Check the installed loopback demo and save the results of each protocol."""

import argparse
import asyncio
import contextlib
from datetime import datetime, timedelta, timezone
import hashlib
import http.client
import importlib
import ipaddress
import json
from pathlib import Path
import platform
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

import asyncssh
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID


HOST = "127.0.0.1"
HTTP_PORT = 18080
BACKEND_PORT = 18081
HTTPS_PORT = 39443
ORIGIN = "https://client.example.test"
PAYLOAD = bytes(range(256)) * 16


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


@contextlib.contextmanager
def serve(server):
    with server:
        thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            yield server.server_address[1]
        finally:
            server.shutdown()
            thread.join(timeout=2)
            require(not thread.is_alive(), "Loopback server did not stop")


def request(port, method, route, *, tls=None, body=None, headers=None):
    connection = (http.client.HTTPSConnection(HOST, port, context=tls, timeout=4)
                  if tls else http.client.HTTPConnection(HOST, port, timeout=4))
    try:
        connection.request(method, route, body, {"Connection": "close", **(headers or {})})
        response = connection.getresponse()
        return response.status, response.headers, response.read()
    finally:
        connection.close()


def web_application(port, tls=None):
    def exchange(method, route, **options):
        return request(port, method, route, tls=tls, **options)

    status, headers, body = exchange("GET", "/health")
    require((status, headers.get("Server"), body) == (200, "BaseHTTP", b"ok\n"), "Health check failed")
    require(headers.get("Date"), "Health response omitted Date")
    status, headers, _ = exchange("OPTIONS", "/state", headers={
        "Origin": ORIGIN, "Access-Control-Request-Method": "PUT",
        "Access-Control-Request-Headers": "Content-Type",
    })
    require(status == 204 and headers.get("Access-Control-Allow-Origin") == ORIGIN
            and "PUT" in headers.get("Access-Control-Allow-Methods", ""), "CORS preflight failed")
    denied, _, _ = exchange("POST", "/echo", body=PAYLOAD)
    require(denied == 401, "Unauthenticated echo was not denied")
    login, headers, _ = exchange("POST", "/login", body=b'{"username":"alice","password":"local-test-password"}',
                                  headers={"Content-Type": "application/json"})
    cookie = headers.get("Set-Cookie")
    require(login == 200 and cookie, "Authentication failed")
    auth = {"Cookie": cookie.split(";", 1)[0]}
    echo, _, body = exchange("POST", "/echo", body=PAYLOAD, headers=auth)
    require(echo == 200 and body == PAYLOAD, "Authenticated echo did not preserve bytes")
    logout, _, _ = exchange("POST", "/logout", headers=auth)
    revoked, _, _ = exchange("POST", "/echo", body=PAYLOAD, headers=auth)
    require(logout == 200 and revoked == 401, "Logout did not revoke the session")
    return {"port": port, "health_status": 200, "cors_status": 204, "unauthenticated_status": denied,
            "login_status": login, "echo_status": echo, "logout_status": logout, "revoked_status": revoked,
            "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()}


def create_tls_contexts(work):
    now = datetime.now(timezone.utc)
    ca_key = ec.generate_private_key(ec.SECP256R1())
    leaf_key = ec.generate_private_key(ec.SECP256R1())
    ca_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Local demo test CA")])
    leaf_name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")])

    def certificate(subject, public_key):
        return (x509.CertificateBuilder().subject_name(subject).issuer_name(ca_name).public_key(public_key)
                .serial_number(x509.random_serial_number()).not_valid_before(now - timedelta(minutes=5))
                .not_valid_after(now + timedelta(days=1)))

    ca = (certificate(ca_name, ca_key.public_key())
          .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
          .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, False, False), critical=True)
          .add_extension(x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()), critical=False)
          .sign(ca_key, hashes.SHA256()))
    leaf = (certificate(leaf_name, leaf_key.public_key())
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
            .add_extension(x509.KeyUsage(True, False, False, False, False, False, False, False, False), critical=True)
            .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
            .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address(HOST))]), critical=False)
            .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()), critical=False)
            .sign(ca_key, hashes.SHA256()))
    leaf_path = work / "leaf.pem"
    key_path = work / "leaf-key.pem"
    leaf_path.write_bytes(leaf.public_bytes(serialization.Encoding.PEM))
    key_path.write_bytes(leaf_key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                               serialization.NoEncryption()))

    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(leaf_path, key_path)
    client = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    client.load_verify_locations(cadata=ca.public_bytes(serialization.Encoding.PEM).decode("ascii"))
    return server, client


async def relay(reader, writer, backend_port):
    upstream = None
    copies = []

    async def copy(source, target):
        while block := await source.read(65536):
            target.write(block)
            await target.drain()
        if target.can_write_eof():
            target.write_eof()
        else:
            target.close()

    try:
        backend, upstream = await asyncio.wait_for(asyncio.open_connection(HOST, backend_port), timeout=3)
        copies = [asyncio.create_task(copy(reader, upstream)), asyncio.create_task(copy(backend, writer))]
        await asyncio.wait_for(asyncio.gather(*copies), timeout=12)
    except (OSError, TimeoutError):
        pass
    finally:
        for task in copies:
            task.cancel()
        await asyncio.gather(*copies, return_exceptions=True)
        for stream in (upstream, writer):
            if stream is not None:
                stream.close()
                with contextlib.suppress(OSError, TimeoutError):
                    await asyncio.wait_for(stream.wait_closed(), timeout=2)


def reject_wrong_tls_name(port, client):
    try:
        with socket.create_connection((HOST, port), timeout=4) as link:
            with client.wrap_socket(link, server_hostname="wrong.example.invalid"):
                raise RuntimeError("TLS client accepted incorrect server name")
    except ssl.SSLCertVerificationError as exc:
        require(exc.verify_code == 62, f"Unexpected TLS certificate error: {exc.verify_message}")
        return exc.verify_code


async def https_application(backend, work):
    server_context, client_context = create_tls_contexts(work)
    async with await asyncio.start_server(lambda reader, writer: relay(reader, writer, backend), HOST, 0,
                                          ssl=server_context, ssl_handshake_timeout=4) as listener:
        port = listener.sockets[0].getsockname()[1]
        result = await asyncio.to_thread(web_application, port, client_context)
        result["hostname_error"] = await asyncio.to_thread(reject_wrong_tls_name, port, client_context)
        result["verify_private_ca"] = True
        return result


def wait_for_nginx(process, client, work):
    deadline = time.monotonic() + 10
    while process.poll() is None and time.monotonic() < deadline:
        try:
            with socket.create_connection((HOST, HTTPS_PORT), timeout=1) as raw:
                with client.wrap_socket(raw, server_hostname=HOST):
                    return
        except ssl.SSLCertVerificationError:
            raise
        except OSError:
            time.sleep(0.2)
    detail = (work / "nginx-stdout.log").read_text(encoding="utf-8", errors="replace")
    error_log = work / "logs" / "error.log"
    if error_log.is_file():
        detail += error_log.read_text(encoding="utf-8", errors="replace")
    raise RuntimeError(f"Bundled Nginx did not start on {HTTPS_PORT}: {detail[-1000:]}")


def stop_nginx(process, args, work):
    if process.poll() is not None:
        return False
    try:
        subprocess.run([*args, "-s", "quit"], cwd=work, capture_output=True, timeout=8, check=True)
        process.wait(timeout=8)
        return process.returncode == 0
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        if process.poll() is None:
            subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"],
                           capture_output=True, timeout=8, check=False)
            process.wait(timeout=8)
        return False


def bundled_https_application(demo, work):
    require(str(work).isascii(), "Use an ASCII path for the prepared Nginx directory")
    nginx = (work / "nginx.exe").resolve(strict=True)
    nginx_digest = hashlib.sha256(nginx.read_bytes()).hexdigest()
    installed_digest = hashlib.sha256((demo / "nginx" / "nginx.exe").read_bytes()).hexdigest()
    require(nginx_digest == installed_digest, "Prepared Nginx executable differs from the installed bundle")
    config = (work / "nginx-windows.conf").read_bytes()
    require(config == (demo / "nginx-windows.conf").read_bytes(),
            "Prepared Nginx configuration differs from the installed bundle")
    require((work / "logs").is_dir(), "Prepared Nginx directory is missing logs/")
    build = subprocess.run([str(nginx), "-V"], capture_output=True, text=True, timeout=10, check=True)
    build_info = build.stdout + build.stderr
    require("nginx/1.31.10" in build_info and "--with-stream_ssl_module" in build_info,
            "Expected bundled Nginx 1.31.10 with stream TLS")
    credentials = (work / "leaf.pem", work / "leaf-key.pem")
    require(all(not path.exists() and not path.is_symlink() for path in credentials),
            "Use a fresh Nginx test directory without existing certificates or keys")
    try:
        _, client = create_tls_contexts(work)
        args = [str(nginx), "-c", "nginx-windows.conf"]
        valid = subprocess.run([*args, "-t"], cwd=work, capture_output=True, text=True, timeout=10)
        require(valid.returncode == 0, f"Bundled Nginx configuration failed: {valid.stderr[-900:]}")
        with (work / "nginx-stdout.log").open("wb") as log:
            process = subprocess.Popen(args, cwd=work, stdout=log, stderr=log)
            try:
                wait_for_nginx(process, client, work)
                result = web_application(HTTPS_PORT, client)
                result["hostname_error"] = reject_wrong_tls_name(HTTPS_PORT, client)
                try:
                    request(HTTPS_PORT, "GET", "/health", tls=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT))
                except ssl.SSLCertVerificationError as exc:
                    result["untrusted_ca_error"] = exc.verify_code
                else:
                    raise RuntimeError("HTTPS client accepted an untrusted certificate")
            finally:
                graceful = stop_nginx(process, args, work)
    finally:
        for path in credentials:
            path.unlink(missing_ok=True)
    require(graceful, "Bundled Nginx did not shut down using its documented quit command")
    result.update(
        verify_private_ca=True, nginx=build_info.splitlines()[0],
        nginx_sha256=nginx_digest,
        config_sha256=hashlib.sha256(config).hexdigest(),
        http_after_https_bytes=web_application(HTTP_PORT)["bytes"],
        nginx_graceful_shutdown=True,
        exact_installed_nginx_and_configuration=True,
    )
    return result


async def check_ssh_phase(api, host, client, wrong, directory, mode, payload, previous):
    async with await api.start_service(0, host, client.convert_to_public(), directory, mode) as listener:
        port = listener.get_port()

        def connect(pin, credential):
            return asyncssh.connect(
                HOST, port=port, username="demo", config=None, known_hosts=([pin.convert_to_public()], [], []),
                client_keys=[credential], client_certs=[], agent_path=None, x509_trusted_certs=None,
                x509_trusted_cert_paths=[], gss_auth=False, gss_kex=False, preferred_auth="publickey",
                connect_timeout=5, login_timeout=5)

        try:
            async with connect(host, wrong):
                raise RuntimeError("SSH server accepted an unauthorized key")
        except asyncssh.PermissionDenied:
            pass
        try:
            async with connect(wrong, client):
                raise RuntimeError("SSH client accepted an incorrect host key")
        except asyncssh.HostKeyNotVerifiable:
            pass
        async with connect(host, client) as connection:
            result = await connection.run("status", check=True, timeout=5)
            require(result.stdout == "ready\n" and not result.stderr, "Unexpected SSH status response")
            async with connection.start_sftp_client() as sftp:
                await sftp.chdir("/")
                require(await sftp.getcwd() == "/", "SFTP allowed directory could not be selected")
                try:
                    await sftp.chdir("outside")
                    raise RuntimeError("SFTP accepted a directory outside its virtual root")
                except asyncssh.SFTPPermissionDenied:
                    pass
                if previous is not None:
                    async with sftp.open("sample.bin", "rb") as transfer:
                        require(await transfer.read() == previous, "SFTP data changed on service restart")
                async with sftp.open("/sample.bin", "wb") as transfer:
                    await transfer.write(payload)
        async with connect(host, client) as connection, connection.start_sftp_client() as sftp:
            async with sftp.open("/sample.bin", "rb") as transfer:
                require(await transfer.read() == payload, "SFTP contents changed on reconnect")
        require((directory / "sample.bin").read_bytes() == payload, "Local backing file and SFTP data differ")
        return {"mode": mode, "port": port, "status": "ready", "unknown_key_rejected": True,
                "wrong_host_key_rejected": True, "directory_restricted": True,
                "bytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest(),
                "matched_after_reconnect": True, "matched_after_restart": previous is not None}


async def ssh_application(work):
    api = importlib.import_module("ssh_service")
    host, client, wrong = (asyncssh.generate_private_key("ssh-ed25519") for _ in range(3))
    directory = work / "files"
    directory.mkdir()
    results = []
    previous = None
    # Reduce the byte count across modes to verify an existing file is truncated.
    for mode, size in (("normal", 4096), ("active", 3072), ("normal", 2048)):
        payload = PAYLOAD[-size:]
        phases = check_ssh_phase(api, host, client, wrong, directory, mode, payload, previous)
        results.append(await asyncio.wait_for(phases, timeout=35))
        previous = payload
    return results


def notice(name, result):
    data = json.dumps(result, ensure_ascii=True, separators=(",", ":")).replace("%", "%25")
    print(f"::notice title=Windows demo {name}::{data}", flush=True)


def check(results, name, callback):
    try:
        value = callback()
        record = {"passed": True, "checks": value}
    except Exception as exc:
        record = {"passed": False, "error": f"{type(exc).__name__}: {exc}"}
    results[name] = record
    notice(name, record)


def version(lua):
    response = subprocess.run([str(lua), "-v"], capture_output=True, text=True, timeout=5, check=True)
    value = (response.stdout + response.stderr).strip()
    require(value.startswith("Lua 5.4."), f"Expected Lua 5.4, received {value}")
    return {"version": value, "sha256": hashlib.sha256(lua.read_bytes()).hexdigest()}


def driver_records(lua, driver):
    response = subprocess.run([str(lua), "-E", str(driver)], input=b"GET /health HTTP/1.1\r\n",
                              capture_output=True, timeout=5, check=True)
    require(response.stdout == b"PASS\n" and not response.stderr,
            f"Unexpected Lua PASS bytes: {response.stdout[:40]!r}")
    reply = subprocess.run([str(lua), "-E", str(driver)], input=b"OPTIONS sip:test SIP/2.0\r\n",
                           capture_output=True, timeout=5, check=True)
    expected = (b"REPLY\nHTTP/1.0 200 OK\r\nAllow: OPTIONS, GET, HEAD, POST\r\n"
                b"Content-Length: 0\r\nConnection: close\r\n\r\n")
    require(reply.stdout == expected and not reply.stderr,
            f"Unexpected Lua REPLY bytes: {reply.stdout[:40]!r}")
    return {"pass": "LF", "pass_bytes": len(response.stdout), "reply_bytes": len(reply.stdout)}


def policy_pass(adapter):
    # Ordinary HTTP bypasses the candidate check in production. Call the
    # adapter's Lua boundary directly so a silent fallback cannot pass this check.
    require(adapter.decide(b"GET /health HTTP/1.1\r\n") is None, "Lua did not pass a normal HTTP request")
    require(adapter.metrics_snapshot()["policy_errors"] == 0, "Lua PASS record was rejected")
    return {"policy_errors": 0}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--demo", required=True, type=Path)
    parser.add_argument("--lua", required=True, type=Path)
    parser.add_argument("--report", required=True, type=Path)
    parser.add_argument("--bundled-nginx", action="store_true",
                        help="check the installed Windows Nginx and the shipped TLS configuration")
    parser.add_argument("--nginx-directory", type=Path,
                        help="ASCII runtime created by the installed prepare-https.ps1")
    args = parser.parse_args()
    if args.bundled_nginx != (args.nginx_directory is not None):
        parser.error("--bundled-nginx and --nginx-directory must be used together")

    demo = args.demo.resolve()
    application = demo / "camouflage"
    sys.path.insert(0, str(application))
    lua = args.lua.resolve()
    results = {"platform": platform.platform(), "python": platform.python_version(),
               "asyncssh": asyncssh.__version__, "protocols": {}}
    checks = results["protocols"]
    args.report.parent.mkdir(parents=True, exist_ok=True)
    scratch = args.report.parent.resolve() if args.bundled_nginx else None
    with tempfile.TemporaryDirectory(prefix="service-demo-check-", dir=scratch) as directory:
        work = Path(directory).resolve()
        check(checks, "lua_runtime", lambda: version(lua))
        check(checks, "lua_driver", lambda: driver_records(lua, application / "lua" / "decide.lua"))
        try:
            api = importlib.import_module("reference_app")
            proxy = importlib.import_module("adapter")
            backend_port = BACKEND_PORT if args.bundled_nginx else 0
            http_port = HTTP_PORT if args.bundled_nginx else 0
            with serve(api.ReferenceServer(port=backend_port, presentation="basehttp")) as backend:
                adapter = proxy.AdapterServer(listen_port=http_port, backend_port=backend, lua=lua, mode="dionaea-sip")
                with serve(adapter) as frontend:
                    check(checks, "lua_pass", lambda: policy_pass(adapter))
                    check(checks, "http", lambda: web_application(frontend))
                    if args.bundled_nginx:
                        check(checks, "https", lambda: bundled_https_application(
                            demo, args.nginx_directory.resolve(strict=True)))
                    else:
                        check(checks, "https", lambda: asyncio.run(https_application(frontend, work)))
        except Exception as exc:
            checks["web_setup"] = {"passed": False, "error": f"{type(exc).__name__}: {exc}"}
            notice("web_setup", checks["web_setup"])
        check(checks, "ssh_sftp", lambda: asyncio.run(ssh_application(work)))
    results["passed"] = all(record["passed"] for record in checks.values())
    args.report.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    return 0 if results["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
