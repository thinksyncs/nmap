"""Open the demo's single sample file without following Windows reparse points."""

import ctypes
from ctypes import wintypes
import msvcrt
import os
from pathlib import Path


_OBJ_CASE_INSENSITIVE = 0x0040
_OBJ_DONT_REPARSE = 0x1000
_FILE_TRAVERSE = 0x0020
_FILE_READ_ATTRIBUTES = 0x0080
_FILE_ATTRIBUTE_DIRECTORY = 0x0010
_FILE_ATTRIBUTE_DEVICE = 0x0040
_FILE_ATTRIBUTE_NORMAL = 0x0080
_FILE_ATTRIBUTE_REPARSE_POINT = 0x0400
_FILE_SHARE_READ_WRITE = 0x0003
_FILE_OPEN = 1
_FILE_CREATE = 2
_FILE_OPEN_IF = 3
_FILE_DIRECTORY_FILE = 0x0001
_FILE_SYNCHRONOUS_IO_NONALERT = 0x0020
_FILE_NON_DIRECTORY_FILE = 0x0040
_FILE_OPEN_REPARSE_POINT = 0x00200000
_SYNCHRONIZE = 0x00100000
_GENERIC_READ = 0x80000000
_GENERIC_WRITE = 0x40000000
_DRIVE_FIXED = 3
_FILE_TYPE_DISK = 1


class _UnicodeString(ctypes.Structure):
    _fields_ = [("length", wintypes.USHORT), ("maximum_length", wintypes.USHORT),
                ("buffer", ctypes.c_void_p)]


class _ObjectAttributes(ctypes.Structure):
    _fields_ = [("length", wintypes.ULONG), ("root_directory", wintypes.HANDLE),
                ("object_name", ctypes.POINTER(_UnicodeString)), ("attributes", wintypes.ULONG),
                ("security_descriptor", ctypes.c_void_p), ("security_quality_of_service", ctypes.c_void_p)]


class _IOStatusBlock(ctypes.Structure):
    _fields_ = [("status_or_pointer", ctypes.c_void_p), ("information", ctypes.c_size_t)]


class _FileInformation(ctypes.Structure):
    _fields_ = [("attributes", wintypes.DWORD), ("created", wintypes.FILETIME),
                ("accessed", wintypes.FILETIME), ("modified", wintypes.FILETIME),
                ("volume", wintypes.DWORD), ("size_high", wintypes.DWORD), ("size_low", wintypes.DWORD),
                ("link_count", wintypes.DWORD), ("index_high", wintypes.DWORD), ("index_low", wintypes.DWORD)]


_ntdll = ctypes.WinDLL("ntdll", use_last_error=True)
_kernel = ctypes.WinDLL("kernel32", use_last_error=True)
_create_file = _ntdll.NtCreateFile
_create_file.argtypes = [ctypes.POINTER(wintypes.HANDLE), wintypes.ULONG,
                         ctypes.POINTER(_ObjectAttributes), ctypes.POINTER(_IOStatusBlock),
                         ctypes.c_void_p, wintypes.ULONG, wintypes.ULONG, wintypes.ULONG,
                         wintypes.ULONG, ctypes.c_void_p, wintypes.ULONG]
_create_file.restype = wintypes.LONG
_status_to_error = _ntdll.RtlNtStatusToDosError
_status_to_error.argtypes = [wintypes.LONG]
_status_to_error.restype = wintypes.ULONG
_drive_type = _kernel.GetDriveTypeW
_drive_type.argtypes = [wintypes.LPCWSTR]
_drive_type.restype = wintypes.UINT
_file_type = _kernel.GetFileType
_file_type.argtypes = [wintypes.HANDLE]
_file_type.restype = wintypes.DWORD
_file_info = _kernel.GetFileInformationByHandle
_file_info.argtypes = [wintypes.HANDLE, ctypes.POINTER(_FileInformation)]
_file_info.restype = wintypes.BOOL
_close_handle = _kernel.CloseHandle
_close_handle.argtypes = [wintypes.HANDLE]
_close_handle.restype = wintypes.BOOL


