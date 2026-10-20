#!/usr/bin/env python3
"""Create a portable ZIP backup of the local WhatsApp archive."""

from __future__ import annotations

import hashlib
import json
import secrets
import sqlite3
import sys
import tempfile
from pathlib import Path
import pyzipper

ROOT = Path.home() / "Documents/WhatsAppArchive"
DB = ROOT / "Archive/whatsapp-archive.sqlite"
MERGES = ROOT / "Archive/chat-merges.json"
CHAT_NAMES = ROOT / "Archive/chat-names.json"


def file_hash(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def progress(percent: int, message: str) -> None:
    print(f"PROGRESS:{percent}:{message}", flush=True)


def main() -> int:
    if len(sys.argv) != 2:
        raise SystemExit("Aufruf: backup_archive.py ZIEL.zip")
    target = Path(sys.argv[1]).expanduser().resolve()
    password = sys.stdin.buffer.readline().rstrip(b"\r\n")
    if not password:
        raise ValueError("Kein Sicherungspasswort übergeben.")
    if not DB.is_file():
        raise FileNotFoundError(f"Archivdatenbank nicht gefunden: {DB}")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="whatsapp-archive-backup-") as temp:
        snapshot = Path(temp) / "whatsapp-archive.sqlite"
        progress(5, "Datenbank-Snapshot wird erstellt")
        with sqlite3.connect(DB) as source, sqlite3.connect(snapshot) as destination:
            source.backup(destination)
            # The viewer opens archives read-only. A standalone DELETE-journal
            # snapshot does not need adjacent WAL/SHM files to be readable.
            destination.execute("PRAGMA journal_mode = DELETE")
            if destination.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise RuntimeError("Die Archivdatenbank besteht die Integritätsprüfung nicht.")
        files = {"Archive/whatsapp-archive.sqlite": snapshot}
        if MERGES.is_file():
            files["Archive/chat-merges.json"] = MERGES
        if CHAT_NAMES.is_file():
            files["Archive/chat-names.json"] = CHAT_NAMES
        media_root = ROOT / "Media"
        if media_root.is_dir():
            for item in media_root.rglob("*"):
                if item.is_file() and not item.is_symlink():
                    files[item.relative_to(ROOT).as_posix()] = item
        manifest = {}
        total = max(len(files), 1)
        for index, (name, path) in enumerate(files.items(), start=1):
            manifest[name] = file_hash(path)
            progress(10 + int(index / total * 25), f"Dateien werden vorbereitet ({index}/{total})")
        temporary_target = target.with_name(target.name + ".tmp")
        salt = secrets.token_bytes(16)
        rounds = 600_000
        zip_password = hashlib.pbkdf2_hmac("sha256", password, salt, rounds).hex().encode("ascii")
        try:
            with pyzipper.AESZipFile(temporary_target, "w", compression=pyzipper.ZIP_DEFLATED, compresslevel=6) as archive:
                archive.setpassword(zip_password)
                archive.setencryption(pyzipper.WZ_AES, nbits=256)
                archive.comment = json.dumps({"kdf": "pbkdf2-sha256", "rounds": rounds, "salt": salt.hex()}).encode("utf-8")
                for index, (name, path) in enumerate(files.items(), start=1):
                    archive.write(path, name)
                    progress(35 + int(index / total * 64), f"Sicherung wird gepackt ({index}/{total})")
                archive.writestr("manifest.json", json.dumps({"format": 1, "sha256": manifest}, indent=2))
            temporary_target.replace(target)
        finally:
            temporary_target.unlink(missing_ok=True)
    progress(100, "Sicherung abgeschlossen")
    print(f"Sicherung erstellt: {target} ({len(files):,} Dateien)")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"Sicherung fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        raise SystemExit(1)
