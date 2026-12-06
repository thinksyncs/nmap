"""Native Windows QA for the released demo. All service endpoints are loopback."""
import contextlib
import hashlib
import http.client
import os
from pathlib import Path
import platform
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

FILES = Path(__file__).resolve().parent
LOOPBACK = "127.0.0.1"
PY = [sys.executable, "-I", "-B"]

def event(title, value, level="notice"):
    data = str(value).replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    print(f"::{level} title={title}::{data}", flush=True)

def run(args, cwd, *, env=None, timeout=70, data=None, check=True):
    result = subprocess.run([str(arg) for arg in args], cwd=cwd, env=env, input=data,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    if check and result.returncode:
        detail = (result.stderr or result.stdout)[-1400:].decode(errors="replace")
        raise RuntimeError(f"{Path(args[0]).name} exited {result.returncode}: {detail}")
    return result

def program(name, candidates=()):
    found = shutil.which(name)
    if found:
        return Path(found)
    return next((Path(p) for p in candidates if Path(p).is_file()), None)

def build_lua(demo, work):
    sources = sorted(p for p in (demo / "liblua").glob("*.c") if p.name != "luac.c")
    if not any(p.name == "lua.c" for p in sources) or len(sources) < 25:
        raise RuntimeError("The release directory lacks bundled Lua C sources")
    exe = work / "lua.exe"
    candidates = [r"C:\mingw64\bin\gcc.exe", r"C:\msys64\mingw64\bin\gcc.exe",
                  r"C:\msys64\ucrt64\bin\gcc.exe"]
    default = shutil.which("gcc.exe")
    if default:
        candidates.insert(0, default)
    for candidate in dict.fromkeys(candidates):
        if not Path(candidate).is_file():
            continue
        target = run([candidate, "-dumpmachine"], work, check=False).stdout.decode().strip()
        if "mingw" in target.lower() and "x86_64" in target.lower():
            run([candidate, "-std=gnu99", "-O1", "-DLUA_COMPAT_5_3", *sources, "-o", exe],
                work, timeout=175)
            return exe, f"MinGW GCC {target}, native single executable from {len(sources)} unchanged release files"
    env = dict(os.environ)
    compiler = shutil.which("cl.exe")
    if not compiler:
        pf = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
        finder = Path(pf) / "Microsoft Visual Studio/Installer/vswhere.exe"
        vs = run([finder, "-latest", "-products", "*", "-requires",
                  "Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath"],
                 work).stdout.decode("utf-8-sig", errors="replace").strip()
        vcvars = Path(vs) / "VC/Auxiliary/Build/vcvars64.bat"
        if not vcvars.is_file():
            raise RuntimeError("No native x64 MinGW GCC or installed x64 MSVC toolchain")
        (work / "vc-env.cmd").write_text(f'@echo off\ncall "{vcvars}" >nul || exit /b 1\nset\n',
                                          encoding="mbcs")
        raw = run([os.environ["ComSpec"], "/d", "/c", "vc-env.cmd"], work).stdout.decode("mbcs")
        for line in raw.splitlines():
            key, sep, value = line.partition("=")
            if sep and key:
                env[key.upper()] = value
        compiler = shutil.which("cl.exe", path=env.get("PATH"))
    if not compiler:
        raise RuntimeError("MSVC environment lacks cl.exe")
    run([compiler, "/nologo", "/TC", "/O1", "/std:c11", "/D_CRT_SECURE_NO_WARNINGS",
         "/DLUA_COMPAT_5_3", *sources, f"/Fe{exe}"], work, env=env, timeout=175)
    return exe, f"MSVC x64, native single executable from {len(sources)} unchanged release files"

def certs(work):
    openssl = program("openssl.exe", [r"C:\Program Files\Git\usr\bin\openssl.exe",
                                     r"C:\Program Files\OpenSSL-Win64\bin\openssl.exe"])
    if not openssl:
        raise RuntimeError("OpenSSL CLI unavailable for the disposable certificate")
    conf = work / "test-cert.cnf"
    conf.write_text("""[req]
prompt=no
distinguished_name=subject
[subject]
CN=Windows-loopback-CA
[ca]
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign,cRLSign
[server]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1,DNS:win.demo.invalid
""", encoding="ascii")
    run([openssl, "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
         "-config", conf, "-extensions", "ca", "-keyout", "ca.key", "-out", "ca.pem"], work)
    run([openssl, "req", "-new", "-newkey", "rsa:2048", "-nodes", "-config", conf,
         "-subj", "/CN=win.demo.invalid", "-keyout", "server.key", "-out", "server.csr"], work)
    run([openssl, "x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
         "-set_serial", "2", "-days", "1", "-extfile", conf, "-extensions", "server",
         "-out", "server.pem"], work)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cafile=str(work / "ca.pem"))
    return ctx

