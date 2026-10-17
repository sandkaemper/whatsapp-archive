#!/usr/bin/env python3
"""Compare the local chat archive with its extracted source and backup manifest."""

from __future__ import annotations

import hashlib
import sqlite3
import subprocess
import sys
from pathlib import Path

from iphone_backup_decrypt import EncryptedBackup
from iphone_backup_decrypt.utils import FilePlist


BACKUP_ROOT = Path.home() / "Library/Application Support/MobileSync/Backup"
IMPORTS = Path.home() / "Documents/WhatsAppArchive/Imports"
ARCHIVE = Path.home() / "Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite"
WHATSAPP_DOMAIN = "AppDomainGroup-group.net.whatsapp.WhatsApp.shared"
APPLE_EPOCH_OFFSET = 978_307_200


def password_from_dialog() -> str:
    script = (
        'text returned of (display dialog '
        '"Passwort für das verschlüsselte iOS-Backup eingeben:" '
        'default answer "" with hidden answer '
        'buttons {"Abbrechen", "Prüfen"} default button "Prüfen")'
    )
    result = subprocess.run(
        ["/usr/bin/osascript", "-e", script], capture_output=True, text=True
    )
    if result.returncode:
        raise RuntimeError("Passworteingabe abgebrochen oder Dialog nicht verfügbar.")
    return result.stdout.rstrip("\n")


def latest_backup() -> Path | None:
    candidates = [
        path for path in BACKUP_ROOT.iterdir()
        if path.is_dir() and (path / "Manifest.db").is_file() and (path / "Manifest.plist").is_file()
    ] if BACKUP_ROOT.is_dir() else []
    return max(candidates, key=lambda path: (path / "Manifest.plist").stat().st_mtime) if candidates else None


def latest_source() -> Path | None:
    candidates = sorted(IMPORTS.glob("ChatStorage-*.sqlite"), key=lambda path: path.stat().st_mtime)
    return candidates[-1] if candidates else None


def chat_id(jid: str) -> str:
    return hashlib.sha256(jid.encode("utf-8")).hexdigest()


def message_id(jid: str, stanza_id: str | None, row_id: int, *, duplicate_stanza: bool = False) -> str:
    stable = f"stanza:{stanza_id}" if stanza_id else f"row:{row_id}"
    if stanza_id and duplicate_stanza:
        stable += f":row:{row_id}"
    return hashlib.sha256(f"{chat_id(jid)}\0{stable}".encode("utf-8")).hexdigest()


def source_hash(chat: str, stanza: str | None, sender: str | None, date: float | None,
                message_type: object, is_from_me: object, body: str | None, media_id: object) -> str:
    values = (chat, stanza, sender, date, message_type, is_from_me, body, media_id)
    normalized = "\x1f".join("" if value is None else str(value) for value in values)
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


