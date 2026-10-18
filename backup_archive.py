#!/usr/bin/env python3
"""Create a portable ZIP backup of the local WhatsApp archive."""

from __future__ import annotations

import hashlib
import json
import sqlite3
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path.home() / "Documents/WhatsAppArchive"
DB = ROOT / "Archive/whatsapp-archive.sqlite"
MERGES = ROOT / "Archive/chat-merges.json"


def file_hash(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def main() -> int:
    if len(sys.argv) != 2:
        raise SystemExit("Aufruf: backup_archive.py ZIEL.zip")
    target = Path(sys.argv[1]).expanduser().resolve()
    if not DB.is_file():
        raise FileNotFoundError(f"Archivdatenbank nicht gefunden: {DB}")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="whatsapp-archive-backup-") as temp:
        snapshot = Path(temp) / "whatsapp-archive.sqlite"
        with sqlite3.connect(DB) as source, sqlite3.connect(snapshot) as destination:
            source.backup(destination)
            if destination.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise RuntimeError("Die Archivdatenbank besteht die Integritätsprüfung nicht.")
        files = {"Archive/whatsapp-archive.sqlite": snapshot}
        if MERGES.is_file():
            files["Archive/chat-merges.json"] = MERGES
        media_root = ROOT / "Media"
        if media_root.is_dir():
            for item in media_root.rglob("*"):
                if item.is_file() and not item.is_symlink():
                    files[item.relative_to(ROOT).as_posix()] = item
        manifest = {name: file_hash(path) for name, path in files.items()}
        temporary_target = target.with_name(target.name + ".tmp")
        try:
            with zipfile.ZipFile(temporary_target, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
                for name, path in files.items():
                    archive.write(path, name)
                archive.writestr("manifest.json", json.dumps({"format": 1, "sha256": manifest}, indent=2))
            temporary_target.replace(target)
        finally:
            temporary_target.unlink(missing_ok=True)
    print(f"Sicherung erstellt: {target} ({len(files):,} Dateien)")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"Sicherung fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        raise SystemExit(1)
