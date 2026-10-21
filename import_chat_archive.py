#!/usr/bin/env python3
"""Import WhatsApp chats from ChatStorage.sqlite into a local SQLite archive."""

from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path


DEFAULT_IMPORTS = Path.home() / "Documents/WhatsAppArchive/Imports"
DEFAULT_ARCHIVE = Path.home() / "Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite"
DEFAULT_CONTACTS = DEFAULT_IMPORTS
APPLE_EPOCH_OFFSET = 978_307_200
BATCH_SIZE = 2_000


SCHEMA = """
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS chats (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    jid TEXT NOT NULL,
    account_id TEXT NOT NULL DEFAULT 'primary',
    account_name TEXT NOT NULL DEFAULT 'Hauptkonto',
    session_type INTEGER,
    first_imported_at TEXT NOT NULL,
    last_imported_at TEXT NOT NULL,
    UNIQUE(account_id, jid)
);
CREATE TABLE IF NOT EXISTS messages (
    id TEXT PRIMARY KEY,
    chat_id TEXT NOT NULL REFERENCES chats(id),
    source_stanza_id TEXT,
    source_row_id INTEGER,
    sender_jid TEXT,
    sender_name TEXT,
    sent_at REAL,
    source_date REAL,
    message_type INTEGER,
    is_from_me INTEGER,
    text TEXT,
    poll_data TEXT,
    content_hash TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_chat_date ON messages(chat_id, sent_at, id);
CREATE INDEX IF NOT EXISTS messages_sender ON messages(sender_jid);
CREATE INDEX IF NOT EXISTS messages_source_row ON messages(source_row_id);
CREATE INDEX IF NOT EXISTS messages_source_stanza_id ON messages(source_stanza_id);
CREATE TABLE IF NOT EXISTS media_references (
    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    source_media_row_id INTEGER NOT NULL,
    local_path TEXT,
    file_size INTEGER,
    title TEXT,
    PRIMARY KEY (message_id, source_media_row_id)
);
CREATE TABLE IF NOT EXISTS import_runs (
    id INTEGER PRIMARY KEY,
    source_fingerprint TEXT NOT NULL UNIQUE,
    source_name TEXT NOT NULL,
    imported_at TEXT NOT NULL,
    chat_count INTEGER NOT NULL,
    message_count INTEGER NOT NULL,
    media_reference_count INTEGER NOT NULL
);
PRAGMA user_version = 1;
"""


def text_or_none(value: object) -> str | None:
    if value is None:
        return None
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return str(value)


def report_progress(percent: float, message: str) -> None:
    bounded = min(max(percent, 0), 100)
    print(f"PROGRESS:{bounded:.1f}:{message}", flush=True)


def digest_source(path: Path) -> str:
    digest = hashlib.sha256()
    total_size = max(path.stat().st_size, 1)
    last_percent = -1
    bytes_read = 0
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
            bytes_read += len(chunk)
            percent = min(int(bytes_read * 5 / total_size), 5)
            if percent != last_percent:
                report_progress(percent, "Quelldatenbank wird geprüft …")
                last_percent = percent
    return digest.hexdigest()


def message_key(chat_id: str, stanza_id: str | None, row_id: int, *, duplicate_stanza: bool = False) -> str:
    # Stanza IDs are unique in this backup and remain stable across backups.
    # Eight source rows lack one, so their persistent Core Data row ID is used.
    stable_part = f"stanza:{stanza_id}" if stanza_id else f"row:{row_id}"
    if stanza_id and duplicate_stanza:
        stable_part += f":row:{row_id}"
    return hashlib.sha256(f"{chat_id}\0{stable_part}".encode("utf-8")).hexdigest()


def content_fingerprint(values: tuple[object, ...]) -> str:
    normalized = "\x1f".join("" if value is None else str(value) for value in values)
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()


