from __future__ import annotations

import contextlib
import io
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import import_chat_archive


class ArchiveImportTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = Path(self.temp_dir.name)
        self.archive = self.root / "archive.sqlite"

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def create_source(
        self, name: str, jid: str, messages: list[tuple], *, session_type: int = 0
    ) -> Path:
        path = self.root / name
        database = sqlite3.connect(path)
        database.executescript(
            """
            CREATE TABLE ZWACHATSESSION (
                Z_PK INTEGER PRIMARY KEY, ZCONTACTJID TEXT, ZPARTNERNAME TEXT,
                ZSESSIONTYPE INTEGER, ZGROUPINFO INTEGER
            );
            CREATE TABLE ZWAMESSAGE (
                Z_PK INTEGER PRIMARY KEY, ZSTANZAID TEXT, ZCHATSESSION INTEGER,
                ZFROMJID TEXT, ZMESSAGEDATE REAL, ZSENTDATE REAL,
                ZMESSAGETYPE INTEGER, ZISFROMME INTEGER, ZTEXT TEXT,
                ZMEDIAITEM INTEGER, ZGROUPMEMBER INTEGER, ZMESSAGEINFO INTEGER
            );
            CREATE TABLE ZWAMEDIAITEM (
                Z_PK INTEGER PRIMARY KEY, ZMEDIALOCALPATH TEXT, ZFILESIZE INTEGER, ZTITLE TEXT,
                ZMETADATA BLOB
            );
            CREATE TABLE ZWAGROUPMEMBER (
                Z_PK INTEGER PRIMARY KEY, ZMEMBERJID TEXT, ZFIRSTNAME TEXT, ZCONTACTNAME TEXT
            );
            CREATE TABLE ZWAMESSAGEINFO (Z_PK INTEGER PRIMARY KEY, ZRECEIPTINFO BLOB);
            """
        )
        database.execute(
            "INSERT INTO ZWACHATSESSION VALUES(1, ?, 'Fixture Chat', ?, NULL)",
            (jid, session_type),
        )
        database.executemany(
            "INSERT INTO ZWAMESSAGE VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
            [
                (row_id, stanza, 1, sender, sent_at, None, 0, from_me, body, None, None, None)
                for row_id, stanza, sent_at, from_me, body, sender in messages
            ],
        )
        database.commit()
        database.close()
        return path

    def run_import(self, source: Path, account_id: str, account_name: str) -> None:
        previous_argv = sys.argv
        sys.argv = [
            "import_chat_archive.py", str(source), str(self.archive), "-", account_id, account_name
        ]
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(import_chat_archive.main(), 0)
        finally:
            sys.argv = previous_argv

    def test_import_is_idempotent_and_keeps_accounts_separate(self) -> None:
        primary = self.create_source(
            "primary.sqlite",
            "peer@lid",
            [
                (1, "shared-one", 1_000, 0, "Test", "peer@lid"),
                (2, "shared-two", 1_018, 1, "Test", None),
            ],
        )
        secondary = self.create_source(
            "secondary.sqlite",
            "self@lid",
            [
                (1, "shared-one", 1_000.04, 1, "Test", None),
                (2, "shared-two", 1_018.04, 0, "Test", "self@lid"),
                (3, "secondary-only", 1_030, 1, "Private message", None),
            ],
        )

        self.run_import(primary, "primary", "Privatnummer")
        self.run_import(secondary, "secondary", "Diensthandy")
        self.run_import(primary, "primary", "Privatnummer")

        database = sqlite3.connect(self.archive)
        try:
            self.assertEqual(database.execute("SELECT count(*) FROM chats").fetchone()[0], 2)
            self.assertEqual(database.execute("SELECT count(*) FROM messages").fetchone()[0], 5)
            self.assertEqual(
                database.execute("SELECT count(*) FROM messages WHERE source_stanza_id='shared-one'").fetchone()[0],
                2,
            )

            # This is the same account-priority rule used by the Swift reader:
            # primary keeps the canonical stanza; secondary-only messages remain visible.
            visible = database.execute(
                """
                SELECT c.account_id, m.source_stanza_id
                FROM messages AS m JOIN chats AS c ON c.id=m.chat_id
                WHERE (c.account_id='primary' OR NOT EXISTS (
                    SELECT 1 FROM messages AS mirror
                    JOIN chats AS mirror_chat ON mirror_chat.id=mirror.chat_id
                    WHERE mirror.source_stanza_id=m.source_stanza_id
                      AND mirror.source_stanza_id IS NOT NULL
                      AND mirror_chat.account_id != c.account_id
                      AND (mirror_chat.account_id='primary' OR
                           (c.account_id != 'primary' AND mirror_chat.account_id<c.account_id))
                      AND mirror.sent_at IS NOT NULL AND m.sent_at IS NOT NULL
                      AND abs(mirror.sent_at-m.sent_at)<2
                ))
                ORDER BY c.account_id, m.source_stanza_id
                """
            ).fetchall()
            self.assertEqual(
                visible,
                [
                    ("primary", "shared-one"),
                    ("primary", "shared-two"),
                    ("secondary", "secondary-only"),
                ],
            )
        finally:
            database.close()

    def test_second_backup_adds_only_new_messages(self) -> None:
        first_backup = self.create_source(
            "backup-one.sqlite",
            "friend@lid",
            [
                (1, "stable-one", 1_000, 0, "Hallo", "friend@lid"),
                (2, "stable-two", 1_010, 1, "Antwort", None),
            ],
        )
        second_backup = self.create_source(
            "backup-two.sqlite",
            "friend@lid",
            [
                (1, "stable-one", 1_000, 0, "Hallo", "friend@lid"),
                (2, "stable-two", 1_010, 1, "Antwort", None),
                (3, "new-message", 1_020, 0, "Neu seit dem letzten Backup", "friend@lid"),
            ],
        )

        self.run_import(first_backup, "primary", "Privatnummer")
        self.run_import(second_backup, "primary", "Privatnummer")

        with sqlite3.connect(self.archive) as database:
            self.assertEqual(database.execute("SELECT count(*) FROM chats").fetchone()[0], 1)
            self.assertEqual(database.execute("SELECT count(*) FROM messages").fetchone()[0], 3)
            self.assertEqual(database.execute("SELECT count(*) FROM import_runs").fetchone()[0], 2)
            self.assertEqual(
                database.execute("SELECT text FROM messages WHERE source_stanza_id='new-message'").fetchone()[0],
                "Neu seit dem letzten Backup",
            )

    def test_import_resolves_reply_metadata_from_media_protobuf(self) -> None:
        source = self.create_source(
            "quoted.sqlite", "friend@s.whatsapp.net", [
                (1, "parent-stanza", 1_000, 0, "Original question", "491234567890@s.whatsapp.net"),
                (2, "reply-stanza", 1_001, 1, "My answer", None),
            ]
        )
        with sqlite3.connect(source) as database:
            stanza = b"parent-stanza"
            metadata = bytes([0x2A, len(stanza)]) + stanza
            database.execute("INSERT INTO ZWAMEDIAITEM VALUES(100,NULL,NULL,NULL,NULL)")
            database.execute("INSERT INTO ZWAMEDIAITEM VALUES(101,NULL,NULL,NULL,?)", (metadata,))
            database.execute("UPDATE ZWAMESSAGE SET ZMEDIAITEM=100 WHERE Z_PK=1")
            database.execute("UPDATE ZWAMESSAGE SET ZMEDIAITEM=101 WHERE Z_PK=2")

        self.run_import(source, "primary", "Hauptkonto")
        with sqlite3.connect(self.archive) as database:
            self.assertEqual(
                database.execute("SELECT quoted_text,quoted_sender FROM messages WHERE source_stanza_id='reply-stanza'").fetchone(),
                ("Original question", "491234567890"),
            )


if __name__ == "__main__":
    unittest.main()