def main() -> int:
    backup_path = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else latest_backup()
    source_path = Path(sys.argv[2]).expanduser() if len(sys.argv) > 2 else latest_source()
    archive_path = Path(sys.argv[3]).expanduser() if len(sys.argv) > 3 else ARCHIVE
    if backup_path is None or source_path is None:
        print("Backup oder ChatStorage-Export nicht gefunden; Pfade als Argumente angeben.", file=sys.stderr)
        return 2
    backup_path, source_path, archive_path = backup_path.resolve(), source_path.resolve(), archive_path.resolve()
    for path in (source_path, archive_path):
        if not path.is_file():
            print(f"Datei nicht gefunden: {path}", file=sys.stderr)
            return 2

    source_db = sqlite3.connect(source_path.as_uri() + "?mode=ro&immutable=1", uri=True)
    archive_db = sqlite3.connect(archive_path.as_uri() + "?mode=ro&immutable=1", uri=True)
    backup_reader = None
    password = ""
    try:
        source_db.execute("PRAGMA query_only = ON")
        archive_db.execute("PRAGMA query_only = ON")
        source_integrity = source_db.execute("PRAGMA quick_check").fetchone()[0]
        archive_integrity = archive_db.execute("PRAGMA quick_check").fetchone()[0]

        source_counts = (
            source_db.execute("SELECT count(*) FROM ZWACHATSESSION").fetchone()[0],
            source_db.execute("SELECT count(*) FROM ZWAMESSAGE").fetchone()[0],
            source_db.execute("SELECT count(*) FROM ZWAMESSAGE WHERE ZMEDIAITEM IS NOT NULL").fetchone()[0],
        )
        archive_counts = (
            archive_db.execute("SELECT count(*) FROM chats").fetchone()[0],
            archive_db.execute("SELECT count(*) FROM messages").fetchone()[0],
            archive_db.execute("SELECT count(*) FROM media_references").fetchone()[0],
        )

        archive_cursor = archive_db.execute(
            "SELECT source_row_id, id, content_hash FROM messages ORDER BY source_row_id"
        )
        duplicate_stanzas = {
            (int(chat_row_id), stanza_id.decode("utf-8", "replace") if isinstance(stanza_id, bytes) else stanza_id)
            for chat_row_id, stanza_id in source_db.execute(
                "SELECT ZCHATSESSION,ZSTANZAID FROM ZWAMESSAGE "
                "WHERE ZSTANZAID IS NOT NULL GROUP BY ZCHATSESSION,ZSTANZAID HAVING count(*) > 1"
            )
        }
        source_cursor = source_db.execute(
            "SELECT m.Z_PK,m.ZSTANZAID,m.ZCHATSESSION,m.ZFROMJID,m.ZMESSAGEDATE,m.ZMESSAGETYPE,"
            "m.ZISFROMME,m.ZTEXT,m.ZMEDIAITEM,c.ZCONTACTJID "
            "FROM ZWAMESSAGE AS m JOIN ZWACHATSESSION AS c ON c.Z_PK=m.ZCHATSESSION "
            "ORDER BY m.Z_PK"
        )
        compared = mismatches = 0
        archived = next(archive_cursor, None)
        for row in source_cursor:
            row_id, stanza_value, source_chat_id, sender_value, date_value, kind, from_me, body, media, jid_value = row
            stanza = stanza_value.decode("utf-8", "replace") if isinstance(stanza_value, bytes) else stanza_value
            sender = sender_value.decode("utf-8", "replace") if isinstance(sender_value, bytes) else sender_value
            body = body.decode("utf-8", "replace") if isinstance(body, bytes) else body
            jid = jid_value.decode("utf-8", "replace") if isinstance(jid_value, bytes) else jid_value
            source_date = float(date_value) if date_value is not None else None
            expected_id = message_id(
                str(jid), stanza, int(row_id),
                duplicate_stanza=stanza is not None and (int(source_chat_id), stanza) in duplicate_stanzas,
            )
            expected_hash = source_hash(chat_id(str(jid)), stanza, sender, source_date, kind, from_me, body, media)
            while archived is not None and archived[0] < row_id:
                mismatches += 1
                archived = next(archive_cursor, None)
            if archived is None or archived[0] > row_id:
                mismatches += 1
            elif archived[1] != expected_id or archived[2] != expected_hash:
                mismatches += 1
                archived = next(archive_cursor, None)
            else:
                archived = next(archive_cursor, None)
            compared += 1
        if archived is not None:
            mismatches += 1

        print(f"Quelldatenbank: {source_integrity}; Archiv: {archive_integrity}")
        print(f"Zeilen Quelle/Archiv (Chats, Nachrichten, Medienverweise): {source_counts} / {archive_counts}")
        print(f"Nachrichteninhalte per Hash verglichen: {compared:,}; Abweichungen: {mismatches}")

        password = password_from_dialog()
        backup_reader = EncryptedBackup(backup_directory=str(backup_path), passphrase=password)
        backup_reader._decrypt_manifest_db_file()
        password = ""
        with backup_reader.manifest_db_cursor() as cursor:
            cursor.execute(
                "SELECT relativePath, file FROM Files WHERE domain=? "
                "AND relativePath LIKE ? AND flags=1 ORDER BY relativePath",
                (WHATSAPP_DOMAIN, "ChatStorage.sqlite%"),
            )
            rows = cursor.fetchall()
        manifest_entries = []
        for relative_path, file_blob in rows:
            basename = relative_path.rsplit("/", 1)[-1]
            manifest_entries.append((basename, FilePlist(file_blob).filesize))
        print(f"Backup-Manifest: {manifest_entries or 'keine passenden Einträge'}")
        actual_size = source_path.stat().st_size
        print(f"Extrahierte Datenbank: {actual_size:,} Bytes")
        if len(manifest_entries) == 1 and manifest_entries[0][1] != actual_size:
            print("Größenabweichung: ja; daher ist die Byte-Vollständigkeit nicht bestätigt.")
        elif len(manifest_entries) == 1:
            print("Größenabweichung: nein.")

        same_counts = source_counts == archive_counts
        if mismatches == 0 and same_counts and source_integrity == "ok" and archive_integrity == "ok":
            print("Ergebnis: alle Nachrichtenzeilen und gespeicherten Felder stimmen mit dem Quellexport überein.")
            return 0
        print("Ergebnis: Quelle und Archiv weichen voneinander ab; Details stehen in den Zähler-/Hashangaben.")
        return 1
    except Exception as error:
        print(f"Prüfung fehlgeschlagen: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        password = ""
        source_db.close()
        archive_db.close()
        if backup_reader is not None:
            backup_reader._cleanup()
            backup_reader._temporary_folder = None


if __name__ == "__main__":
    raise SystemExit(main())