def parse_poll_metadata(value: object) -> str | None:
    """Extract only a poll question and its option labels from WhatsApp protobuf."""
    if not isinstance(value, bytes) or not value:
        return None

    def varint(data: bytes, offset: int) -> tuple[int, int]:
        result = shift = 0
        while offset < len(data) and shift < 70:
            byte = data[offset]
            offset += 1
            result |= (byte & 0x7F) << shift
            if byte < 0x80:
                return result, offset
            shift += 7
        raise ValueError("invalid protobuf varint")

    def fields(data: bytes) -> list[tuple[int, int, object]]:
        result = []
        offset = 0
        while offset < len(data):
            tag, offset = varint(data, offset)
            number, wire = tag >> 3, tag & 7
            if number == 0:
                raise ValueError("invalid protobuf field")
            if wire == 0:
                item, offset = varint(data, offset)
            elif wire == 1:
                item, offset = data[offset:offset + 8], offset + 8
            elif wire == 2:
                length, offset = varint(data, offset)
                item, offset = data[offset:offset + length], offset + length
            elif wire == 5:
                item, offset = data[offset:offset + 4], offset + 4
            else:
                raise ValueError("unsupported protobuf wire type")
            if offset > len(data):
                raise ValueError("truncated protobuf field")
            result.append((number, wire, item))
        return result

    def decoded_text(data: bytes) -> str | None:
        try:
            text = data.decode("utf-8").strip()
        except UnicodeDecodeError:
            return None
        return text if text and all(character.isprintable() for character in text) else None

    try:
        outer = fields(value)
        payload = next(item for number, wire, item in outer if number == 8 and wire == 2)
        poll_fields = fields(payload)
        question = next(
            decoded_text(item) for number, wire, item in poll_fields
            if number == 2 and wire == 2 and decoded_text(item)
        )
        options = []
        for number, wire, item in poll_fields:
            if number != 3 or wire != 2:
                continue
            option_fields = fields(item)
            label = next(
                decoded_text(option_item) for option_number, option_wire, option_item in option_fields
                if option_number == 1 and option_wire == 2 and decoded_text(option_item)
            )
            if label:
                options.append(label)
    except (StopIteration, ValueError, IndexError):
        return None
    if not question or len(options) < 2:
        return None
    return json.dumps({"question": question, "options": options}, ensure_ascii=False, separators=(",", ":"))


def contact_key(value: object) -> str | None:
    value = text_or_none(value)
    if not value:
        return None
    return value.strip().lower().split("@", 1)[0].split(":", 1)[0] or None


def load_contact_names(database: sqlite3.Connection | None) -> dict[str, str]:
    if database is None:
        return {}
    try:
        rows = database.execute(
            "SELECT ZWHATSAPPID,ZLID,ZUSERNAME,ZINTEROPJID,ZPHONENUMBER,"
            "ZFULLNAME,ZGIVENNAME,ZBUSINESSNAME FROM ZWAADDRESSBOOKCONTACT"
        )
    except sqlite3.Error:
        return {}
    names_by_key: dict[str, set[str]] = {}
    for row in rows:
        name = next((clean_sender_label(value) for value in row[5:] if clean_sender_label(value)), None)
        phone = phone_from_jid(row[4])
        label = name or phone
        if not label:
            continue
        for identifier in row[:5]:
            key = contact_key(identifier)
            if key:
                names_by_key.setdefault(key, set()).add(label)
    return {key: next(iter(names)) for key, names in names_by_key.items() if len(names) == 1}


def clean_sender_label(value: object) -> str | None:
    candidate = text_or_none(value)
    if not candidate:
        return None
    candidate = candidate.strip()
    lowered = candidate.lower()
    if "@lid" in lowered or "@s.whatsapp.net" in lowered or lowered.startswith("+cg"):
        return None
    if len(candidate) > 40 and not any(character.isspace() for character in candidate):
        return None
    return candidate or None


def phone_from_jid(value: object) -> str | None:
    candidate = text_or_none(value)
    if not candidate:
        return None
    candidate = candidate.strip().split("@", 1)[0].split(":", 1)[0]
    if not re.fullmatch(r"\+?[0-9][0-9 ()-]{5,20}", candidate):
        return None
    digits = "".join(character for character in candidate if character.isdigit())
    if not 7 <= len(digits) <= 15:
        return None
    return ("+" if candidate.startswith("+") else "") + digits


