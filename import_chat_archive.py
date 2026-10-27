#!/usr/bin/env python3
"""Import WhatsApp chats from ChatStorage.sqlite into a local SQLite archive."""

from __future__ import annotations

import hashlib
from contextlib import contextmanager
from dataclasses import dataclass
import os
import re
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

from whatsapp_metadata import parse_poll_metadata, quoted_stanza_id


DEFAULT_IMPORTS = Path.home() / "Documents/WhatsAppArchive/Imports"
DEFAULT_ARCHIVE = Path.home() / "Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite"
DEFAULT_CONTACTS = DEFAULT_IMPORTS
APPLE_EPOCH_OFFSET = 978_307_200
BATCH_SIZE = 2_000
QUOTE_IMPORT_VERSION = "reply-metadata-v1"


@dataclass(frozen=True)
class ImportOptions:
    source: Path
    archive: Path
    contacts: Path | None
    account_id: str
    account_name: str


@dataclass(frozen=True)
class SourceMessageContext:
    media_by_id: dict[int, tuple[str | None, int | None, str | None, bytes | None]]
    quoted_messages: dict[tuple[int, str], tuple[str | None, str | None]]
    duplicate_stanzas: set[tuple[int, str]]
    media_metadata_column: str | None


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
    quoted_text TEXT,
    quoted_sender TEXT,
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


def source_column(database: sqlite3.Connection, table: str, candidates: tuple[str, ...]) -> str | None:
    columns = {row[1].upper(): row[1] for row in database.execute(f"PRAGMA table_info({table})")}
    return next((columns[name] for name in candidates if name in columns), None)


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
    name = contact_names.get(contact_key(sender_jid) or "")
    if name:
        return name
    for value in (member_first_name, member_name):
        candidate = clean_sender_label(value)
        if candidate:
            return candidate
    return phone_from_jid(member_jid) or phone_from_jid(sender_jid)


def build_chat_index(source_db: sqlite3.Connection, account_id: str) -> dict[int, tuple[str, str, str, int | None]]:
    """Map source chat rows to stable archive IDs and normalized titles."""
    chat_ids: dict[int, tuple[str, str, str, int | None]] = {}
    seen_jids: set[str] = set()
    chat_rows = source_db.execute(
        "SELECT Z_PK, ZCONTACTJID, ZPARTNERNAME, ZSESSIONTYPE, ZGROUPINFO "
        "FROM ZWACHATSESSION ORDER BY Z_PK"
    )
    for row_id, jid_value, title_value, session_type, _group_info_id in chat_rows:
        jid = text_or_none(jid_value) or f"unknown-chat-{row_id}"
        if jid in seen_jids:
            raise RuntimeError("Doppelte Chat-Kennung im Quellexport; Import sicherheitshalber abgebrochen.")
        seen_jids.add(jid)
        chat_key = jid if account_id == "primary" else f"{account_id}\0{jid}"
        chat_id = hashlib.sha256(chat_key.encode("utf-8")).hexdigest()
        chat_ids[int(row_id)] = (chat_id, jid, text_or_none(title_value) or jid, session_type)
    return chat_ids


