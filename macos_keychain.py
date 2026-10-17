"""Read and write the local iOS backup passphrase in the macOS login keychain."""

from __future__ import annotations

import ctypes
import hashlib
import subprocess
from pathlib import Path


SERVICE = b"local.whatsapparchive.ios-backup"
ERR_SEC_ITEM_NOT_FOUND = -25300


class KeychainError(RuntimeError):
    pass


def _security_api():
    security = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
    security.SecKeychainFindGenericPassword.argtypes = [
        ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p,
        ctypes.c_uint32, ctypes.c_char_p, ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(ctypes.c_void_p),
    ]
    security.SecKeychainFindGenericPassword.restype = ctypes.c_int32
    security.SecKeychainAddGenericPassword.argtypes = [
        ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p,
        ctypes.c_uint32, ctypes.c_char_p, ctypes.c_uint32,
        ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p),
    ]
    security.SecKeychainAddGenericPassword.restype = ctypes.c_int32
    security.SecKeychainItemModifyAttributesAndData.argtypes = [
        ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p,
    ]
    security.SecKeychainItemModifyAttributesAndData.restype = ctypes.c_int32
    security.SecKeychainItemFreeContent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    security.SecKeychainItemFreeContent.restype = ctypes.c_int32
    core_foundation = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    core_foundation.CFRelease.argtypes = [ctypes.c_void_p]
    core_foundation.CFRelease.restype = None
    return security, core_foundation


def _account_for_backup(backup_dir: Path) -> bytes:
    canonical_path = str(backup_dir.expanduser().resolve()).encode("utf-8")
    return hashlib.sha256(canonical_path).hexdigest().encode("ascii")


def _find_item(security, account: bytes):
    password_length = ctypes.c_uint32()
    password_data = ctypes.c_void_p()
    item = ctypes.c_void_p()
    status = security.SecKeychainFindGenericPassword(
        None, len(SERVICE), SERVICE, len(account), account,
        ctypes.byref(password_length), ctypes.byref(password_data), ctypes.byref(item),
    )
    if status == ERR_SEC_ITEM_NOT_FOUND:
        return None, None, 0, None
    if status != 0:
        raise KeychainError(f"Schlüsselbund konnte nicht gelesen werden (OSStatus {status}).")
    return item, password_data, password_length.value, status


def get_password(backup_dir: Path) -> str | None:
    security, core_foundation = _security_api()
    account = _account_for_backup(backup_dir)
    item, password_data, password_length, _ = _find_item(security, account)
    if item is None:
        return None
    try:
        return ctypes.string_at(password_data, password_length).decode("utf-8")
    finally:
        security.SecKeychainItemFreeContent(None, password_data)
        core_foundation.CFRelease(item)


def save_password(backup_dir: Path, password: str) -> None:
    security, core_foundation = _security_api()
    account = _account_for_backup(backup_dir)
    password_bytes = password.encode("utf-8")
    item, password_data, _password_length, _ = _find_item(security, account)
    if password_data:
        security.SecKeychainItemFreeContent(None, password_data)
    if item is not None:
        try:
            password_buffer = ctypes.create_string_buffer(password_bytes)
            status = security.SecKeychainItemModifyAttributesAndData(
                item, None, len(password_bytes), ctypes.cast(password_buffer, ctypes.c_void_p),
            )
        finally:
            core_foundation.CFRelease(item)
    else:
        item = ctypes.c_void_p()
        password_buffer = ctypes.create_string_buffer(password_bytes)
        status = security.SecKeychainAddGenericPassword(
            None, len(SERVICE), SERVICE, len(account), account, len(password_bytes),
            ctypes.cast(password_buffer, ctypes.c_void_p), ctypes.byref(item),
        )
        if item:
            core_foundation.CFRelease(item)
    if status != 0:
        raise KeychainError(f"Passwort konnte nicht im macOS-Schlüsselbund gespeichert werden (OSStatus {status}).")


def password_from_dialog() -> str:
    script = (
        'text returned of (display dialog '
        '"Passwort für das verschlüsselte iOS-Backup eingeben. Es wird lokal im macOS-Schlüsselbund gespeichert:" '
        'default answer "" with hidden answer '
        'buttons {"Abbrechen", "Speichern"} default button "Speichern")'
    )
    result = subprocess.run(
        ["/usr/bin/osascript", "-e", script], check=False, capture_output=True, text=True,
    )
    if result.returncode != 0:
        raise RuntimeError("Passworteingabe wurde abgebrochen oder konnte nicht geöffnet werden.")
    password = result.stdout.rstrip("\n")
    if not password:
        raise RuntimeError("Es wurde kein Backup-Passwort eingegeben.")
    return password


def backup_password(backup_dir: Path) -> str:
    password = get_password(backup_dir)
    if password is not None:
        return password
    password = password_from_dialog()
    save_password(backup_dir, password)
    return password