def resolved_sender_name(
    member_jid: object,
    member_first_name: object,
    member_name: object,
    contact_names: dict[str, str],
    sender_jid: object = None,
) -> str | None:
    name = contact_names.get(contact_key(member_jid) or "")
    if name:
        return name
    for value in (member_first_name, member_name):
        candidate = clean_sender_label(value)
        if candidate:
            return candidate
    return phone_from_jid(member_jid) or phone_from_jid(sender_jid)


def main() -> int:
    if len(sys.argv) > 1:
        source = Path(sys.argv[1]).expanduser()
    else:
        candidates = sorted(DEFAULT_IMPORTS.glob("ChatStorage-*.sqlite"), key=lambda path: path.stat().st_mtime)
        if not candidates:
            print(f"Keine ChatStorage-*.sqlite unter {DEFAULT_IMPORTS} gefunden; Quelldatei als Argument angeben.", file=sys.stderr)
            return 2
        source = candidates[-1]
    archive_path = Path(sys.argv[2]).expanduser() if len(sys.argv) > 2 else DEFAULT_ARCHIVE
    if len(sys.argv) > 3:
        contacts_path = Path(sys.argv[3]).expanduser() if sys.argv[3] not in ("", "-") else None
    else:
        contacts_candidates = sorted(DEFAULT_CONTACTS.glob("ContactsV2-*.sqlite"), key=lambda path: path.stat().st_mtime)
        contacts_path = contacts_candidates[-1] if contacts_candidates else None
    account_id = sys.argv[4] if len(sys.argv) > 4 else "primary"
    account_name = sys.argv[5] if len(sys.argv) > 5 else ("Hauptkonto" if account_id == "primary" else "Zusatzkonto")
    source, archive_path = source.resolve(), archive_path.resolve()
    if not source.is_file():
        print(f"Quelldatenbank nicht gefunden: {source}", file=sys.stderr)
        return 2

    report_progress(0, "Quelldatenbank wird geprüft …")
    fingerprint = digest_source(source)
    report_progress(5, "Datenbank und Kontakte werden geöffnet …")
    imported_at = datetime.now(timezone.utc).isoformat(timespec="seconds")
    source_db = sqlite3.connect(source.as_uri() + "?mode=ro&immutable=1", uri=True)
    contacts_db = (
        sqlite3.connect(contacts_path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
        if contacts_path is not None and contacts_path.is_file() else None
    )
    contact_names = load_contact_names(contacts_db)
    archive_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.umask(0o077)
    archive_db = sqlite3.connect(archive_path)
    os.chmod(archive_path, 0o600)
    chats_done = messages_done = media_done = 0

    try:
        source_db.execute("PRAGMA query_only = ON")
        if source_db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
            raise RuntimeError("Die Quelldatenbank besteht die SQLite-Integritätsprüfung nicht.")

        archive_db.executescript(SCHEMA)
        chat_columns = {row[1] for row in archive_db.execute("PRAGMA table_info(chats)")}
        if "account_id" not in chat_columns:
            archive_db.execute("PRAGMA foreign_keys = OFF")
            archive_db.execute("BEGIN IMMEDIATE")
            archive_db.execute(
                "CREATE TABLE chats_new (id TEXT PRIMARY KEY,title TEXT NOT NULL,jid TEXT NOT NULL,"
                "account_id TEXT NOT NULL DEFAULT 'primary',account_name TEXT NOT NULL DEFAULT 'Hauptkonto',"
                "session_type INTEGER,first_imported_at TEXT NOT NULL,last_imported_at TEXT NOT NULL,UNIQUE(account_id,jid))"
            )
            archive_db.execute(
                "INSERT INTO chats_new(id,title,jid,session_type,first_imported_at,last_imported_at) "
                "SELECT id,title,jid,session_type,first_imported_at,last_imported_at FROM chats"
            )
            archive_db.execute("DROP TABLE chats")
            archive_db.execute("ALTER TABLE chats_new RENAME TO chats")
            archive_db.commit()
            archive_db.execute("PRAGMA foreign_keys = ON")
        elif "account_name" not in chat_columns:
            archive_db.execute("ALTER TABLE chats ADD COLUMN account_name TEXT NOT NULL DEFAULT 'Hauptkonto'")
        message_columns = {row[1] for row in archive_db.execute("PRAGMA table_info(messages)")}
        if "sender_name" not in message_columns:
            archive_db.execute("ALTER TABLE messages ADD COLUMN sender_name TEXT")
        if "poll_data" not in message_columns:
            archive_db.execute("ALTER TABLE messages ADD COLUMN poll_data TEXT")
        archive_db.execute("PRAGMA journal_mode = WAL")
        archive_db.execute("PRAGMA synchronous = FULL")
        expected_chats = source_db.execute("SELECT count(*) FROM ZWACHATSESSION").fetchone()[0]
        expected_messages = source_db.execute("SELECT count(*) FROM ZWAMESSAGE").fetchone()[0]
        report_progress(10, "Chats werden zugeordnet …")
        chat_rows = source_db.execute(
            "SELECT Z_PK, ZCONTACTJID, ZPARTNERNAME, ZSESSIONTYPE, ZGROUPINFO "
            "FROM ZWACHATSESSION ORDER BY Z_PK"
        ).fetchall()
        chat_ids: dict[int, tuple[str, str, str, int | None]] = {}
        seen_jids: set[str] = set()
        for row_id, jid_value, title_value, session_type, _group_info_id in chat_rows:
            jid = text_or_none(jid_value) or f"unknown-chat-{row_id}"
            if jid in seen_jids:
                raise RuntimeError("Doppelte Chat-Kennung im Quellexport; Import sicherheitshalber abgebrochen.")
            seen_jids.add(jid)
            chat_key = jid if account_id == "primary" else f"{account_id}\0{jid}"
            chat_id = hashlib.sha256(chat_key.encode("utf-8")).hexdigest()
            title = text_or_none(title_value) or jid
            chat_ids[int(row_id)] = (chat_id, jid, title, session_type)
        report_progress(15, f"{len(chat_ids):,} Chats vorbereitet; Nachrichten werden übernommen …")

        fingerprint = hashlib.sha256(f"{account_id}\0{fingerprint}".encode("utf-8")).hexdigest()
        prior_run = archive_db.execute(
            "SELECT 1 FROM import_runs WHERE source_fingerprint = ?", (fingerprint,)
        ).fetchone()
        current_counts = (
            archive_db.execute("SELECT count(*) FROM chats WHERE account_id=?", (account_id,)).fetchone()[0],
            archive_db.execute("SELECT count(*) FROM messages m JOIN chats c ON c.id=m.chat_id WHERE c.account_id=?", (account_id,)).fetchone()[0],
        )
        if prior_run and current_counts == (expected_chats, expected_messages):
            archive_db.execute("BEGIN IMMEDIATE")
            archive_db.execute(
                "DELETE FROM media_references WHERE local_path IS NULL OR trim(local_path) = ''"
            )
            archive_db.executemany(
                "UPDATE chats SET title = ?, account_name=?, session_type = ?, last_imported_at = ? WHERE id = ?",
                [(title, account_name, session_type, datetime.now(timezone.utc).isoformat(timespec="seconds"), chat_id)
                 for chat_id, _jid, title, session_type in chat_ids.values()],
            )
            sender_rows = source_db.execute(
                "SELECT m.Z_PK,g.ZMEMBERJID,g.ZFIRSTNAME,g.ZCONTACTNAME,m.ZMESSAGETYPE,i.ZRECEIPTINFO,m.ZFROMJID "
                "FROM ZWAMESSAGE AS m LEFT JOIN ZWAGROUPMEMBER AS g ON g.Z_PK=m.ZGROUPMEMBER"
                " LEFT JOIN ZWAMESSAGEINFO AS i ON i.Z_PK=m.ZMESSAGEINFO"
            )
            for sender_index, (row_id, jid, first_name, member_name, message_type, receipt_info, sender_jid) in enumerate(sender_rows, start=1):
                name = resolved_sender_name(jid, first_name, member_name, contact_names, sender_jid)
                poll_data = parse_poll_metadata(receipt_info) if message_type == 46 else None
                archive_db.execute(
                    "UPDATE messages SET sender_name=?,poll_data=? WHERE source_row_id=? "
                    "AND chat_id IN (SELECT id FROM chats WHERE account_id=?) "
                    "AND (COALESCE(sender_name,'') != COALESCE(?,'') OR COALESCE(poll_data,'') != COALESCE(?,'') )",
                    (name, poll_data, row_id, account_id, name, poll_data),
                )
                if sender_index % BATCH_SIZE == 0 or sender_index == expected_messages:
                    report_progress(15 + 80 * sender_index / max(expected_messages, 1), "Absendernamen werden abgeglichen …")
            archive_db.commit()
            archive_db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            archive_db.execute("PRAGMA journal_mode = DELETE")
            report_progress(100, "Import abgeschlossen.")
            print("Nachrichten waren bereits importiert; Chat-Titel und Absendernamen wurden abgeglichen.")
            return 0

        media_by_id = {
            int(row_id): (text_or_none(path), size, text_or_none(title))
            for row_id, path, size, title in source_db.execute(
                "SELECT Z_PK, ZMEDIALOCALPATH, ZFILESIZE, ZTITLE FROM ZWAMEDIAITEM"
            )
        }

        duplicate_stanzas = {
            (int(chat_row_id), text_or_none(stanza_id))
            for chat_row_id, stanza_id in source_db.execute(
                "SELECT ZCHATSESSION,ZSTANZAID FROM ZWAMESSAGE "
                "WHERE ZSTANZAID IS NOT NULL GROUP BY ZCHATSESSION,ZSTANZAID HAVING count(*) > 1"
            )
        }

        cursor = source_db.execute(
            "SELECT m.Z_PK, m.ZSTANZAID, m.ZCHATSESSION, m.ZFROMJID, "
            "m.ZMESSAGEDATE, m.ZSENTDATE, m.ZMESSAGETYPE, m.ZISFROMME, "
            "m.ZTEXT, m.ZMEDIAITEM, g.ZMEMBERJID, g.ZFIRSTNAME, g.ZCONTACTNAME, i.ZRECEIPTINFO "
            "FROM ZWAMESSAGE AS m LEFT JOIN ZWAGROUPMEMBER AS g ON g.Z_PK=m.ZGROUPMEMBER "
            "LEFT JOIN ZWAMESSAGEINFO AS i ON i.Z_PK=m.ZMESSAGEINFO "
            "ORDER BY m.Z_PK"
        )
        archive_db.execute("BEGIN IMMEDIATE")
        archive_db.execute(
            "DELETE FROM media_references WHERE local_path IS NULL OR trim(local_path) = ''"
        )
        # Include chats with no message rows as well as active conversations.
        for chat_id, jid, title, session_type in chat_ids.values():
            archive_db.execute(
                "INSERT INTO chats(id,title,jid,account_id,account_name,session_type,first_imported_at,last_imported_at) "
                "VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET "
                "title=excluded.title,account_name=excluded.account_name,session_type=excluded.session_type,last_imported_at=excluded.last_imported_at",
                (chat_id, title, jid, account_id, account_name, session_type, imported_at, imported_at),
            )
        chats_done = len(chat_ids)
        for row in cursor:
            (row_id, stanza_value, source_chat_id, sender_value, date_value, sent_value,
             type_value, from_me, body_value, media_id, member_jid, member_first_name, member_name, receipt_info) = row
            chat = chat_ids.get(int(source_chat_id)) if source_chat_id is not None else None
            if chat is None:
                # Do not silently discard a row whose chat relationship is broken.
                raise RuntimeError("Eine Nachricht verweist auf keinen bekannten Chat; Import wurde abgebrochen.")

            chat_id, jid, title, session_type = chat
            stanza_id = text_or_none(stanza_value)
            text_value = text_or_none(body_value)
            source_date = float(date_value) if date_value is not None else None
            sent_at = (source_date + APPLE_EPOCH_OFFSET) if source_date is not None else None
            sent_date = (float(sent_value) + APPLE_EPOCH_OFFSET) if sent_value is not None else None
            is_duplicate_stanza = stanza_id is not None and (int(source_chat_id), stanza_id) in duplicate_stanzas
            msg_id = message_key(chat_id, stanza_id, int(row_id), duplicate_stanza=is_duplicate_stanza)
            sender = text_or_none(sender_value)
            sender_name = resolved_sender_name(member_jid, member_first_name, member_name, contact_names, sender_value)
            poll_data = parse_poll_metadata(receipt_info) if type_value == 46 else None
            content_hash = content_fingerprint(
                (chat_id, stanza_id, sender, source_date, type_value, from_me, text_value, media_id, poll_data)
            )

            if is_duplicate_stanza:
                old_id = message_key(chat_id, stanza_id, int(row_id))
                archive_db.execute("DELETE FROM messages WHERE id = ?", (old_id,))
            archive_db.execute(
                "INSERT INTO messages(id,chat_id,source_stanza_id,source_row_id,sender_jid,sender_name,sent_at,source_date,"
                "message_type,is_from_me,text,poll_data,content_hash,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?) "
                "ON CONFLICT(id) DO UPDATE SET sender_jid=excluded.sender_jid,sender_name=excluded.sender_name,sent_at=excluded.sent_at,"
                "source_date=excluded.source_date,message_type=excluded.message_type,is_from_me=excluded.is_from_me,"
                "text=excluded.text,poll_data=excluded.poll_data,content_hash=excluded.content_hash,updated_at=excluded.updated_at "
                "WHERE messages.content_hash != excluded.content_hash "
                "OR COALESCE(messages.sender_name,'') != COALESCE(excluded.sender_name,'')",
                (msg_id, chat_id, stanza_id, int(row_id), sender, sender_name, sent_at or sent_date, source_date,
                 type_value, from_me, text_value, poll_data, content_hash, imported_at),
            )
            if media_id is not None and int(media_id) in media_by_id:
                media_path, media_size, media_title = media_by_id[int(media_id)]
                if media_path:
                    if account_id != "primary":
                        media_path = f"Media/{account_id}/" + media_path.removeprefix("Media/")
                    archive_db.execute(
                        "INSERT INTO media_references(message_id,source_media_row_id,local_path,file_size,title) "
                        "VALUES(?,?,?,?,?) ON CONFLICT(message_id,source_media_row_id) DO UPDATE SET "
                        "local_path=excluded.local_path,file_size=excluded.file_size,title=excluded.title",
                        (msg_id, int(media_id), media_path, media_size, media_title),
                    )
                    media_done += 1
            messages_done += 1
            if messages_done % BATCH_SIZE == 0 or messages_done == expected_messages:
                report_progress(
                    15 + 80 * messages_done / max(expected_messages, 1),
                    f"Nachrichten {messages_done:,}/{expected_messages:,}",
                )
            if messages_done % BATCH_SIZE == 0:
                archive_db.commit()
                archive_db.execute("BEGIN IMMEDIATE")

        archive_db.execute(
            "INSERT INTO import_runs(source_fingerprint,source_name,imported_at,chat_count,message_count,media_reference_count) "
            "VALUES(?,?,?,?,?,?) ON CONFLICT(source_fingerprint) DO UPDATE SET "
            "source_name=excluded.source_name,imported_at=excluded.imported_at,chat_count=excluded.chat_count,"
            "message_count=excluded.message_count,media_reference_count=excluded.media_reference_count",
            (fingerprint, source.name, imported_at, chats_done, messages_done, media_done),
        )
        archive_db.commit()
        archive_db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        archive_db.execute("PRAGMA journal_mode = DELETE")
        report_progress(100, "Import abgeschlossen.")
        print("Import abgeschlossen.")
        print(f"Chats: {chats_done:,}; Nachrichten verarbeitet: {messages_done:,}; Medienverweise: {media_done:,}")
        print(f"Archiv: {archive_path}")
        print("Nachrichteninhalte wurden nur lokal gespeichert; sie wurden nicht ausgegeben.")
        return 0
    except Exception as error:
        archive_db.rollback()
        try:
            archive_db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            archive_db.execute("PRAGMA journal_mode = DELETE")
        except sqlite3.Error:
            pass
        print(f"Import fehlgeschlagen; laufende Transaktion zurückgerollt: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    finally:
        source_db.close()
        if contacts_db is not None:
            contacts_db.close()
        archive_db.close()


if __name__ == "__main__":
    raise SystemExit(main())
