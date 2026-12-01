"""Local regression tests for the SSH reference app's commands and sample file."""

import os
from pathlib import Path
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

    def test_paths_and_link_creation_are_restricted(self):
        for path in (b"../outside.bin", b"/../outside.bin", b"other", b"/"):
            with self.subTest(path=path), self.assertRaises(asyncssh.SFTPPermissionDenied):
                self.open_upload(path)
        with self.assertRaises(asyncssh.SFTPPermissionDenied):
            self.sftp.symlink(b"../outside.bin", b"/sample.bin")
        self.assertEqual(self.outside.read_bytes(), b"keep")

    def test_preexisting_links_cannot_be_read_or_truncated(self):
        sample = self.directory / "sample.bin"
        for link in (os.symlink, os.link):
            with self.subTest(link=link.__name__):
                link(self.outside, sample)
                with self.assertRaises((OSError, asyncssh.SFTPPermissionDenied)):
                    self.open_upload()
                with self.assertRaises((OSError, asyncssh.SFTPPermissionDenied)):
                    self.sftp.open(b"sample.bin", asyncssh.FXF_READ, asyncssh.SFTPAttrs())
                self.assertEqual(self.outside.read_bytes(), b"keep")
                sample.unlink()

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
