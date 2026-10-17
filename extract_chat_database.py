#!/usr/bin/env python3
"""Extract WhatsApp's chat and contact databases from an encrypted local backup."""

from __future__ import annotations

import os
import plistlib
import sqlite3
import subprocess
import sys
from datetime import datetime
from pathlib import Path

from iphone_backup_decrypt import EncryptedBackup
from iphone_backup_decrypt.exceptions import IncorrectPassphraseError


DEFAULT_BACKUP_ROOT = Path.home() / "Library/Application Support/MobileSync/Backup"
WHATSAPP_DOMAIN = "AppDomainGroup-group.net.whatsapp.WhatsApp.shared"
CHAT_DB = "ChatStorage.sqlite"
CONTACT_DB = "ContactsV2.sqlite"
DEFAULT_OUTPUT = Path.home() / "Documents/WhatsAppArchive/Imports"


def password_from_macos_dialog() -> str:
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
    output_dir = Path(sys.argv[2]).expanduser() if len(sys.argv) > 2 else DEFAULT_OUTPUT
    backup_dir, output_dir = backup_dir.resolve(), output_dir.resolve()
    if not (backup_dir / "Manifest.db").is_file() or not (backup_dir / "Manifest.plist").is_file():
        print("Kein vollständiges iOS-Backup-Manifest im angegebenen Ordner gefunden.", file=sys.stderr)
        return 2

    password = password_from_macos_dialog()
    backup = None
    destination: Path | None = None
    try:
        backup = EncryptedBackup(backup_directory=str(backup_dir), passphrase=password)
        backup._decrypt_manifest_db_file()
        password = ""

        # Require one exact manifest row before extracting anything.
        with backup.manifest_db_cursor() as cursor:
            cursor.execute(
                "SELECT domain, relativePath, file FROM Files "
                "WHERE domain = ? AND relativePath = ? AND flags = 1",
                (WHATSAPP_DOMAIN, CHAT_DB),
            )
            rows = cursor.fetchall()
        if len(rows) != 1:
            print(f"Erwartete genau einen Manifest-Eintrag für {CHAT_DB}; gefunden: {len(rows)}.", file=sys.stderr)
            return 4

        metadata = plistlib.loads(rows[0][2])
        expected_size = metadata.get("Size")
        output_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.umask(0o077)
        timestamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        destination = output_dir / f"ChatStorage-{timestamp}.sqlite"
        suffix = 1
        while destination.exists():
            destination = output_dir / f"ChatStorage-{timestamp}-{suffix}.sqlite"
            suffix += 1

        backup.extract_file(
            relative_path=CHAT_DB,
            domain_like=WHATSAPP_DOMAIN,
            output_filename=str(destination),
        )
        os.chmod(destination, 0o600)

        connection = sqlite3.connect(str(destination))
        try:
            connection.execute("PRAGMA query_only = ON")
            integrity = connection.execute("PRAGMA quick_check").fetchone()[0]
            table_count = connection.execute(
                "SELECT count(*) FROM sqlite_master WHERE type='table'"
            ).fetchone()[0]
        finally:
            connection.close()

        actual_size = destination.stat().st_size
        print("ChatStorage.sqlite entschlüsselt und geprüft.")
        print(f"Datei: {destination}")
        print(f"Größe: {actual_size:,} Bytes" + (f" (Manifest: {expected_size:,} Bytes)" if expected_size else ""))
        print(f"SQLite-Prüfung: {integrity}; Tabellen: {table_count}")
        with backup.manifest_db_cursor() as cursor:
            cursor.execute(
                "SELECT domain, relativePath FROM Files WHERE domain = ? "
                "AND relativePath = ? AND flags = 1",
                (WHATSAPP_DOMAIN, CONTACT_DB),
            )
            contact_rows = cursor.fetchall()
        if len(contact_rows) == 1:
            contact_domain, contact_relative_path = contact_rows[0]
            contacts_destination = output_dir / f"ContactsV2-{timestamp}.sqlite"
            suffix = 1
            while contacts_destination.exists():
                contacts_destination = output_dir / f"ContactsV2-{timestamp}-{suffix}.sqlite"
                suffix += 1
            backup.extract_file(
                relative_path=contact_relative_path,
                domain_like=contact_domain,
                output_filename=str(contacts_destination),
            )
            os.chmod(contacts_destination, 0o600)
            contacts_db = sqlite3.connect(str(contacts_destination))
            try:
                contacts_integrity = contacts_db.execute("PRAGMA quick_check").fetchone()[0]
            finally:
                contacts_db.close()
            if contacts_integrity != "ok":
                raise RuntimeError("Die extrahierte ContactsV2.sqlite besteht die Integritätsprüfung nicht.")
            print(f"WhatsApp-Kontaktdatenbank ebenfalls geschützt extrahiert: {contacts_destination}")
        else:
            print("Keine eindeutige ContactsV2.sqlite im WhatsApp-Backup gefunden.")
        print("Es wurden keine Nachrichteninhalte ausgegeben und keine Medien extrahiert.")
        return 0
    except IncorrectPassphraseError:
        print("Das Backup-Passwort wurde nicht akzeptiert.", file=sys.stderr)
        return 3
    except Exception as error:
        if destination is not None and destination.exists():
            print(f"SQLite-Prüfung fehlgeschlagen; die entschlüsselte Datei bleibt geschützt hier: {destination}", file=sys.stderr)
        print(f"Extraktion/Prüfung fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        password = ""
        if backup is not None:
            backup._cleanup()
            backup._temporary_folder = None


if __name__ == "__main__":
    raise SystemExit(main())