def load_source_message_context(
    source_db: sqlite3.Connection,
    contact_names: dict[str, str],
) -> SourceMessageContext:
    """Load media metadata, quoted message context, duplicate stanzas and schema support."""
    media_metadata_column = source_column(source_db, "ZWAMEDIAITEM", ("ZMETADATA",))
    media_metadata_expr = media_metadata_column or "NULL"
    media_by_id = {
        int(row_id): (text_or_none(path), size, text_or_none(title), metadata)
        for row_id, path, size, title, metadata in source_db.execute(
            f"SELECT Z_PK, ZMEDIALOCALPATH, ZFILESIZE, ZTITLE, {media_metadata_expr} FROM ZWAMEDIAITEM"
        )
    }

    quote_stanzas_by_row = {
        int(row_id): stanza_id
        for row_id, media_id in source_db.execute(
            "SELECT Z_PK,ZMEDIAITEM FROM ZWAMESSAGE WHERE ZMEDIAITEM IS NOT NULL"
        )
        if media_id is not None and int(media_id) in media_by_id
        if (stanza_id := quoted_stanza_id(media_by_id[int(media_id)][3])) is not None
    }
    quoted_messages: dict[tuple[int, str], tuple[str | None, str | None]] = {}
    stanza_list = list(set(quote_stanzas_by_row.values()))
    for start in range(0, len(stanza_list), 500):
        batch = stanza_list[start:start + 500]
        placeholders = ",".join("?" for _ in batch)
        target_rows = source_db.execute(
            "SELECT m.ZCHATSESSION,m.ZSTANZAID,m.ZTEXT,m.ZFROMJID,g.ZMEMBERJID,g.ZFIRSTNAME,g.ZCONTACTNAME "
            "FROM ZWAMESSAGE m LEFT JOIN ZWAGROUPMEMBER g ON g.Z_PK=m.ZGROUPMEMBER "
            f"WHERE m.ZSTANZAID IN ({placeholders}) ORDER BY m.Z_PK", batch
        )
        for chat_row, stanza_value, body, sender_jid, member_jid, first_name, member_name in target_rows:
            stanza = text_or_none(stanza_value)
            if stanza is None:
                continue
            quoted_messages.setdefault(
                (int(chat_row), stanza),
                (text_or_none(body), resolved_sender_name(
                    member_jid, first_name, member_name, contact_names, sender_jid
                )),
            )

    duplicate_stanzas = {
        (int(chat_row_id), text_or_none(stanza_id))
        for chat_row_id, stanza_id in source_db.execute(
            "SELECT ZCHATSESSION,ZSTANZAID FROM ZWAMESSAGE "
            "WHERE ZSTANZAID IS NOT NULL GROUP BY ZCHATSESSION,ZSTANZAID HAVING count(*) > 1"
        )
    }
    return SourceMessageContext(media_by_id, quoted_messages, duplicate_stanzas, media_metadata_column)


def ensure_archive_schema(archive_db: sqlite3.Connection) -> bool:
    """Create or migrate archive tables; return whether quote columns were added."""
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
    quote_columns_added = "quoted_text" not in message_columns or "quoted_sender" not in message_columns
    if "sender_name" not in message_columns:
        archive_db.execute("ALTER TABLE messages ADD COLUMN sender_name TEXT")
    if "poll_data" not in message_columns:
        archive_db.execute("ALTER TABLE messages ADD COLUMN poll_data TEXT")
    if "quoted_text" not in message_columns:
        archive_db.execute("ALTER TABLE messages ADD COLUMN quoted_text TEXT")
    if "quoted_sender" not in message_columns:
        archive_db.execute("ALTER TABLE messages ADD COLUMN quoted_sender TEXT")
    archive_db.execute("PRAGMA journal_mode = WAL")
    archive_db.execute("PRAGMA synchronous = FULL")
    return quote_columns_added