@contextlib.contextmanager
def child(args, work, name):
    log = work / f"{name}.log"
    with log.open("wb") as output:
        proc = subprocess.Popen([str(x) for x in args], cwd=work, stdout=output, stderr=output)
        try:
            yield proc, log
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=5)

def request(port, method, path, context=None, body=None, headers=None):
    if context is None:
        link = http.client.HTTPConnection(LOOPBACK, port, timeout=5)
    else:
        link = http.client.HTTPSConnection(LOOPBACK, port, timeout=5, context=context)
    try:
        link.request(method, path, body=body, headers={"Connection": "close", **(headers or {})})
        response = link.getresponse()
        return response.status, response.headers, response.read()
    finally:
        link.close()

def ready(port, children, context=None):
    last = ""
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        for proc, log in children:
            if proc.poll() is not None:
                raise RuntimeError(f"{log.stem} exited {proc.returncode}: {log.read_bytes()[-600:]!r}")
        try:
            status, _, body = request(port, "GET", "/health", context)
            if (status, body) == (200, b"ok\n"):
                return
            last = f"status {status}, unexpected body"
        except (OSError, http.client.HTTPException) as error:
            last = str(error)
        time.sleep(0.3)
    raise RuntimeError(f"127.0.0.1:{port} failed readiness: {last}")

def verify_app(port, context=None):
    status, headers, body = request(port, "GET", "/health", context)
    if (status, headers.get("Server"), body) != (200, "BaseHTTP", b"ok\n"):
        raise RuntimeError(f"/health status={status}, server={headers.get('Server')!r}, body={body!r}")
    payload = bytes(range(256)) * 16
    denied, _, _ = request(port, "POST", "/echo", context, payload)
    if denied != 401:
        raise RuntimeError(f"unauthenticated echo returned {denied}")
    status, headers, _ = request(port, "POST", "/login", context,
                                b'{"username":"alice","password":"local-test-password"}',
                                {"Content-Type": "application/json"})
    if status != 200 or not headers.get("Set-Cookie"):
        raise RuntimeError(f"login status={status}, session cookie missing or rejected")
    cookie = headers["Set-Cookie"].split(";", 1)[0]
    status, _, data = request(port, "POST", "/echo", context, payload, {"Cookie": cookie})
    if status != 200 or data != payload:
        raise RuntimeError(f"authenticated echo status={status}, size={len(data)}")
    return f"GET /health 200, Server=BaseHTTP, body=ok+LF; unauthenticated POST 401; login 200 and authenticated POST 200 with 4096 bytes exact; SHA256={hashlib.sha256(data).hexdigest()}"

def app_liveness(port, ctx, when):
    started = time.monotonic()
    status, headers, body = request(port, "GET", "/health", ctx)
    event("Windows web liveness", f"port={port}; {when}; status={status}; server={headers.get('Server')}; "
          f"body_hex={body[:32].hex()}; elapsed_s={time.monotonic()-started:.3f}; "
          f"TLS_chain_and_IP_verified={ctx is not None}")
    if (status, headers.get("Server"), body) != (200, "BaseHTTP", b"ok\n"):
        raise RuntimeError(f"port {port} unexpected application response {when}")

