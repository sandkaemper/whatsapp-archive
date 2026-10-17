#!/usr/bin/env python3
"""Extract WhatsApp's chat and contact databases from an encrypted local backup."""

from __future__ import annotations

import os
import plistlib
import sqlite3
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path, PurePosixPath

from iphone_backup_decrypt import EncryptedBackup
from iphone_backup_decrypt.exceptions import IncorrectPassphraseError
from iphone_backup_decrypt.utils import FilePlist
from macos_keychain import backup_password


DEFAULT_BACKUP_ROOT = Path.home() / "Library/Application Support/MobileSync/Backup"
WHATSAPP_DOMAIN = "AppDomainGroup-group.net.whatsapp.WhatsApp.shared"
CHAT_DB = "ChatStorage.sqlite"
CONTACT_DB = "ContactsV2.sqlite"
DEFAULT_OUTPUT = Path.home() / "Documents/WhatsAppArchive/Imports"
DEFAULT_MEDIA_OUTPUT = Path.home() / "Documents/WhatsAppArchive"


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

    password = ""
    backup = None
    destination: Path | None = None
    try:
        password = backup_password(backup_dir)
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

        media_database = sqlite3.connect(destination.as_uri() + "?mode=ro&immutable=1", uri=True)
        try:
            media_database.execute("PRAGMA query_only = ON")
            media_paths = sorted({
                row[0] for row in media_database.execute(
                    "SELECT ZMEDIALOCALPATH FROM ZWAMEDIAITEM "
                    "WHERE ZMEDIALOCALPATH IS NOT NULL AND ZMEDIALOCALPATH != ''"
                ) if isinstance(row[0], str)
            })
        finally:
            media_database.close()

        archive_root = DEFAULT_MEDIA_OUTPUT.resolve()
        archive_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(archive_root, 0o700)
        media_root = archive_root / "Media"
        media_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(media_root, 0o700)
        manifest_media: dict[str, bytes] = {}
        requested_paths = [f"Message/{path}" for path in media_paths]
        with backup.manifest_db_cursor() as cursor:
            for start in range(0, len(requested_paths), 400):
                batch = requested_paths[start:start + 400]
                if not batch:
                    continue
                placeholders = ",".join("?" for _ in batch)
                cursor.execute(
                    f"SELECT relativePath, file FROM Files WHERE domain = ? AND flags = 1 "
                    f"AND relativePath IN ({placeholders})",
                    (WHATSAPP_DOMAIN, *batch),
                )
                manifest_media.update(cursor.fetchall())

        copied = skipped = failed = 0
        failure_reasons: Counter[str] = Counter()
        for index, media_path in enumerate(media_paths, start=1):
            posix_path = PurePosixPath(media_path)
            if posix_path.is_absolute() or not posix_path.parts or any(part in ("", ".", "..") for part in posix_path.parts):
                failed += 1
                failure_reasons["Ungültiger Dateipfad"] += 1
                continue
            manifest_path = f"Message/{media_path}"
            metadata_blob = manifest_media.get(manifest_path)
            if metadata_blob is None:
                failed += 1
                failure_reasons["Datei fehlt im Backup-Manifest"] += 1
                continue
            destination_path = (archive_root / Path(*posix_path.parts)).resolve()
            if not destination_path.is_relative_to(archive_root):
                failed += 1
                failure_reasons["Dateipfad liegt außerhalb des Archivordners"] += 1
                continue
            try:
                file_metadata = FilePlist(metadata_blob)
                file_size = file_metadata.filesize
                mtime_value = file_metadata.mtime
                backup_mtime = (
                    mtime_value.timestamp() if isinstance(mtime_value, datetime)
                    else float(mtime_value or 0)
                )
                if destination_path.is_file():
                    local_mtime = destination_path.stat().st_mtime
                    if (backup_mtime and local_mtime >= backup_mtime) or (
                        not backup_mtime and file_size >= 0 and destination_path.stat().st_size == file_size
                    ):
                        skipped += 1
                        continue
                destination_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
                parent = destination_path.parent
                while parent != archive_root:
                    os.chmod(parent, 0o700)
                    parent = parent.parent
                backup.extract_file(
                    relative_path=manifest_path,
                    domain_like=WHATSAPP_DOMAIN,
                    output_filename=str(destination_path),
                )
                os.chmod(destination_path, 0o600)
                copied += 1
            except Exception:
                destination_path.unlink(missing_ok=True)
                failed += 1
                failure_reasons["Entschlüsselung oder Dateizugriff fehlgeschlagen"] += 1
            if index % 250 == 0 or index == len(media_paths):
                print(f"PROGRESS:Medien {index}/{len(media_paths)}", flush=True)

        print(
            f"Medienanhänge: {copied:,} neu kopiert, {skipped:,} bereits aktuell, "
            f"{failed:,} im Backup nicht verfügbar oder nicht lesbar."
        )
        for reason, count in failure_reasons.most_common():
            print(f"Medienhinweis: {count:,} – {reason}")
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
            try:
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
                    raise RuntimeError("Integritätsprüfung fehlgeschlagen")
                print(f"WhatsApp-Kontaktdatenbank geschützt extrahiert: {contacts_destination}")
            except Exception as error:
                contacts_destination.unlink(missing_ok=True)
                print(
                    f"Kontaktdatenbank konnte nicht neu extrahiert werden ({type(error).__name__}); "
                    "der Medienimport ist davon nicht betroffen.",
                    file=sys.stderr,
                )
        else:
            print("Keine eindeutige ContactsV2.sqlite im WhatsApp-Backup gefunden.")
        print("Nachrichteninhalte wurden nicht ausgegeben.")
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
