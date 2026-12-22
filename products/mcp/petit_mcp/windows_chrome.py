"""Current-user Chrome registration and local named-pipe refreshes on Windows."""

import hashlib
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import sys
import threading

import pywintypes
import win32api
import win32con
import win32event
import win32file
import win32pipe
import win32security
import winerror
import winreg

from . import chrome_collector
from .connection_status import WINDOWS_MANIFEST

MANIFEST = WINDOWS_MANIFEST
SETTINGS = "chrome-connection.json"
KEY = r"Software\Google\Chrome\NativeMessagingHosts" + "\\" + chrome_collector.HOST
VIEWS = (winreg.KEY_WOW64_32KEY, winreg.KEY_WOW64_64KEY)
FILE_FLAG_FIRST_PIPE_INSTANCE = 0x80000
PIPE_REJECT_REMOTE_CLIENTS = 0x8
SECURITY_IDENTIFICATION = 0x10000  # Win32 SECURITY_IMPERSONATION_LEVEL shifted into CreateFile flags.


@contextmanager
def managed_handle(handle):
    try:
        yield handle
    finally:
        handle.Close()


def registered_path(view: int) -> str | None:
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, KEY, 0, winreg.KEY_READ | view) as key:
            value, kind = winreg.QueryValueEx(key, "")
            if kind != winreg.REG_SZ:
                raise ValueError("An unexpected native host registration already exists.")
            return value
    except FileNotFoundError:
        return None


def register(root: Path, state: Path, uid: str, server: str, extension_id: str) -> None:
    """Install the exact unpacked extension's host without replacing another connection."""
    role = chrome_collector.read_role(uid, server)
    if not re.fullmatch(r"[a-p]{32}", extension_id):
        raise ValueError("Copy the extension ID from chrome://extensions.")
    launcher = root / "ChromeHost.exe"
    if not launcher.is_file() or not (root / "Chrome Extension" / "manifest.json").is_file():
        raise ValueError("Extract the complete Windows companion first.")
    origin = f"chrome-extension://{extension_id}/"
    settings = root / SETTINGS
    manifest = state / MANIFEST
    if settings.exists() or manifest.exists() or any(registered_path(view) is not None for view in VIEWS):
        raise ValueError("A regular Chrome connection already exists. Disconnect it from its original folder first.")
    state.mkdir(parents=True, exist_ok=True)
    created = []
    try:
        for path, data in ((settings, {"state": str(state), "role": role, "origin": origin}),
                           (manifest, {"name": chrome_collector.HOST, "description": "Dear Little Planet Collector",
                                       "path": str(launcher), "type": "stdio", "allowed_origins": [origin]})):
            with path.open("x", encoding="utf-8") as handle:
                created.append(path)
                json.dump(data, handle)
        # CreateKeyEx's disposition distinguishes creation from opening an
        # existing key, including a second installer racing the preflight.
        key, disposition = win32api.RegCreateKeyEx(win32con.HKEY_CURRENT_USER, KEY,
                                                   win32con.KEY_SET_VALUE | VIEWS[0])
        with managed_handle(key):
            if disposition != winreg.REG_CREATED_NEW_KEY:
                raise ValueError("A regular Chrome connection already exists.")
            try:
                win32api.RegSetValueEx(key, "", 0, win32con.REG_SZ, str(manifest))
            except pywintypes.error:
                winreg.DeleteKeyEx(winreg.HKEY_CURRENT_USER, KEY, VIEWS[0])
                raise
    except (OSError, ValueError, pywintypes.error) as exc:
        # If registration took effect, leave the files so disconnect can recover the exact connection.
        if registered_path(VIEWS[0]) != str(manifest):
            for path in created:
                path.unlink()
        if isinstance(exc, pywintypes.error):
            raise OSError("Could not register the current-user Chrome native host.") from exc
        raise


def disconnect(root: Path) -> None:
    """Remove only this folder's registered host and preserve every saved reading."""
    settings = root / SETTINGS
    if not settings.is_file():
        raise ValueError("No regular Chrome connection was installed from this folder.")
    config = json.loads(settings.read_text(encoding="utf-8"))
    manifest = Path(config["state"]) / MANIFEST
    if manifest.exists():
        data = json.loads(manifest.read_text(encoding="utf-8"))
        if data.get("path") != str(root / "ChromeHost.exe") or data.get("allowed_origins") != [config["origin"]]:
            raise ValueError("The manifest belongs to a different connection.")
    for view in VIEWS:
        if registered_path(view) == str(manifest):
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, KEY, 0, winreg.KEY_READ | view) as key:
                if winreg.QueryInfoKey(key)[:2] != (0, 1):
                    raise ValueError("The host registry entry contains unexpected data.")
            winreg.DeleteKeyEx(winreg.HKEY_CURRENT_USER, KEY, view)
    manifest.unlink(missing_ok=True)
    settings.unlink()


def native(root: Path, caller: str) -> None:
    """Read the selected journal from installation state, never from browser arguments."""
    try:
        config = json.loads((root / SETTINGS).read_text(encoding="utf-8"))
        state = Path(config["state"])
        role = chrome_collector.read_role(**config["role"])
        if registered_path(VIEWS[0]) != str(state / MANIFEST):
            raise ValueError("The connection is no longer registered.")
    except (OSError, ValueError, KeyError, TypeError):
        chrome_collector.write_message(sys.stdout.buffer, {"status": "browser_unavailable"})
        return
    chrome_collector.native_session(state, role, config["origin"], caller)


