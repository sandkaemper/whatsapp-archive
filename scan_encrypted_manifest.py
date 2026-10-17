#!/usr/bin/env python3
"""Read an encrypted Finder backup's manifest and report WhatsApp file entries."""

from __future__ import annotations

import os
import sqlite3
import subprocess
import sys
from pathlib import Path

from iphone_backup_decrypt import EncryptedBackup
from iphone_backup_decrypt.exceptions import IncorrectPassphraseError


DEFAULT_BACKUP_ROOT = Path.home() / "Library/Application Support/MobileSync/Backup"


def password_from_macos_dialog() -> str:
    # The password is entered in a native hidden-answer dialog. It is never an
    # argument to this process, printed, or written to disk by this script.
    script = (
        'text returned of (display dialog '
        '"Passwort für das verschlüsselte iOS-Backup eingeben:" '
        'default answer "" with hidden answer '
        'buttons {"Abbrechen", "Entschlüsseln"} default button "Entschlüsseln")'
    )
    result = subprocess.run(
        ["/usr/bin/osascript", "-e", script],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError("Passworteingabe wurde abgebrochen oder konnte nicht geöffnet werden.")
    return result.stdout.rstrip("\n")


def default_backup() -> Path:
    candidates = [
        path for path in DEFAULT_BACKUP_ROOT.iterdir()
        if path.is_dir() and (path / "Manifest.db").is_file() and (path / "Manifest.plist").is_file()
    ] if DEFAULT_BACKUP_ROOT.is_dir() else []
    if not candidates:
        raise FileNotFoundError(f"Kein Finder-Backup unter {DEFAULT_BACKUP_ROOT} gefunden; Backup-Pfad als Argument angeben.")
    return max(candidates, key=lambda path: (path / "Manifest.plist").stat().st_mtime)


def main() -> int:
    try:
        backup_dir = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else default_backup()
    except FileNotFoundError as error:
        print(error, file=sys.stderr)
        return 2
    backup_dir = backup_dir.resolve()
    if not (backup_dir / "Manifest.db").is_file() or not (backup_dir / "Manifest.plist").is_file():
        print("Kein vollständiges iOS-Backup-Manifest im angegebenen Ordner gefunden.", file=sys.stderr)
        return 2

    password = password_from_macos_dialog()
    backup = None
    try:
        backup = EncryptedBackup(backup_directory=str(backup_dir), passphrase=password)
        # Force manifest decryption, then release our own reference to the secret.
        backup._decrypt_manifest_db_file()
        password = ""

        db_path = Path(backup._temp_decrypted_manifest_db_path).resolve()
        connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        try:
            rows = connection.execute(
                "SELECT domain, relativePath FROM Files "
                "WHERE lower(domain) LIKE '%whatsapp%' "
                "ORDER BY domain, relativePath"
            )
            matches = list(rows)
        finally:
            connection.close()

        grouped: dict[str, list[str]] = {}
        for domain, relative_path in matches:
            grouped.setdefault(domain, []).append(relative_path)

        total = sum(map(len, grouped.values()))
        print(f"Backup-Manifest erfolgreich entschlüsselt; {total} WhatsApp-Dateieinträge.")
        if not grouped:
            print("Keine Manifest-Domain mit 'whatsapp' gefunden.")
            return 0

        for domain, paths in grouped.items():
            print(f"\n{domain} ({len(paths)} Einträge)")
        main_domain = "AppDomain-net.whatsapp.WhatsApp"
        print(f"\nHaupt-App-Domain vorhanden: {'ja' if main_domain in grouped else 'nein'}")

        database_markers = (".sqlite", ".db")
        candidates = [
            (domain, Path(path).name)
            for domain, paths in grouped.items()
            for path in paths
            if Path(path).name.lower().endswith(database_markers)
        ]
        print(f"Mögliche Chat-/Datenbankpfade: {len(candidates)}")
        for domain, path in candidates:
            print(f"  {domain}: {path}")
        if not candidates:
            print("Keine offensichtliche Chat-Datenbank oder ChatStorage-Datei im Manifest gefunden.")
        print("\nEs wurden nur Manifest-Metadaten gelesen; keine Backup-Dateien oder Chat-Inhalte wurden extrahiert.")
        return 0
    except IncorrectPassphraseError:
        print("Das Backup-Passwort wurde nicht akzeptiert.", file=sys.stderr)
        return 3
    except Exception as error:
        print(f"Manifest-Check fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        password = ""
        if backup is not None:
            backup._cleanup()
            # The library's destructor calls _cleanup again; mark its temp
            # directory as absent so cleanup remains idempotent at shutdown.
            backup._temporary_folder = None


if __name__ == "__main__":
    raise SystemExit(main())
