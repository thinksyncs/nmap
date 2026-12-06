"""One isolated Linux application check per WSL invocation."""
import contextlib
import hashlib
import http.client
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time

mode, demo_arg = sys.argv[1:]
demo = Path(demo_arg).resolve()
host = "127.0.0.1"
stage = "startup"
started = time.monotonic()

def report(**properties):
    data = json.dumps(properties, separators=(",", ":"), ensure_ascii=True).replace("%", "%25")
    print(f"::notice title=WSL {mode.upper()}::{data}", flush=True)

def timed_out(signum, frame):
    raise TimeoutError(f"deadline expired during {stage}")

def load(name):
    spec = importlib.util.spec_from_file_location(name, demo / "camouflage" / (name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

@contextlib.contextmanager
def serve(server):
    thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
    thread.start()
    try:
        yield server.server_address[1]
    finally:
        server.shutdown()
        server.server_close()
        thread.join(1)

def command(args, cwd, timeout=5):
    result = subprocess.run(args, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"{Path(args[0]).name} exit {result.returncode}: {result.stderr[-340:].decode(errors='replace')}")
    return result.stdout.decode(errors="replace").strip()

@contextlib.contextmanager
def tls_frontend(work, backend):
    global stage
    stage = "disposable CA and server certificate"
    openssl = shutil.which("openssl")
    if not openssl:
        raise RuntimeError("openssl unavailable")
    key = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes"]
    command([openssl,"req","-x509",*key,"-days","1","-subj","/CN=WSL local CA","-keyout","ca.key",
             "-out","ca.pem","-addext","basicConstraints=critical,CA:TRUE","-addext","keyUsage=critical,keyCertSign"],work)
    command([openssl,"req","-new",*key,"-subj","/CN=wsl.demo.invalid","-keyout","server.key","-out","server.csr"],work)
    (work/"cert.ext").write_text("basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1,DNS:wsl.demo.invalid\n")
    command([openssl,"x509","-req","-in","server.csr","-CA","ca.pem","-CAkey","ca.key","-set_serial","2",
             "-days","1","-extfile","cert.ext","-out","server.pem"],work)
    (work/"combined.pem").write_bytes((work/"server.pem").read_bytes()+(work/"server.key").read_bytes())
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cafile=work/"ca.pem")
    stage = "temporary HAProxy TCP frontend"
    haproxy = shutil.which("haproxy") or "/usr/sbin/haproxy"
    version = command([haproxy,"-v"],work).splitlines()[0]
    with socket.socket() as reservation:
        reservation.bind((host,0))
        port = reservation.getsockname()[1]
    (work/"tls.cfg").write_text(
        "global\n    nbthread 1\n    maxconn 32\ndefaults\n    mode tcp\n"
        "    timeout client 6s\n    timeout server 6s\n    timeout connect 2s\n"
        f"frontend tls\n    bind {host}:{port} ssl crt {work}/combined.pem\n    default_backend origin\n"
        f"backend origin\n    server app {host}:{backend}\n")
    command([haproxy,"-c","-f","tls.cfg"],work)
    with (work/"proxy.log").open("wb") as output:
        proc = subprocess.Popen([haproxy,"-db","-f","tls.cfg"],cwd=work,
                                stdin=subprocess.DEVNULL,stdout=output,stderr=output)
        try:
            deadline=time.monotonic()+5
            while proc.poll() is None:
                try:
                    with socket.create_connection((host,port),timeout=0.45) as raw:
                        with ctx.wrap_socket(raw,server_hostname=host):
                            break
                except (OSError, ssl.SSLError):
                    if time.monotonic()>deadline: raise
                    time.sleep(0.06)
            if proc.poll() is not None:
                raise RuntimeError((work/"proxy.log").read_text(errors="replace")[-420:])
            with socket.create_connection((host,port),timeout=2) as raw:
                try:
                    with ctx.wrap_socket(raw,server_hostname="wrong.demo.invalid"):
                        raise RuntimeError("wrong hostname accepted")
                except ssl.SSLCertVerificationError as e:
                    if e.verify_code!=62: raise
            yield port,ctx,version
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=1)

def request(port,ctx,method,path,body=None,headers=None):
    link = (http.client.HTTPConnection(host,port,timeout=3) if ctx is None else
            http.client.HTTPSConnection(host,port,timeout=3,context=ctx))
    try:
        link.request(method,path,body=body,headers={"Connection":"close",**(headers or {})})
        result=link.getresponse()
        return result.status,result.headers,result.read()
    finally:
        link.close()

def main():
    global stage
    os.umask(0o077)
    signal.signal(signal.SIGTERM,timed_out)
    signal.signal(signal.SIGALRM,timed_out)
    signal.alarm(38)
    with tempfile.TemporaryDirectory(prefix="split-web-",dir="/tmp") as tmp, contextlib.ExitStack() as stack:
        work=Path(tmp)
        stage="installed Lua and profile"
        lua=demo/"liblua/lua"
        version=command([lua,"-v"],work)
        command([lua,"-E",demo/"camouflage/tests/test_profile.lua"],work)
        stage="released BaseHTTP"
        app=load("reference_app").ReferenceServer(port=0,presentation="basehttp")
        app_port=stack.enter_context(serve(app))
        stage="released Lua adapter"
        adapter=load("adapter").AdapterServer(listen_port=0,backend_port=app_port,mode="dionaea-sip",lua=lua)
        front=stack.enter_context(serve(adapter))
        extra={}
        ctx=None
        if mode=="https":
            front,ctx,proxy=stack.enter_context(tls_frontend(work,front))
            extra={"tls_terminator":proxy,"tls_mode":"tcp","verified_private_CA_and_IP":True,"wrong_hostname_verify_code":62}
        stage="health and authenticated application transfer"
        status,head,body=request(front,ctx,"GET","/health")
        if (status,head.get("Server"),body)!=(200,"BaseHTTP",b"ok\n"):
            raise RuntimeError(f"/health {status} {head.get('Server')!r} {body[:20]!r}")
        data=bytes(range(256))*16
        denied,_,_=request(front,ctx,"POST","/echo",data)
        login,head,_=request(front,ctx,"POST","/login",b'{"username":"alice","password":"local-test-password"}',{"Content-Type":"application/json"})
        if denied!=401 or login!=200 or not head.get("Set-Cookie"):
            raise RuntimeError(f"/echo unauthenticated={denied}; /login={login}")
        echo,_,actual=request(front,ctx,"POST","/echo",data,{"Cookie":head["Set-Cookie"].split(";",1)[0]})
        if echo!=200 or actual!=data: raise RuntimeError("authenticated echo failed")
        final={"result":"pass","via":"active Lua adapter to released BaseHTTP","lua":version,"loopback_port":front,"health":status,
               "server":"BaseHTTP","unauth_echo":denied,"login":login,"auth_echo":echo,"bytes":len(actual),
               "sha256":hashlib.sha256(actual).hexdigest(),**extra}
        stage="close own servers"
    signal.alarm(0)
    report(**final,seconds=round(time.monotonic()-started,2))

try:
    main()
except Exception as error:
    report(result="fail",stage=stage,error=f"{type(error).__name__}: {error}",seconds=round(time.monotonic()-started,2))
    raise SystemExit(1)