def pipe_name(directory: Path) -> str:
    """Derive a stable local pipe identity from the selected journal directory."""
    digest = hashlib.sha256(os.path.normcase(str(directory.resolve())).encode("utf-8")).hexdigest()
    return r"\\.\pipe\PetitPlanetRefresh-" + digest


def send_refresh(directory: Path, message: bytes) -> None:
    """Send a fixed refresh source to the current user's listener."""
    name = pipe_name(directory)

    def connect():
        # A predictable pipe name may belong to a different server. This
        # message-only client grants identification but no ability to act as us.
        return win32file.CreateFile(name, win32con.GENERIC_WRITE, 0, None, win32con.OPEN_EXISTING,
                                    win32con.SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, None)

    try:
        try:
            handle = connect()
        except pywintypes.error as exc:
            if exc.winerror != winerror.ERROR_PIPE_BUSY:
                raise
            # A different source may be crossing the same short message pipe.
            # No bytes were sent, so waiting for the next instance is safe.
            win32pipe.WaitNamedPipe(name, 1000)
            handle = connect()
        with managed_handle(handle) as pipe:
            win32file.WriteFile(pipe, message)
    except pywintypes.error as exc:
        raise OSError("Regular Chrome collector is unavailable.") from exc


def serve_refreshes(directory: Path, incoming, outgoing) -> None:
    """Expose a message-only, local pipe whose DACL grants access to the current user."""
    try:
        _serve_refreshes(directory, incoming, outgoing)
    except pywintypes.error as exc:
        raise OSError("Regular Chrome refresh pipe is unavailable.") from exc


def _serve_refreshes(directory: Path, incoming, outgoing) -> None:
    with managed_handle(win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)) as token:
        sid, _ = win32security.GetTokenInformation(token, win32security.TokenUser)
    acl = win32security.ACL()
    acl.AddAccessAllowedAce(win32security.ACL_REVISION, win32con.GENERIC_ALL, sid)
    security = pywintypes.SECURITY_ATTRIBUTES()
    security.SECURITY_DESCRIPTOR.SetSecurityDescriptorDacl(True, acl, False)
    # First-instance prevents a second listener; reject remote clients even with a matching SID.
    with managed_handle(win32pipe.CreateNamedPipe(pipe_name(directory), win32pipe.PIPE_ACCESS_INBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE |
                                                 win32con.FILE_FLAG_OVERLAPPED,
                                                 win32pipe.PIPE_TYPE_MESSAGE | win32pipe.PIPE_READMODE_MESSAGE | PIPE_REJECT_REMOTE_CLIENTS,
                                                 1, 0, 32, 0, security)) as pipe:
        with managed_handle(win32event.CreateEvent(None, True, False, None)) as closed:
            def wait_for_chrome():
                try:
                    os.read(incoming.fileno(), 1)
                finally:
                    win32event.SetEvent(closed)

            threading.Thread(target=wait_for_chrome, daemon=True).start()
            chrome_collector.write_message(outgoing, {"status": "listening"})
            with managed_handle(win32event.CreateEvent(None, True, False, None)) as completed:
                while True:
                    overlap = pywintypes.OVERLAPPED()
                    overlap.hEvent = completed
                    win32event.ResetEvent(completed)
                    try:
                        code = win32pipe.ConnectNamedPipe(pipe, overlap)
                    except pywintypes.error as exc:
                        if exc.winerror != winerror.ERROR_PIPE_CONNECTED:
                            raise
                        code = winerror.ERROR_PIPE_CONNECTED
                    if code == winerror.ERROR_IO_PENDING and not wait_io(pipe, overlap, closed, completed):
                        return
                    try:
                        win32event.ResetEvent(completed)
                        code, data = win32file.ReadFile(pipe, 32, overlap)
                        if code == winerror.ERROR_IO_PENDING:
                            if not wait_io(pipe, overlap, closed, completed):
                                return
                        size = win32file.GetOverlappedResult(pipe, overlap, False)
                        if source := chrome_collector.REQUESTS.get(bytes(data)[:size]):
                            chrome_collector.write_message(outgoing, {"source": source})
                    except pywintypes.error as exc:
                        if exc.winerror not in (winerror.ERROR_BROKEN_PIPE, winerror.ERROR_MORE_DATA, winerror.ERROR_NO_DATA):
                            raise
                    finally:
                        win32pipe.DisconnectNamedPipe(pipe)


def wait_io(pipe, overlap, closed, completed) -> bool:
    if win32event.WaitForMultipleObjects((closed, completed), False, win32event.INFINITE) == win32event.WAIT_OBJECT_0:
        # All overlapped operations are issued by this thread. Complete the
        # cancellation before releasing the OVERLAPPED and its event.
        win32file.CancelIo(pipe)
        try:
            win32file.GetOverlappedResult(pipe, overlap, True)
        except pywintypes.error as exc:
            if exc.winerror != winerror.ERROR_OPERATION_ABORTED:
                raise
        return False
    win32file.GetOverlappedResult(pipe, overlap, False)
    return True
