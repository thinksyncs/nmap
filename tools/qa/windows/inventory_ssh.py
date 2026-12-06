"""WSL guest fixture for one external inventory of one owned loopback port."""
import asyncio
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time

import asyncssh


PORT = 38222
SOURCE_SHA256 = "42d3426fbce19e18703263eb1df6948b018efa72cc114ef56ff21197511802fc"


def publish(path, value):
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as stage:
        json.dump(value, stage, indent=2)
        stage.write("\n")
    try:
        os.replace(stage.name, path)
    finally:
        Path(stage.name).unlink(missing_ok=True)


def service_keys(base, phase):
    state = base / "ssh-inventory-state"
    if not state.exists() and phase == "normal":
        with tempfile.TemporaryDirectory(dir=base, prefix=".ssh-inventory-stage-") as stage:
            source = Path(stage) / "state"
            source.mkdir(mode=0o700)
            (source / "files").mkdir(mode=0o700)
            for name in ("host", "client"):
                asyncssh.generate_private_key("ssh-ed25519").write_private_key(source / name)
            source.rename(state)
    if state.is_symlink() or not state.is_dir() or state.stat().st_uid != os.getuid() or state.stat().st_mode & 0o077:
        raise ValueError("Missing dedicated private inventory state; run normal first as the same guest user")
    host, client = (asyncssh.read_private_key(state / name) for name in ("host", "client"))
    return state / "files", host, client


async def login(host, client, mode):
    async with asyncssh.connect(
        "127.0.0.1", port=PORT, username="demo", config=None,
        known_hosts=([host.convert_to_public()], [], []), client_keys=[client], client_certs=[],
        agent_path=None, x509_trusted_certs=None, x509_trusted_cert_paths=[],
        gss_auth=False, gss_kex=False, preferred_auth="publickey", connect_timeout=6, login_timeout=6
    ) as conn:
        ident = conn.get_extra_info("server_version")
        expected = "SSH-2.0-SSHTroll" if mode == "active" else f"SSH-2.0-AsyncSSH_{asyncssh.__version__}"
        if ident != expected:
            raise RuntimeError(f"Expected {expected}, received {ident!r}")
        result = await conn.run("status", check=True, timeout=6)
        if result.stdout != "ready\n" or result.stderr:
            raise RuntimeError("Authenticated status check did not return the exact ready response")
        return {"reply": "ready", "identification": ident}


async def run(phase, output):
    mode = "active" if phase == "active" else "normal"
    ready, done, receipt = (output / name for name in ("ready", "done", "receipt.json"))
    if any(os.path.lexists(p) for p in (ready, done, receipt)):
        raise ValueError("Use a fresh phase directory without previous markers or results")
    result = {"phase": phase, "mode": mode, "address": "127.0.0.1", "port": PORT, "outcome": "incomplete"}
    stage = "setup"
    try:
        base = Path(sys.prefix).parent
        source = base / "demo" / "camouflage" / "ssh_service.py"
        if hashlib.sha256(source.read_bytes()).hexdigest() != SOURCE_SHA256 or asyncssh.__version__ != "2.24.2":
            raise ValueError("Released application or dependency differs")
        spec = importlib.util.spec_from_file_location("released_service", source)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        files, host, client = service_keys(base, phase)
        result.update(host_key_fingerprint=host.get_fingerprint(), client_key_fingerprint=client.get_fingerprint(),
                      service_sha256=SOURCE_SHA256)
        stage = "bind"
        async with await module.start_service(PORT, host, client.convert_to_public(), files, mode) as server:
            if server.get_port() != PORT:
                raise RuntimeError("Unexpected listener port")
            stage = "login_before"
            result["before"] = await asyncio.wait_for(login(host, client, mode), 12)
            stage = "observation"
            publish(ready, {"phase": phase, "port": PORT, "before": result["before"],
                            "host_key_fingerprint": host.get_fingerprint()})
            deadline = time.monotonic() + 140.0
            while not done.is_file():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("No done marker within 140 seconds of readiness")
                await asyncio.sleep(min(0.2, remaining))
            stage = "login_after"
            result["after"] = await asyncio.wait_for(login(host, client, mode), 12)
        result["outcome"] = "pass"
        publish(receipt, result)
        print(json.dumps(result, separators=(",", ":")), flush=True)
        return 0
    except Exception as exc:
        ready.unlink(missing_ok=True)
        result.update(outcome="fail", failed_stage=stage, error=f"{type(exc).__name__}: {exc}")
        publish(receipt, result)
        print(json.dumps(result, separators=(",", ":")), file=sys.stderr, flush=True)
        return 1


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ("normal", "active", "restored"):
        raise SystemExit("usage: inventory_ssh.py {normal|active|restored} PHASE_DIRECTORY")
    os.umask(0o077)
    directory = Path(sys.argv[2]).resolve()
    directory.mkdir(parents=True, exist_ok=True)
    raise SystemExit(asyncio.run(run(sys.argv[1], directory)))
