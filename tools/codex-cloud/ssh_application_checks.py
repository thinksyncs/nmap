"""Verify the loopback SSH reference application with explicit test keys."""

import asyncio
import hashlib

import asyncssh


FILE_CONTENTS = bytes(range(256)) * 256


async def check_application(port, host_key, client_key, rejected_key, *, expected_file=None):
    """Test real SSH sessions and SFTP, returning a comparable application record."""
    def connect(pin, identity):
        # AsyncSSH otherwise probes the user's SSH config, keys and X.509 paths.
        return asyncssh.connect(
            "127.0.0.1", port, username="demo", config=None,
            known_hosts=([pin.convert_to_public()], [], []),
            client_keys=[identity], client_certs=[], agent_path=None,
            x509_trusted_certs=None, x509_trusted_cert_paths=[],
            gss_auth=False, gss_kex=False, preferred_auth="publickey",
            connect_timeout=5, login_timeout=5)

    try:
        async with connect(rejected_key, client_key):
            raise RuntimeError("SSH client accepted an unexpected server host key")
    except asyncssh.HostKeyNotVerifiable:
        pass

    try:
        async with connect(host_key, rejected_key):
            raise RuntimeError("SSH server accepted an unauthorized client key")
    except asyncssh.PermissionDenied:
        pass

    async with connect(host_key, client_key) as conn:
        command = await conn.run("status", check=True, timeout=5)
        if command.stdout != "ready\n" or command.stderr:
            raise RuntimeError("Unexpected SSH command response")

        async with conn.create_process() as shell:
            shell.stdin.write("status\n")
            reply = await asyncio.wait_for(shell.stdout.readline(), timeout=5)
            if reply != "ready\n":
                raise RuntimeError("Unexpected interactive SSH status reply")
            shell.stdin.write("exit\n")
            result = await shell.wait(check=True, timeout=5)
            if result.stdout or result.stderr:
                raise RuntimeError("Unexpected output on SSH shell exit")

        async with conn.start_sftp_client() as sftp:
            if expected_file is not None:
                async with sftp.open("sample.bin", "rb") as remote:
                    if await remote.read() != expected_file:
                        raise RuntimeError("Stored SFTP file changed between checks")
            async with sftp.open("sample.bin", "wb") as remote:
                await remote.write(FILE_CONTENTS)
            async with sftp.open("sample.bin", "rb") as remote:
                received = await remote.read()
            if received != FILE_CONTENTS:
                raise RuntimeError("SFTP upload and download differ")

    return {
        "invalid_host_key_rejected": True,
        "unauthorized_client_key_rejected": True,
        "command_stdout": command.stdout,
        "shell_stdout": reply,
        "file_bytes": len(received),
        "file_sha256": hashlib.sha256(received).hexdigest(),
        "verified_previous_file": expected_file is not None,
    }
