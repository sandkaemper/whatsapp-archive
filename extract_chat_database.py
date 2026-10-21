#!/usr/bin/env python3
"""Extract WhatsApp's chat and contact databases from an encrypted local backup."""

from __future__ import annotations

import os
import plistlib
import sqlite3
import sys
import uuid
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


def report_progress(percent: float, message: str) -> None:
    bounded = min(max(percent, 0), 100)
    print(f"PROGRESS:{bounded:.1f}:{message}", flush=True)


def extract_manifest_file(backup: EncryptedBackup, file_id: str, metadata_blob: bytes, destination: Path) -> None:
    """Decrypt a resolved manifest row without repeating its lookup and parsing."""
    file_metadata = FilePlist(metadata_blob)
    inner_key = backup.keybag.unwrap_key_for_class(
        file_metadata.protection_class,
        file_metadata.encryption_key,
    )
    # Reuse the same disk-decryption primitive as EncryptedBackup.extract_file.
    backup._decrypt_file_to_disk(
        file_id=file_id,
        key=inner_key,
        file_plist=file_metadata,
        output_filepath=str(destination),
    )


def ensure_private_parent(path: Path, archive_root: Path, hardened_directories: set[Path]) -> None:
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    parent = path
    while parent != archive_root:
        if parent not in hardened_directories:
            os.chmod(parent, 0o700)
            hardened_directories.add(parent)
        parent = parent.parent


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
    archive_root = Path(sys.argv[2]).expanduser().resolve() if len(sys.argv) > 2 else DEFAULT_MEDIA_OUTPUT.resolve()
    output_dir = archive_root / "Imports"
    backup_dir, output_dir = backup_dir.resolve(), output_dir.resolve()
    if not (backup_dir / "Manifest.db").is_file() or not (backup_dir / "Manifest.plist").is_file():
        print("Kein vollständiges iOS-Backup-Manifest im angegebenen Ordner gefunden.", file=sys.stderr)
        return 2

    password = ""
    backup = None
    destination: Path | None = None
    contacts_destination: Path | None = None
    try:
        report_progress(0, "Backup wird geprüft und entschlüsselt …")
        password = backup_password(backup_dir)
        backup = EncryptedBackup(backup_directory=str(backup_dir), passphrase=password)
        backup._decrypt_manifest_db_file()
        password = ""
        report_progress(5, "WhatsApp-Datenbank wird im Backup gesucht …")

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

        report_progress(8, "ChatStorage-Datenbank wird entschlüsselt …")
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
        report_progress(15, "Medienanhänge werden vorbereitet …")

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
        report_progress(18, f"{len(media_paths):,} Medienanhänge werden ausgewertet …")

        archive_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(archive_root, 0o700)
        media_root = archive_root / "Media"
        media_root.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(media_root, 0o700)
        manifest_media: dict[str, tuple[str, bytes]] = {}
        requested_paths = [f"Message/{path}" for path in media_paths]
        with backup.manifest_db_cursor() as cursor:
            for start in range(0, len(requested_paths), 400):
                batch = requested_paths[start:start + 400]
                if not batch:
                    continue
                placeholders = ",".join("?" for _ in batch)
                cursor.execute(
                    f"SELECT relativePath, fileID, file FROM Files WHERE domain = ? AND flags = 1 "
                    f"AND relativePath IN ({placeholders})",
                    (WHATSAPP_DOMAIN, *batch),
                )
                manifest_media.update({relative_path: (file_id, metadata) for relative_path, file_id, metadata in cursor.fetchall()})

        copied = skipped = failed = 0
        failure_reasons: Counter[str] = Counter()
        hardened_directories = {archive_root, media_root}
        for index, media_path in enumerate(media_paths, start=1):
            posix_path = PurePosixPath(media_path)
            if posix_path.is_absolute() or not posix_path.parts or any(part in ("", ".", "..") for part in posix_path.parts):
                failed += 1
                failure_reasons["Ungültiger Dateipfad"] += 1
                continue
            manifest_path = f"Message/{media_path}"
            manifest_entry = manifest_media.get(manifest_path)
            if manifest_entry is None:
                failed += 1
                failure_reasons["Datei fehlt im Backup-Manifest"] += 1
                continue
            file_id, metadata_blob = manifest_entry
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
                ensure_private_parent(destination_path.parent, archive_root, hardened_directories)
                extract_manifest_file(backup, file_id, metadata_blob, destination_path)
                os.chmod(destination_path, 0o600)
                copied += 1
            except Exception:
                destination_path.unlink(missing_ok=True)
                failed += 1
                failure_reasons["Entschlüsselung oder Dateizugriff fehlgeschlagen"] += 1
            if index % 250 == 0 or index == len(media_paths):
                media_progress = index / len(media_paths) if media_paths else 1
                report_progress(18 + 45 * media_progress, f"Medien {index:,}/{len(media_paths):,}")

        if not media_paths:
            report_progress(63, "Keine Medienanhänge gefunden.")

        print(
            f"Medienanhänge: {copied:,} neu kopiert, {skipped:,} bereits aktuell, "
            f"{failed:,} im Backup nicht verfügbar oder nicht lesbar."
        )
        for reason, count in failure_reasons.most_common():
            print(f"Medienhinweis: {count:,} – {reason}")
        report_progress(65, "Kontaktdatenbank wird geprüft …")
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

        # WhatsApp stores additional signed-in iOS accounts in separate per-account
        # databases under data/<UUID>/ instead of adding an account column to the
        # main ChatStorage.sqlite.
        print(f"ACCOUNT_SOURCE\tprimary\tHauptkonto\t{destination}\t{contacts_destination or '-'}")
        with backup.manifest_db_cursor() as cursor:
            cursor.execute(
                "SELECT domain,relativePath FROM Files WHERE domain=? AND flags=1 "
                "AND relativePath LIKE 'data/%/ChatStorage.sqlite' ORDER BY relativePath",
                (WHATSAPP_DOMAIN,),
            )
            account_rows = cursor.fetchall()
        report_progress(68, f"{len(account_rows):,} weitere WhatsApp-Konten werden geprüft …")
        account_count = len(account_rows)
        for account_index, (account_domain, account_path) in enumerate(account_rows, start=2):
            account_number = account_index - 1
            account_base = 70 + 28 * (account_number - 1) / max(account_count, 1)
            account_span = 28 / max(account_count, 1)
            parts = PurePosixPath(account_path).parts
            if len(parts) != 3 or parts[0] != "data" or parts[2] != CHAT_DB:
                continue
            try:
                account_id = str(uuid.UUID(parts[1]))
            except ValueError:
                continue
            account_db_path = output_dir / f"ChatStorage-{account_id}-{timestamp}.sqlite"
            report_progress(account_base + account_span * 0.05, f"Zusatzkonto {account_number}: Chatdatenbank wird extrahiert …")
            backup.extract_file(
                relative_path=account_path,
                domain_like=account_domain,
                output_filename=str(account_db_path),
            )
            os.chmod(account_db_path, 0o600)
            account_db = sqlite3.connect(str(account_db_path))
            try:
                account_db.execute("PRAGMA query_only = ON")
                if account_db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                    raise RuntimeError(f"Integritätsprüfung fehlgeschlagen: {account_path}")
                media_paths = sorted({
                    row[0] for row in account_db.execute(
                        "SELECT ZMEDIALOCALPATH FROM ZWAMEDIAITEM "
                        "WHERE ZMEDIALOCALPATH IS NOT NULL AND ZMEDIALOCALPATH != ''"
                    ) if isinstance(row[0], str)
                })
            finally:
                account_db.close()

            account_contacts_path = f"data/{account_id}/{CONTACT_DB}"
            with backup.manifest_db_cursor() as cursor:
                cursor.execute(
                    "SELECT domain,relativePath FROM Files WHERE domain=? AND relativePath=? AND flags=1",
                    (WHATSAPP_DOMAIN, account_contacts_path),
                )
                contact_row = cursor.fetchone()
            account_contacts_destination = "-"
            if contact_row:
                account_contacts_destination_path = output_dir / f"ContactsV2-{account_id}-{timestamp}.sqlite"
                backup.extract_file(
                    relative_path=contact_row[1], domain_like=contact_row[0],
                    output_filename=str(account_contacts_destination_path),
                )
                os.chmod(account_contacts_destination_path, 0o600)
                account_contacts_destination = str(account_contacts_destination_path)

            requested_paths = [f"data/{account_id}/Message/{path}" for path in media_paths]
            account_manifest_media: dict[str, tuple[str, bytes]] = {}
            with backup.manifest_db_cursor() as cursor:
                for start in range(0, len(requested_paths), 400):
                    batch = requested_paths[start:start + 400]
                    if not batch:
                        continue
                    placeholders = ",".join("?" for _ in batch)
                    cursor.execute(
                        f"SELECT relativePath,fileID,file FROM Files WHERE domain=? AND flags=1 "
                        f"AND relativePath IN ({placeholders})",
                        (account_domain, *batch),
                    )
                    account_manifest_media.update({relative_path: (file_id, metadata) for relative_path, file_id, metadata in cursor.fetchall()})
            report_progress(account_base + account_span * 0.18, f"Zusatzkonto {account_number}: Medien werden extrahiert …")
            for media_index, media_path in enumerate(media_paths, start=1):
                posix_path = PurePosixPath(media_path)
                if posix_path.is_absolute() or not posix_path.parts or any(
                    part in ("", ".", "..") for part in posix_path.parts
                ):
                    continue
                manifest_path = f"data/{account_id}/Message/{media_path}"
                manifest_entry = account_manifest_media.get(manifest_path)
                if manifest_entry is None:
                    continue
                file_id, metadata_blob = manifest_entry
                target_relative = Path("Media") / account_id / Path(*posix_path.parts[1:])
                target = (archive_root / target_relative).resolve()
                if not target.is_relative_to(archive_root):
                    continue
                try:
                    ensure_private_parent(target.parent, archive_root, hardened_directories)
                    extract_manifest_file(backup, file_id, metadata_blob, target)
                    os.chmod(target, 0o600)
                except Exception:
                    target.unlink(missing_ok=True)
                if media_index % 250 == 0 or media_index == len(media_paths):
                    account_media_progress = media_index / len(media_paths) if media_paths else 1
                    report_progress(
                        account_base + account_span * (0.18 + 0.78 * account_media_progress),
                        f"Zusatzkonto {account_number}: Medien {media_index:,}/{len(media_paths):,}",
                    )
            print(
                f"ACCOUNT_SOURCE\t{account_id}\tZusatzkonto {account_index - 1}\t"
                f"{account_db_path}\t{account_contacts_destination}"
            )
        if account_count == 0:
            report_progress(98, "Extraktion wird abgeschlossen …")
        report_progress(100, "Backup-Extraktion abgeschlossen.")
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
