"""Serve the existing WSL guest web demo during a separately controlled loopback inventory."""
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
import stat
import subprocess
import sys
import tempfile
import threading
import time

DEMO = Path("/tmp/split/demo")
HOST = "127.0.0.1"
HTTP, HTTPS, BACKEND = 38980, 39443, 38981
PHASES = {"normal": "passthrough", "active": "dionaea-sip", "restored": "passthrough"}

def module(name):
    spec = importlib.util.spec_from_file_location(name, DEMO / "camouflage" / (name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

@contextlib.contextmanager
def serve(server):
    thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
    thread.start()
    try:
        yield
    finally:
        server.shutdown()
        server.server_close()
        thread.join(1)

def command(args, work):
    result = subprocess.run(args, cwd=work, stdin=subprocess.DEVNULL, capture_output=True, timeout=6)
    if result.returncode:
        raise RuntimeError(f"{Path(args[0]).name} exit {result.returncode}: {result.stderr[-340:].decode(errors='replace')}")
    return result.stdout.decode(errors="replace").strip()

def create_identity(work):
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

@contextlib.contextmanager
def tls_relay(work, identity):
    haproxy=shutil.which("haproxy") or "/usr/sbin/haproxy"
    version=command([haproxy,"-v"],work).splitlines()[0]
    (work/"tls.cfg").write_text("global\n    nbthread 1\n    maxconn 64\ndefaults\n    mode tcp\n"
        "    timeout client 10s\n    timeout server 10s\n    timeout connect 2s\n"
        f"frontend tls\n    bind {HOST}:{HTTPS} ssl crt {identity}/combined.pem\n    default_backend origin\n"
        f"backend origin\n    server app {HOST}:{HTTP}\n")
    command([haproxy,"-c","-f","tls.cfg"],work)
    with (work/"proxy.log").open("wb") as log:
        proc=subprocess.Popen([haproxy,"-db","-f","tls.cfg"],cwd=work,stdin=subprocess.DEVNULL,stdout=log,stderr=log)
        try:
            ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
            ctx.load_verify_locations(cafile=str(identity/"ca.pem"))
            deadline=time.monotonic()+5
            while proc.poll() is None:
                try:
                    with socket.create_connection((HOST,HTTPS),timeout=0.5) as raw:
                        with ctx.wrap_socket(raw,server_hostname=HOST) as conn:
                            fingerprint=hashlib.sha256(conn.getpeercert(binary_form=True)).hexdigest()
                            break
                except OSError:
                    if time.monotonic()>deadline: raise
                    time.sleep(0.06)
            if proc.poll() is not None: raise RuntimeError((work/"proxy.log").read_text(errors="replace")[-400:])
            yield ctx,fingerprint,version
        finally:
            if proc.poll() is None:
                proc.terminate()
                try: proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=2)

def request(port,ctx,method,path,body=None,headers=None):
    link = (http.client.HTTPConnection(HOST,port,timeout=3) if ctx is None else
            http.client.HTTPSConnection(HOST,port,timeout=3,context=ctx))
    try:
        link.request(method,path,body=body,headers={"Connection":"close",**(headers or {})})
        result=link.getresponse()
        return result.status,result.headers,result.read()
    finally:
        link.close()

def app_check(port,ctx=None):
    status,header,body=request(port,ctx,"GET","/health")
    if (status,header.get("Server"),body)!=(200,"BaseHTTP",b"ok\n"): raise RuntimeError(f"port {port}: /health mismatch")
    payload=bytes(range(256))*16
    denied,_,_=request(port,ctx,"POST","/echo",payload)
    status,header,_=request(port,ctx,"POST","/login",b'{"username":"alice","password":"local-test-password"}',
                            {"Content-Type":"application/json"})
    if (denied,status)!=(401,200) or not header.get("Set-Cookie"): raise RuntimeError(f"port {port}: auth mismatch")
    echo,_,body=request(port,ctx,"POST","/echo",payload,{"Cookie":header["Set-Cookie"].split(";",1)[0]})
    if echo!=200 or body!=payload: raise RuntimeError(f"port {port}: echo mismatch")
    return {"port":port,"health":200,"server":"BaseHTTP","denial":denied,"login":status,"echo":echo,
            "bytes":len(body),"sha256":hashlib.sha256(body).hexdigest()}

def checks(ctx):
    with socket.create_connection((HOST,HTTPS),timeout=2) as raw:
        try:
            with ctx.wrap_socket(raw,server_hostname="wrong.demo.invalid"):
                raise RuntimeError("wrong hostname accepted")
        except ssl.SSLCertVerificationError as e:
            if e.verify_code!=62: raise
    return {"http":app_check(HTTP),"https":{**app_check(HTTPS,ctx),"trusted_ca_and_ip":True,"wrong_host_code":62}}

def write_json(path,data):
    with tempfile.NamedTemporaryFile("w",dir=path.parent,prefix=".pending-web-",delete=False) as out:
        json.dump(data,out,separators=(",",":"))
        out.write("\n")
    os.replace(out.name,path)

def notice(data):
    text=json.dumps(data,separators=(",",":"),ensure_ascii=True).replace("%","%25")
    print(f"::notice title=WSL web inventory fixture::{text}",flush=True)

def main():
    if len(sys.argv)!=3 or sys.argv[1] not in PHASES: raise SystemExit("inventory_web.py normal|active|restored RESULT_DIR")
    phase, directory=sys.argv[1:]
    os.umask(0o077)
    out=Path(directory).resolve(strict=True)
    ready,done,receipt=out/"ready",out/"done",out/f"web-{phase}.json"
    if not out.is_dir() or any(p.exists() for p in (ready,done,receipt)):
        raise SystemExit("Choose a fresh phase-specific result directory")
    src=DEMO.stat()
    identity=Path("/tmp")/f"inventory-web-identity-{os.geteuid()}-{src.st_dev}-{src.st_ino}"
    owned=False
    ack=False
    stage="TLS identity"
    evidence={"phase":phase,"adapter_mode":PHASES[phase],"backend_port":BACKEND}
    try:
        if phase=="normal":
            identity.mkdir(mode=0o700)
            owned=True
            create_identity(identity)
        info=identity.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid!=os.geteuid() or info.st_mode&0o077:
            raise RuntimeError("Unsafe or missing private per-install TLS identity")
        owned=True
        with tempfile.TemporaryDirectory(prefix="inventory-web-",dir="/tmp") as tmp, contextlib.ExitStack() as stack:
            work=Path(tmp)
            lua=DEMO/"liblua/lua"
            evidence["lua"]=command([lua,"-v"],work)
            stage="open fixed loopback sockets"
            stack.enter_context(serve(module("reference_app").ReferenceServer(port=BACKEND,presentation="basehttp")))
            adapter=module("adapter").AdapterServer(listen_port=HTTP,backend_port=BACKEND,mode=PHASES[phase],lua=lua)
            stack.enter_context(serve(adapter))
            ctx,fingerprint,version=stack.enter_context(tls_relay(work,identity))
            evidence.update(tls_leaf_sha256=fingerprint,tls_terminator=version)
            stage="pre-scan application checks"
            evidence["before"]=checks(ctx)
            metrics_start=adapter.metrics_snapshot()
            write_json(ready,{"phase":phase,"http":HTTP,"https":HTTPS,"tls_leaf_sha256":fingerprint})
            notice({"phase":phase,"ready":True,"http":HTTP,"https":HTTPS,"tls_leaf_sha256":fingerprint})
            stage="wait for Windows done marker"
            wait_start=time.monotonic()
            while not done.is_file():
                left=140-(time.monotonic()-wait_start)
                if left<=0: raise TimeoutError("Windows did not signal scan completion within 140s")
                time.sleep(min(0.15,left))
            ack=True
            evidence["marker_wait_s"]=round(time.monotonic()-wait_start,2)
            metrics_end=adapter.metrics_snapshot()
            evidence["adapter_scan_delta"]={key:metrics_end.get(key,0)-metrics_start.get(key,0)
                                           for key in sorted(metrics_start.keys()|metrics_end.keys())}
            stage="post-scan application checks"
            evidence["after"]=checks(ctx)
        evidence["result"]="pass"
    except Exception as error:
        evidence.update(result="fail",stage=stage,error=f"{type(error).__name__}: {error}")
    finally:
        if owned and (phase=="restored" or (phase=="normal" and not ack)):
            shutil.rmtree(identity)
        write_json(receipt,evidence)
        notice({"phase":phase,"result":evidence["result"],"post_checks":"after" in evidence,
                "stage":evidence.get("stage","complete"),"error":evidence.get("error","")})
    return evidence["result"]!="pass"

def interrupt(signum,_frame):
    raise TimeoutError(f"runner deadline or termination signal {signum}")

if __name__=="__main__":
    signal.signal(signal.SIGTERM,interrupt)
    signal.signal(signal.SIGALRM,interrupt)
    signal.alarm(174)
    raise SystemExit(main())