def refresh_existing_import(
    source_db: sqlite3.Connection,
    archive_db: sqlite3.Connection,
    chat_ids: dict[int, tuple[str, str, str, int | None]],
    account_id: str,
    account_name: str,
    contact_names: dict[str, str],
    expected_messages: int,
) -> None:
    """Refresh names and poll labels when the source archive was already imported."""
    archive_db.execute("BEGIN IMMEDIATE")
    archive_db.execute("DELETE FROM media_references WHERE local_path IS NULL OR trim(local_path) = ''")
    refreshed_at = datetime.now(timezone.utc).isoformat(timespec="seconds")
    archive_db.executemany(
        "UPDATE chats SET title = ?, account_name=?, session_type = ?, last_imported_at = ? WHERE id = ?",
        [(title, account_name, session_type, refreshed_at, chat_id)
         for chat_id, _jid, title, session_type in chat_ids.values()],
    )
    sender_rows = source_db.execute(
        "SELECT m.Z_PK,g.ZMEMBERJID,g.ZFIRSTNAME,g.ZCONTACTNAME,m.ZMESSAGETYPE,i.ZRECEIPTINFO,m.ZFROMJID "
        "FROM ZWAMESSAGE AS m LEFT JOIN ZWAGROUPMEMBER AS g ON g.Z_PK=m.ZGROUPMEMBER "
        "LEFT JOIN ZWAMESSAGEINFO AS i ON i.Z_PK=m.ZMESSAGEINFO"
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


def import_source_messages(
    source_db: sqlite3.Connection,
    archive_db: sqlite3.Connection,
    chat_ids: dict[int, tuple[str, str, str, int | None]],
    source_context: SourceMessageContext,
    account_id: str,
    account_name: str,
    contact_names: dict[str, str],
    imported_at: str,
    expected_messages: int,
) -> tuple[int, int, int]:
    """Insert or update the source's chats, messages, quotes and media references."""
    media_by_id = source_context.media_by_id
    quoted_messages = source_context.quoted_messages
    duplicate_stanzas = source_context.duplicate_stanzas
    media_metadata_column = source_context.media_metadata_column
    media_metadata_select = f"mi.{media_metadata_column}" if media_metadata_column else "NULL"
    cursor = source_db.execute(
        "SELECT m.Z_PK, m.ZSTANZAID, m.ZCHATSESSION, m.ZFROMJID, "
        "m.ZMESSAGEDATE, m.ZSENTDATE, m.ZMESSAGETYPE, m.ZISFROMME, "
        "m.ZTEXT, m.ZMEDIAITEM, g.ZMEMBERJID, g.ZFIRSTNAME, g.ZCONTACTNAME, i.ZRECEIPTINFO, "
        f"{media_metadata_select} "
        "FROM ZWAMESSAGE AS m LEFT JOIN ZWAGROUPMEMBER AS g ON g.Z_PK=m.ZGROUPMEMBER "
        "LEFT JOIN ZWAMESSAGEINFO AS i ON i.Z_PK=m.ZMESSAGEINFO "
        "LEFT JOIN ZWAMEDIAITEM AS mi ON mi.Z_PK=m.ZMEDIAITEM "
        "ORDER BY m.Z_PK"
    )
    archive_db.execute("BEGIN IMMEDIATE")
    archive_db.execute("DELETE FROM media_references WHERE local_path IS NULL OR trim(local_path) = ''")

    # Include chats with no message rows as well as active conversations.
    for chat_id, jid, title, session_type in chat_ids.values():
        archive_db.execute(
            "INSERT INTO chats(id,title,jid,account_id,account_name,session_type,first_imported_at,last_imported_at) "
            "VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET "
            "title=excluded.title,account_name=excluded.account_name,session_type=excluded.session_type,last_imported_at=excluded.last_imported_at",
            (chat_id, title, jid, account_id, account_name, session_type, imported_at, imported_at),
        )

    messages_done = media_done = 0
    for row in cursor:
        (row_id, stanza_value, source_chat_id, sender_value, date_value, sent_value,
         type_value, from_me, body_value, media_id, member_jid, member_first_name, member_name,
         receipt_info, metadata) = row
        chat = chat_ids.get(int(source_chat_id)) if source_chat_id is not None else None
        if chat is None:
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
        quote_stanza = quoted_stanza_id(metadata)
        quoted_text, quoted_sender = quoted_messages.get((int(source_chat_id), quote_stanza), (None, None)) if quote_stanza else (None, None)
        content_hash = content_fingerprint(
            (chat_id, stanza_id, sender, source_date, type_value, from_me, text_value, media_id, poll_data)
        )

        if is_duplicate_stanza:
            old_id = message_key(chat_id, stanza_id, int(row_id))
            archive_db.execute("DELETE FROM messages WHERE id = ?", (old_id,))
        archive_db.execute(
            "INSERT INTO messages(id,chat_id,source_stanza_id,source_row_id,sender_jid,sender_name,sent_at,source_date,"
            "message_type,is_from_me,text,poll_data,quoted_text,quoted_sender,content_hash,updated_at) "
            "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) "
            "ON CONFLICT(id) DO UPDATE SET sender_jid=excluded.sender_jid,sender_name=excluded.sender_name,sent_at=excluded.sent_at,"
            "source_date=excluded.source_date,message_type=excluded.message_type,is_from_me=excluded.is_from_me,"
            "text=excluded.text,poll_data=excluded.poll_data,quoted_text=excluded.quoted_text,"
            "quoted_sender=excluded.quoted_sender,content_hash=excluded.content_hash,updated_at=excluded.updated_at "
            "WHERE messages.content_hash != excluded.content_hash "
            "OR COALESCE(messages.sender_name,'') != COALESCE(excluded.sender_name,'') "
            "OR COALESCE(messages.quoted_text,'') != COALESCE(excluded.quoted_text,'') "
            "OR COALESCE(messages.quoted_sender,'') != COALESCE(excluded.quoted_sender,'')",
            (msg_id, chat_id, stanza_id, int(row_id), sender, sender_name, sent_at or sent_date, source_date,
             type_value, from_me, text_value, poll_data, quoted_text, quoted_sender, content_hash, imported_at),
        )
        if media_id is not None and int(media_id) in media_by_id:
            media_path, media_size, media_title, _metadata = media_by_id[int(media_id)]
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
    return len(chat_ids), messages_done, media_done


def resolve_import_options(arguments: list[str]) -> ImportOptions:
    """Resolve command-line arguments and the default import paths."""
    if arguments:
        source = Path(arguments[0]).expanduser()
    else:
        candidates = sorted(DEFAULT_IMPORTS.glob("ChatStorage-*.sqlite"), key=lambda path: path.stat().st_mtime)
        if not candidates:
            raise FileNotFoundError(
                f"Keine ChatStorage-*.sqlite unter {DEFAULT_IMPORTS} gefunden; Quelldatei als Argument angeben."
            )
        source = candidates[-1]

    archive = Path(arguments[1]).expanduser() if len(arguments) > 1 else DEFAULT_ARCHIVE
    if len(arguments) > 2:
        contacts = Path(arguments[2]).expanduser() if arguments[2] not in ("", "-") else None
    else:
        candidates = sorted(DEFAULT_CONTACTS.glob("ContactsV2-*.sqlite"), key=lambda path: path.stat().st_mtime)
        contacts = candidates[-1] if candidates else None
    account_id = arguments[3] if len(arguments) > 3 else "primary"
    account_name = arguments[4] if len(arguments) > 4 else ("Hauptkonto" if account_id == "primary" else "Zusatzkonto")
    source, archive = source.resolve(), archive.resolve()
    if not source.is_file():
        raise FileNotFoundError(f"Quelldatenbank nicht gefunden: {source}")
    return ImportOptions(source, archive, contacts, account_id, account_name)


@contextmanager
def open_import_databases(
    options: ImportOptions,
) -> Iterator[tuple[sqlite3.Connection, sqlite3.Connection | None, sqlite3.Connection]]:
    """Open the source, optional contacts and archive databases, and always close them."""
    source_db = sqlite3.connect(options.source.as_uri() + "?mode=ro&immutable=1", uri=True)
    contacts_db = None
    archive_db = None
    try:
        if options.contacts is not None and options.contacts.is_file():
            contacts_path = options.contacts.resolve()
            contacts_db = sqlite3.connect(contacts_path.as_uri() + "?mode=ro&immutable=1", uri=True)
        options.archive.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.umask(0o077)
        archive_db = sqlite3.connect(options.archive)
        os.chmod(options.archive, 0o600)
        yield source_db, contacts_db, archive_db
    except Exception:
        if archive_db is not None:
            rollback_archive(archive_db)
        raise
    finally:
        source_db.close()
        if contacts_db is not None:
            contacts_db.close()
        if archive_db is not None:
            archive_db.close()


def rollback_archive(archive_db: sqlite3.Connection) -> None:
    """Roll back pending writes and restore the archive's journal mode."""
    try:
        archive_db.rollback()
        archive_db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        archive_db.execute("PRAGMA journal_mode = DELETE")
    except sqlite3.Error:
        pass


def record_completed_import(
    archive_db: sqlite3.Connection,
    fingerprint: str,
    source_name: str,
    imported_at: str,
    chat_count: int,
    message_count: int,
    media_reference_count: int,
) -> None:
    """Persist the import run and commit all remaining batched writes."""
    archive_db.execute(
        "INSERT INTO import_runs(source_fingerprint,source_name,imported_at,chat_count,message_count,media_reference_count) "
        "VALUES(?,?,?,?,?,?) ON CONFLICT(source_fingerprint) DO UPDATE SET "
        "source_name=excluded.source_name,imported_at=excluded.imported_at,chat_count=excluded.chat_count,"
        "message_count=excluded.message_count,media_reference_count=excluded.media_reference_count",
        (fingerprint, source_name, imported_at, chat_count, message_count, media_reference_count),
    )
    archive_db.commit()
    archive_db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    archive_db.execute("PRAGMA journal_mode = DELETE")


def report_import_success(
    archive_path: Path,
    chat_count: int,
    message_count: int,
    media_reference_count: int,
) -> None:
    report_progress(100, "Import abgeschlossen.")
    print("Import abgeschlossen.")
    print(f"Chats: {chat_count:,}; Nachrichten verarbeitet: {message_count:,}; Medienverweise: {media_reference_count:,}")
    print(f"Archiv: {archive_path}")
    print("Nachrichteninhalte wurden nur lokal gespeichert; sie wurden nicht ausgegeben.")


def report_import_failure(error: Exception) -> int:
    print(
        f"Import fehlgeschlagen; laufende Transaktion zurückgerollt: {type(error).__name__}: {error}",
        file=sys.stderr,
    )
    return 1


def main() -> int:
    try:
        options = resolve_import_options(sys.argv[1:])
    except FileNotFoundError as error:
        print(str(error), file=sys.stderr)
        return 2
    return run_import(options)


def run_import(options: ImportOptions) -> int:
    source = options.source
    archive_path = options.archive
    account_id = options.account_id
    account_name = options.account_name
    report_progress(0, "Quelldatenbank wird geprüft …")
    fingerprint = hashlib.sha256(
        f"{digest_source(source)}\0{QUOTE_IMPORT_VERSION}".encode("utf-8")
    ).hexdigest()
    report_progress(5, "Datenbank und Kontakte werden geöffnet …")
    imported_at = datetime.now(timezone.utc).isoformat(timespec="seconds")
    chats_done = messages_done = media_done = 0

    try:
        with open_import_databases(options) as (source_db, contacts_db, archive_db):
            contact_names = load_contact_names(contacts_db)
            source_db.execute("PRAGMA query_only = ON")
            if source_db.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise RuntimeError("Die Quelldatenbank besteht die SQLite-Integritätsprüfung nicht.")

            quote_columns_added = ensure_archive_schema(archive_db)
            expected_chats = source_db.execute("SELECT count(*) FROM ZWACHATSESSION").fetchone()[0]
            expected_messages = source_db.execute("SELECT count(*) FROM ZWAMESSAGE").fetchone()[0]
            report_progress(10, "Chats werden zugeordnet …")
            chat_ids = build_chat_index(source_db, account_id)
            report_progress(15, f"{len(chat_ids):,} Chats vorbereitet; Nachrichten werden übernommen …")

            fingerprint = hashlib.sha256(f"{account_id}\0{fingerprint}".encode("utf-8")).hexdigest()
            prior_run = archive_db.execute(
                "SELECT 1 FROM import_runs WHERE source_fingerprint = ?", (fingerprint,)
            ).fetchone()
            current_counts = (
                archive_db.execute("SELECT count(*) FROM chats WHERE account_id=?", (account_id,)).fetchone()[0],
                archive_db.execute("SELECT count(*) FROM messages m JOIN chats c ON c.id=m.chat_id WHERE c.account_id=?", (account_id,)).fetchone()[0],
            )
            if prior_run and current_counts == (expected_chats, expected_messages) and not quote_columns_added:
                refresh_existing_import(
                    source_db, archive_db, chat_ids, account_id, account_name, contact_names, expected_messages
                )
                return 0

            source_context = load_source_message_context(source_db, contact_names)
            chats_done, messages_done, media_done = import_source_messages(
                source_db, archive_db, chat_ids, source_context, account_id, account_name,
                contact_names, imported_at, expected_messages,
            )

            record_completed_import(
                archive_db, fingerprint, source.name, imported_at, chats_done, messages_done, media_done
            )
            report_import_success(archive_path, chats_done, messages_done, media_done)
            return 0
    except Exception as error:
        return report_import_failure(error)


if __name__ == "__main__":
    raise SystemExit(main())