def inventory(work, endpoints):
    nmap = os.environ.get("TEST_NMAP")
    if not nmap:
        event("Windows web inventory", "Not measured: native Nmap path was not supplied")
        return
    datadir = os.environ.get("TEST_NMAP_DATADIR")
    options = ["--datadir", datadir] if datadir else []
    version_text = run([nmap, *options, "--unprivileged", "--version"], work).stdout.decode(errors="replace")
    event("Windows web observer", " / ".join(line for line in version_text.splitlines() if line.startswith(("Nmap version", "Platform:", "Compiled with:", "Compiled without:"))))
    failures = []
    for port, ctx in endpoints.items():
        try:
            app_liveness(port, ctx, "before_scan")
            output = Path(os.environ["RUNNER_TEMP"]) / f"windows-web-nmap-{port}.xml"
            if output.exists():
                raise RuntimeError("Inventory output path already exists")
            start = time.monotonic()
            result = run([nmap, *options, "--unprivileged", "-n", "-Pn", "-sT", "-sV",
                          "--reason", "--version-trace", "--host-timeout", "150s",
                          "-p", str(port), "-oX", output, LOOPBACK], work, timeout=165, check=False)
            wall = time.monotonic()-start
            trace = (result.stdout + result.stderr).decode(errors="replace").splitlines()
            categories = {
                "version_probe_sends": "service scan sending probe",
                "ssl_connect_callbacks": "ssl-connect",
                "ssl_handshake_lines": "ssl handshake",
                "host_timeout_lines": "host timeout",
            }
            summary = {k:sum(needle in line.lower() for line in trace) for k,needle in categories.items()}
            tls_errors = [line.strip()[:220] for line in trace if ("ssl" in line.lower() or "tls" in line.lower())
                          and any(x in line.lower() for x in ("error", "failed", "alert"))][:2]
            event("Windows web transport trace", f"port={port}; returncode={result.returncode}; "
                  f"wall_seconds={wall:.2f}; {summary}; ssl_error_excerpt={tls_errors}")
            if result.returncode or not output.is_file():
                raise RuntimeError(f"Nmap exited {result.returncode}; XML exists={output.is_file()}")
            root = ET.parse(output).getroot()
            host = root.find("host")
            node = root.find(f"./host/ports/port[@portid='{port}']")
            state = node.find("state") if node is not None else None
            sv = node.find("service") if node is not None else None
            finished = root.find("./runstats/finished")
            host_timedout = host.get("timedout","not_recorded") if host is not None else "no_host"
            host_status = root.find("./host/status")
            values = sv.attrib if sv is not None else {}
            fields = "; ".join(f"{key}={values.get(key,'absent')}" for key in ("name","tunnel","product","version","method","conf"))
            state_value = state.get("state") if state is not None else "absent"
            state_reason = state.get("reason") if state is not None else "absent"
            run_exit = finished.get("exit","absent") if finished is not None else "absent"
            event("Windows web inventory", f"Nmap {root.get('version')}; loopback port={port}; state={state_value}; "
                  f"reason={state_reason}; host={host_status.get('state') if host_status is not None else 'absent'}; "
                  f"host_timedout={host_timedout}; nmap_exit={run_exit}; service_element={sv is not None}; {fields}")
            if state_value!="open" or run_exit!="success" or host_timedout=="true":
                raise RuntimeError(f"Nmap reported state={state_value}, result={run_exit}, host_timedout={host_timedout}")
        except Exception as error:
            failures.append(str(port))
            event("Windows web observation incomplete", f"port={port}; {type(error).__name__}: {error}", "error")
        finally:
            try:
                app_liveness(port, ctx, "after_scan")
            except Exception as error:
                failures.append(str(port))
                event("Windows web liveness failure", f"port={port}; {type(error).__name__}: {error}", "error")
    if failures:
        raise RuntimeError("incomplete or unhealthy endpoint(s): " + ", ".join(failures))

def free_standard_port(port):
    try:
        with socket.socket() as sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
            sock.bind((LOOPBACK, port))
    except OSError as error:
        event("Windows standard-port control", f"port={port} unavailable; skipped: {error}")
        return False
    return True

