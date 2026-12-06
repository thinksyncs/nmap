"""Local regression tests for the SSH reference app's commands and sample file."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import AsyncMock, MagicMock

import asyncssh

from camouflage.ssh_service import SampleSFTP, handle_session


class SampleFileTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name) / "store"
        self.directory.mkdir()
        self.outside = self.directory.parent / "outside.bin"
        self.outside.write_bytes(b"keep")
        self.sftp = SampleSFTP(None, self.directory)

    def open_upload(self, path=b"sample.bin"):
        flags = asyncssh.FXF_CREAT | asyncssh.FXF_WRITE | asyncssh.FXF_TRUNC
        return self.sftp.open(path, flags, asyncssh.SFTPAttrs())

    def test_upload_and_download(self):
        with self.open_upload() as upload:
            self.sftp.write(upload, 0, b"\x00payload\xff")
        with self.sftp.open(b"/sample.bin", asyncssh.FXF_READ, asyncssh.SFTPAttrs()) as download:
            self.assertEqual(self.sftp.read(download, 0, 9), b"\x00payload\xff")
        self.assertEqual(self.sftp.stat(b"sample.bin").st_size, 9)

    def test_exclusive_create_and_offset_update(self):
        flags = asyncssh.FXF_CREAT | asyncssh.FXF_EXCL | asyncssh.FXF_WRITE
        with self.sftp.open(b"sample.bin", flags, asyncssh.SFTPAttrs()) as upload:
            self.sftp.write(upload, 0, b"test data")
        with self.assertRaises(FileExistsError):
            self.sftp.open(b"sample.bin", flags, asyncssh.SFTPAttrs())
        flags = asyncssh.FXF_READ | asyncssh.FXF_WRITE
        with self.sftp.open(b"sample.bin", flags, asyncssh.SFTPAttrs()) as sample:
            self.sftp.write(sample, 5, b"DATA")
            self.assertEqual(self.sftp.read(sample, 0, 9), b"test DATA")

    def test_paths_and_link_creation_are_restricted(self):
        for path in (b"../outside.bin", b"/../outside.bin", b"other", b"/"):
            with self.subTest(path=path), self.assertRaises(asyncssh.SFTPPermissionDenied):
                self.open_upload(path)
        with self.assertRaises(asyncssh.SFTPPermissionDenied):
            self.sftp.symlink(b"../outside.bin", b"/sample.bin")
        self.assertEqual(self.outside.read_bytes(), b"keep")

    def assert_cannot_access_sample(self, sftp):
        for procedure in (
            lambda: sftp.open(b"sample.bin", asyncssh.FXF_READ, asyncssh.SFTPAttrs()),
            lambda: sftp.open(b"sample.bin", asyncssh.FXF_CREAT | asyncssh.FXF_WRITE | asyncssh.FXF_TRUNC,
                              asyncssh.SFTPAttrs()),
            lambda: sftp.stat(b"sample.bin"),
        ):
            with self.assertRaises((OSError, asyncssh.SFTPPermissionDenied)):
                procedure()

    def test_hard_link_cannot_be_read_or_truncated(self):
        sample = self.directory / "sample.bin"
        os.link(self.outside, sample)
        self.assert_cannot_access_sample(self.sftp)
        self.assertEqual(self.outside.read_bytes(), b"keep")

    def test_symbolic_link_cannot_be_read_or_truncated(self):
        sample = self.directory / "sample.bin"
        try:
            os.symlink(self.outside, sample)
        except OSError as error:
            if os.name == "nt" and error.winerror == 1314:
                self.skipTest("Windows account cannot create file symlinks")
            raise
        self.assert_cannot_access_sample(self.sftp)
        self.assertEqual(self.outside.read_bytes(), b"keep")

    @unittest.skipUnless(os.name == "nt", "requires Windows volume junctions")
    def test_windows_reparse_points_are_rejected_at_leaf_and_ancestor(self):
        outside_dir = self.directory.parent / "outside"
        outside_dir.mkdir()
        nested = outside_dir / "nested"
        nested.mkdir()
        outside_sample = nested / "sample.bin"
        outside_sample.write_bytes(b"keep")
        powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
        for path in (self.directory / "sample.bin", self.directory.parent / "junction"):
            env = dict(os.environ, TEST_JUNCTION_PATH=str(path), TEST_JUNCTION_TARGET=str(outside_dir))
            result = subprocess.run(
                [str(powershell), "-NoProfile", "-NonInteractive", "-Command",
                 "$ErrorActionPreference = 'Stop'; "
                 "New-Item -ItemType Junction -Path $env:TEST_JUNCTION_PATH "
                 "-Target $env:TEST_JUNCTION_TARGET | Out-Null"],
                env=env, capture_output=True, text=True, timeout=15,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.addCleanup(path.rmdir)
        self.assert_cannot_access_sample(self.sftp)
        self.assert_cannot_access_sample(SampleSFTP(None, self.directory.parent / "junction" / "nested"))
        self.assertEqual(outside_sample.read_bytes(), b"keep")

    def test_oversized_existing_file_cannot_be_truncated(self):
        sample = self.directory / "sample.bin"
        existing_size = self.sftp.max_size + 1
        with sample.open("wb") as file:
            file.truncate(existing_size)
        self.assert_cannot_access_sample(self.sftp)
        self.assertEqual(sample.stat().st_size, existing_size)

    def test_limit_applies_to_writes_and_attribute_changes(self):
        with self.open_upload() as upload:
            self.sftp.write(upload, self.sftp.max_size - 1, b"x")
            with self.assertRaises(asyncssh.SFTPPermissionDenied):
                self.sftp.write(upload, self.sftp.max_size, b"x")
            with self.assertRaises(asyncssh.SFTPOpUnsupported):
                self.sftp.fsetstat(upload, asyncssh.SFTPAttrs(size=self.sftp.max_size + 1))
        self.assertEqual((self.directory / "sample.bin").stat().st_size, self.sftp.max_size)


class SessionTests(unittest.IsolatedAsyncioTestCase):
    async def test_exec(self):
        for command, code in (("status", 0), ("status extra", 1), ("", 1)):
            with self.subTest(command=command):
                process = MagicMock(command=command)
                await handle_session(process)
                process.exit.assert_called_once_with(code)
                if code == 0:
                    process.stdout.write.assert_called_once_with("ready\n")
                else:
                    process.stdout.write.assert_not_called()

    async def test_interactive_status_and_exit(self):
        process = MagicMock(command=None)
        process.stdin.__aiter__.return_value = ["invalid\n", "status\r\n", "exit\n", "status\n"]
        process.stdout.drain = AsyncMock()
        await handle_session(process)
        process.stdout.write.assert_called_once_with("ready\n")
        process.stderr.write.assert_called_once()
        process.exit.assert_called_once_with(0)


if __name__ == "__main__":
    unittest.main()