def _open_file(path, root, access, disposition, kind):
    value = path.encode("utf-16-le", errors="surrogatepass")
    if len(value) > 65532 or "\0" in path:
        raise ValueError("Invalid Windows sample path")
    buffer = ctypes.create_string_buffer(value + b"\0\0")
    name = _UnicodeString(len(value), len(value) + 2, ctypes.addressof(buffer))
    attributes = _ObjectAttributes(ctypes.sizeof(_ObjectAttributes), root, ctypes.pointer(name),
                                   _OBJ_CASE_INSENSITIVE | _OBJ_DONT_REPARSE, None, None)
    handle = wintypes.HANDLE()
    status = _create_file(ctypes.byref(handle), access | _FILE_READ_ATTRIBUTES | _SYNCHRONIZE,
                          ctypes.byref(attributes), ctypes.byref(_IOStatusBlock()), None,
                          _FILE_ATTRIBUTE_NORMAL, _FILE_SHARE_READ_WRITE, disposition,
                          kind | _FILE_SYNCHRONOUS_IO_NONALERT | _FILE_OPEN_REPARSE_POINT, None, 0)
    if status < 0:
        raise ctypes.WinError(_status_to_error(status))
    return handle.value


def _checked_information(handle):
    info = _FileInformation()
    if _file_type(handle) != _FILE_TYPE_DISK:
        raise PermissionError("Expected a local disk file")
    if not _file_info(handle, ctypes.byref(info)):
        raise ctypes.WinError(ctypes.get_last_error())
    if info.attributes & (_FILE_ATTRIBUTE_REPARSE_POINT | _FILE_ATTRIBUTE_DEVICE):
        raise PermissionError("Reparse points and devices are disabled in the sample directory")
    return info


def _open_directory(directory):
    path = Path(os.path.abspath(directory))
    if len(path.drive) != 2 or path.drive[1] != ":" or _drive_type(path.anchor) != _DRIVE_FIXED:
        raise ValueError("Expected a sample directory on a fixed local Windows drive")
    handle = _open_file("\\??\\" + str(path), None, _FILE_TRAVERSE, _FILE_OPEN, _FILE_DIRECTORY_FILE)
    try:
        if not _checked_information(handle).attributes & _FILE_ATTRIBUTE_DIRECTORY:
            raise NotADirectoryError(directory)
        return handle
    except BaseException:
        _close_handle(handle)
        raise


def check_directory(directory):
    _close_handle(_open_directory(directory))


def open_sample(directory, flags, max_size):
    """Return a binary CRT descriptor, after checking the same file handle."""
    mode = flags & (os.O_WRONLY | os.O_RDWR)
    access = {
        os.O_RDONLY: _GENERIC_READ,
        os.O_WRONLY: _GENERIC_WRITE,
        os.O_RDWR: _GENERIC_READ | _GENERIC_WRITE,
    }[mode]
    disposition = _FILE_OPEN
    if flags & os.O_CREAT:
        disposition = _FILE_CREATE if flags & os.O_EXCL else _FILE_OPEN_IF
    parent = _open_directory(directory)
    try:
        # Using the parent handle keeps the lookup anchored even if the path
        # to that directory changes while opening the file.
        handle = _open_file("sample.bin", parent, access, disposition, _FILE_NON_DIRECTORY_FILE)
    finally:
        _close_handle(parent)
    try:
        info = _checked_information(handle)
        size = (info.size_high << 32) | info.size_low
        if info.attributes & _FILE_ATTRIBUTE_DIRECTORY or info.link_count != 1 or size > max_size:
            raise PermissionError("Expected a single regular file of at most 1 MiB")
        # On success the descriptor, rather than this function, owns the handle.
        return msvcrt.open_osfhandle(handle, mode | os.O_BINARY | os.O_NOINHERIT)
    except BaseException:
        _close_handle(handle)
        raise