def main():
    if sys.platform != "win32":
        raise SystemExit("Native Windows required")
    demo = Path(os.environ["DEMO"]).resolve(strict=True)
    if not (demo / "camouflage/adapter.py").is_file():
        raise SystemExit("DEMO must point to the extracted basehttp-demo root")
    temp = Path(os.environ["RUNNER_TEMP"])
    phase = "prepare"
    failures = []
    try:
        with tempfile.TemporaryDirectory(dir=temp, prefix="web-loopback-") as wk, contextlib.ExitStack() as stack:
            work = Path(wk)
            for port in (18080, 18081, 18443):
                with socket.socket() as test:
                    test.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
                    test.bind((LOOPBACK, port))
            phase = "build bundled Lua"
            lua, compiler = build_lua(demo, work)
            version = run([lua, "-v"], work)
            event("Windows Lua build", f"{platform.machine()}; {compiler}; {(version.stdout+version.stderr).decode().strip()}")
            phase = "run shipped Lua tests"
            run([lua, "-E", demo / "camouflage/tests/test_profile.lua"], work)
            line = b"OPTIONS sip:local.example HTTP/1.1\r\n"
            bridge = run([lua, "-E", demo / "camouflage/lua/decide.lua"], work, data=line)
            event("Windows Lua application contract",
                  f"shipped profile tests pass; ordinary HTTP OPTIONS driver stdout={bridge.stdout.hex()}; adapter expects={b'PASS'+bytes([10])!r}; exact_match={bridge.stdout == b'PASS'+bytes([10])}")
            stock_line = b"OPTIONS sip:nm SIP/2.0\r\n"
            known = run([lua, "-E", demo / "camouflage/lua/decide.lua"], work, data=stock_line)
            event("Windows Lua shipped test case", f"same request bytes as packaged test_profile.lua; "
                  f"driver_stdout_length={len(known.stdout)}; driver_stdout_first_64_hex={known.stdout[:64].hex()}; "
                  f"recognized_REPLY_LF={known.stdout.startswith(b'REPLY'+bytes([10]))}")
            phase = "start released BaseHTTP and adapter"
            root = demo / "camouflage"
            app = stack.enter_context(child([*PY, root/"reference_app.py", "--port", "18081", "--presentation", "basehttp"], work, "app"))
            adapter = stack.enter_context(child([*PY, root/"adapter.py", "--listen-port", "18080", "--backend-port", "18081",
                                                  "--mode", "dionaea-sip", "--lua", lua], work, "adapter"))
            ready(18080, (app, adapter))
            event("Windows web launcher", "Unmodified ZIP reference_app.py and adapter.py via native Python " + platform.python_version() + "; BaseHTTP 18081; dionaea-sip 18080 using compiled lua.exe")
            phase = "HTTP compatibility"
            event("Windows HTTP application", verify_app(18080))
            endpoints = {18080:None}
            phase = "TLS provisioning and HTTPS"
            try:
                ctx = certs(work)
                tls = stack.enter_context(child([*PY, FILES / "web_tls.py", work/"server.pem", work/"server.key"], work, "tls"))
                ready(18443, (app, adapter, tls), ctx)
                with socket.create_connection((LOOPBACK,18443),timeout=5) as raw:
                    try:
                        with ctx.wrap_socket(raw, server_hostname="wrong.demo.invalid"):
                            raise RuntimeError("accepted wrong DNS name")
                    except ssl.SSLCertVerificationError as wrong:
                        if wrong.verify_code != 62:
                            raise RuntimeError(f"wrong DNS produced unexpected verification code {wrong.verify_code}") from wrong
                event("Windows HTTPS application", f"Temporary Python stdlib TCP/TLS relay on loopback; private CA and IP name validated; wrong hostname rejected code 62; {verify_app(18443,ctx)}")
                endpoints[18443] = ctx
            except Exception as error:
                failures.append(phase)
                event("Windows HTTPS failed", f"{type(error).__name__}: {error}", "error")
            phase = "standard-port controls"
            if free_standard_port(80):
                try:
                    std_http = stack.enter_context(child([*PY, root/"adapter.py", "--listen-port", "80",
                                                         "--backend-port", "18081", "--mode", "dionaea-sip",
                                                         "--lua", lua], work,"standard_http"))
                    ready(80,(app,std_http))
                    endpoints[80] = None
                except Exception as error:
                    event("Windows standard-port control", f"port=80 unavailable: {error}")
            if 18443 in endpoints and free_standard_port(443):
                try:
                    std_tls = stack.enter_context(child([*PY, FILES/"web_tls.py", work/"server.pem",
                                                        work/"server.key", "443"],work,"standard_https"))
                    ready(443,(app,adapter,std_tls),ctx)
                    endpoints[443] = ctx
                except Exception as error:
                    event("Windows standard-port control", f"port=443 unavailable: {error}")
            phase = "ordinary service inventory"
            try:
                inventory(work, endpoints)
            except Exception as error:
                failures.append(phase)
                event("Windows web inventory failed", f"{type(error).__name__}: {error}", "error")
    except Exception as error:
        failures.append(phase)
        event("Windows web failure", f"{phase}: {type(error).__name__}: {error}", "error")
    return 1 if failures else 0

if __name__ == "__main__":
    sys.exit(main())
