#!/usr/bin/env python3
"""Loopback SSH reference application with an optional honeypot identification.

The SSH endpoint selects its identification before key exchange. The profile
applies to every connection. Authentication, channel handling and file access
are identical in both modes.
"""

import argparse
import asyncio
import os
from pathlib import Path
import stat

import asyncssh


if os.name == "nt":
    if __package__:
        from . import windows_sample
    else:
        import windows_sample


def presentation_options(mode):
    """Keyword arguments for an AsyncSSH server's native identification."""
    if mode == "normal":
        return {}
    if mode == "active":
        return {"server_version": "SSHTroll"}
    raise ValueError(f"Unknown SSH presentation: {mode!r}")


class DemoAuth(asyncssh.SSHServer):
    def __init__(self, authorized_key):
        self.key_data = authorized_key.public_data

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        return username == "demo" and key.public_data == self.key_data


async def handle_session(process):
    if process.command is not None:
        if process.command != "status":
            process.stderr.write("Supported command: status\n")
            process.exit(1)
            return
        process.stdout.write("ready\n")
    else:
        async for line in process.stdin:
            cmd = line.rstrip("\r\n")
            if cmd == "exit":
                break
            if cmd == "status":
                process.stdout.write("ready\n")
            else:
                process.stderr.write("Supported commands: status, exit\n")
            await process.stdout.drain()
    process.exit(0)


class SampleSFTP(asyncssh.SFTPServer):
    """Offer one regular file, with no general filesystem mapping."""

    max_size = 1024 * 1024

    def __init__(self, channel, directory):
        super().__init__(channel)
        self.sample = directory / "sample.bin"

    def map_path(self, path):
        # All inherited path-based operations are closed by default, including
        # link creation, rename, removal, attribute changes and directory scans.
        raise asyncssh.SFTPPermissionDenied("Only sample.bin is available")

    def realpath(self, path):
        if path in (b".", b"/", b"", b"/."):
            return b"/"
        if path in (b"sample.bin", b"./sample.bin", b"/sample.bin"):
            return b"/sample.bin"
        raise asyncssh.SFTPPermissionDenied("Only sample.bin is available")

    def checked_stat(self, info):
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > self.max_size:
            raise asyncssh.SFTPPermissionDenied("Expected a single regular file of at most 1 MiB")
        return info

    def stat(self, path):
        if self.realpath(path) == b"/":
            return asyncssh.SFTPAttrs(permissions=stat.S_IFDIR | 0o700)
        if os.name == "nt":
            fd = self.open_sample(os.O_RDONLY)
            try:
                return self.checked_stat(os.fstat(fd))
            finally:
                os.close(fd)
        return self.checked_stat(self.sample.lstat())

    lstat = stat

    def open_sample(self, flags):
        if os.name == "nt":
            try:
                return windows_sample.open_sample(self.sample.parent, flags, self.max_size)
            except PermissionError as error:
                raise asyncssh.SFTPPermissionDenied(str(error)) from error
        return os.open(self.sample, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)

    def open(self, path, pflags, attrs):
        if self.realpath(path) != b"/sample.bin":
            raise asyncssh.SFTPPermissionDenied("Only sample.bin can be opened")
        if pflags & asyncssh.FXF_APPEND:
            raise asyncssh.SFTPOpUnsupported("Use offset writes for sample.bin")
        writing = bool(pflags & asyncssh.FXF_WRITE)
        if not writing and pflags & (asyncssh.FXF_CREAT | asyncssh.FXF_TRUNC):
            raise asyncssh.SFTPPermissionDenied("Write permission required")
        if writing and pflags & asyncssh.FXF_READ:
            flags, mode = os.O_RDWR, "r+b"
        elif writing:
            flags, mode = os.O_WRONLY, "wb"
        else:
            flags, mode = os.O_RDONLY, "rb"
        if pflags & asyncssh.FXF_CREAT:
            flags |= os.O_CREAT
        if pflags & asyncssh.FXF_EXCL:
            flags |= os.O_EXCL
        # Validate the opened file before truncation, including when a link
        # already occupies this name.
        fd = self.open_sample(flags)
        try:
            self.checked_stat(os.fstat(fd))
            if pflags & asyncssh.FXF_TRUNC:
                os.ftruncate(fd, 0)
            return os.fdopen(fd, mode, buffering=0)
        except BaseException:
            os.close(fd)
            raise

    def write(self, file_obj, offset, data):
        if offset + len(data) > self.max_size:
            raise asyncssh.SFTPPermissionDenied("sample.bin is limited to 1 MiB")
        return super().write(file_obj, offset, data)

    def fsetstat(self, file_obj, attrs):
        raise asyncssh.SFTPOpUnsupported("Changing file attributes is disabled")


async def start_service(port, host_key, authorized_key, directory, mode=None):
    """Start a native SSH listener. None leaves the presentation hook unused."""
    if os.name == "nt":
        directory = Path(os.path.abspath(directory))
        windows_sample.check_directory(directory)
    else:
        directory = Path(directory).resolve(strict=True)
        if not directory.is_dir():
            raise ValueError("Expected a sample directory")
    if not isinstance(host_key, asyncssh.SSHKey):
        host_key = asyncssh.read_private_key(host_key)
    if not isinstance(authorized_key, asyncssh.SSHKey):
        authorized_key = asyncssh.read_public_key(authorized_key)
    options = {} if mode is None else presentation_options(mode)
    return await asyncssh.listen(
        "127.0.0.1", port, config=None,
        server_factory=lambda: DemoAuth(authorized_key),
        server_host_keys=[host_key], server_host_certs=[], authorized_client_keys=None,
        x509_trusted_certs=None, x509_trusted_cert_paths=[], gss_host=None,
        gss_auth=False, gss_kex=False, host_based_auth=False, public_key_auth=True,
        kbdint_auth=False, password_auth=False, agent_forwarding=False,
        x11_forwarding=False, accept_env=[], allow_pty=False,
        process_factory=handle_session, sftp_factory=lambda chan: SampleSFTP(chan, directory),
        sftp_version=3, **options)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=2222)
    parser.add_argument("--host-key", type=Path, required=True)
    parser.add_argument("--authorized-key", type=Path, required=True)
    parser.add_argument("--directory", type=Path, required=True,
                        help="dedicated directory for the sample.bin transfer")
    parser.add_argument("--mode", choices=("normal", "active"), default="normal")
    args = parser.parse_args()
    async with await start_service(args.port, args.host_key, args.authorized_key,
                                   args.directory, args.mode) as listener:
        print(f"SSH reference app ({args.mode}) on 127.0.0.1:{listener.get_port()}", flush=True)
        await listener.wait_closed()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
