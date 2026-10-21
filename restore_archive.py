#!/usr/bin/env python3
"""Validate and restore a WhatsAppArchive ZIP backup."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path, PurePosixPath

import pyzipper

DEFAULT_ROOT = Path.home() / "Documents/WhatsAppArchive"
ALLOWED_PREFIXES = ("Archive/", "Media/")
REQUIRED_DB = "Archive/whatsapp-archive.sqlite"


def progress(percent: int, message: str) -> None:
    print(f"PROGRESS:{percent}:{message}", flush=True)


def main() -> int:
    if len(sys.argv) not in (2, 3):
        raise SystemExit("Aufruf: restore_archive.py SICHERUNG.zip [ARCHIVORDNER]")
    source = Path(sys.argv[1]).expanduser().resolve()
    root = Path(sys.argv[2]).expanduser().resolve() if len(sys.argv) == 3 else DEFAULT_ROOT
    if not source.is_file():
        raise FileNotFoundError(f"Sicherung nicht gefunden: {source}")
    password = sys.stdin.buffer.readline().rstrip(b"\r\n")
    if not password:
        raise ValueError("Kein Sicherungspasswort eingegeben.")
    with pyzipper.AESZipFile(source) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError("Sicherung enthält doppelte Dateipfade.")
        if not archive.comment:
            raise ValueError("Die ZIP ist nicht passwortgeschützt oder hat ein unbekanntes Format.")
        keyinfo = json.loads(archive.comment)
        if keyinfo.get("kdf") != "pbkdf2-sha256" or not 100_000 <= int(keyinfo.get("rounds", 0)) <= 2_000_000:
            raise ValueError("Ungültige Schlüsselableitung in der Sicherung.")
        salt = bytes.fromhex(keyinfo["salt"])
        if len(salt) != 16:
            raise ValueError("Ungültiger Passwort-Salt in der Sicherung.")
        zip_password = hashlib.pbkdf2_hmac("sha256", password, salt, int(keyinfo["rounds"])).hex().encode("ascii")
        archive.setpassword(zip_password)
        try:
            manifest = json.loads(archive.read("manifest.json"))
        except RuntimeError as error:
            raise ValueError("Das Passwort stimmt nicht oder die ZIP-Sicherung ist beschädigt.") from error
        if manifest.get("format") != 1 or REQUIRED_DB not in manifest.get("sha256", {}):
            raise ValueError("Unbekanntes Sicherungsformat oder Archivdatenbank fehlt.")
        payload = set(manifest["sha256"])
        if payload != set(names) - {"manifest.json"}:
            raise ValueError("Dateiliste in der Sicherung stimmt nicht mit dem Manifest überein.")
        total = max(len(payload), 1)
        for index, name in enumerate(sorted(payload), start=1):
            relative = PurePosixPath(name)
            if relative.is_absolute() or ".." in relative.parts or not name.startswith(ALLOWED_PREFIXES):
                raise ValueError(f"Ungültiger Sicherungspfad: {name}")
            digest_builder = hashlib.sha256()
            try:
                with archive.open(name) as item:
                    for block in iter(lambda: item.read(1024 * 1024), b""):
                        digest_builder.update(block)
            except RuntimeError as error:
                raise ValueError("Das Passwort stimmt nicht oder die ZIP-Sicherung ist beschädigt.") from error
            digest = digest_builder.hexdigest()
            if digest != manifest["sha256"][name]:
                raise ValueError(f"Prüfsumme stimmt nicht: {name}")
            progress(int(index / total * 45), f"Sicherung wird geprüft ({index}/{total})")
        with tempfile.TemporaryDirectory(prefix="whatsapp-archive-restore-") as temp:
            stage = Path(temp) / "stage"
            for index, name in enumerate(sorted(payload), start=1):
                destination = stage / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                try:
                    with archive.open(name) as item, destination.open("wb") as output:
                        shutil.copyfileobj(item, output, length=1024 * 1024)
                except RuntimeError as error:
                    raise ValueError("Das Passwort stimmt nicht oder die ZIP-Sicherung ist beschädigt.") from error
                os.chmod(destination, 0o600)
                progress(45 + int(index / total * 45), f"Dateien werden entpackt ({index}/{total})")
            database_path = stage / REQUIRED_DB
            with sqlite3.connect(database_path) as database:
                if database.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                    raise ValueError("Die Archivdatenbank besteht die Integritätsprüfung nicht.")
                required_tables = {row[0] for row in database.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                if not {"chats", "messages", "media_references"}.issubset(required_tables):
                    raise ValueError("Die Datenbank hat nicht das erwartete WhatsAppArchive-Schema.")
                database.execute("PRAGMA journal_mode = DELETE")
                if database.execute("PRAGMA journal_mode").fetchone()[0].lower() != "delete":
                    raise ValueError("Die Archivdatenbank konnte nicht in ein eigenständiges SQLite-Format umgewandelt werden.")
            root.mkdir(parents=True, exist_ok=True, mode=0o700)
            archive_dir = root / "Archive"
            archive_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
            staged_media = stage / "Media"
            media_root = root / "Media"
            old_dir = Path(temp) / "previous"
            old_dir.mkdir()
            targets = [
                archive_dir / "whatsapp-archive.sqlite",
                archive_dir / "chat-merges.json",
                archive_dir / "chat-names.json",
                media_root,
            ]
            moved_old: list[tuple[Path, Path]] = []
            installed: list[Path] = []
            try:
                progress(95, "Archivdateien werden übernommen")
                for index, target in enumerate(targets):
                    if target.exists():
                        old = old_dir / str(index)
                        target.replace(old)
                        moved_old.append((old, target))
                for relative, target in (
                    (REQUIRED_DB, targets[0]),
                    ("Archive/chat-merges.json", targets[1]),
                    ("Archive/chat-names.json", targets[2]),
                ):
                    staged = stage / relative
                    if staged.exists():
                        staged.replace(target)
                        installed.append(target)
                if staged_media.exists():
                    staged_media.replace(media_root)
                    installed.append(media_root)
                os.chmod(archive_dir, 0o700)
                os.chmod(media_root, 0o700) if media_root.exists() else None
            except Exception:
                for target in reversed(installed):
                    if target.is_dir():
                        shutil.rmtree(target, ignore_errors=True)
                    else:
                        target.unlink(missing_ok=True)
                for old, target in reversed(moved_old):
                    old.replace(target)
                raise
    progress(100, "Wiederherstellung abgeschlossen")
    print(f"Archiv wiederhergestellt aus: {source}")
    print("Datenbank, Medien, Chat-Zusammenführungen und eigene Chatnamen wurden geprüft und übernommen.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"Wiederherstellung fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        raise SystemExit(1)
