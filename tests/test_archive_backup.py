from __future__ import annotations

import contextlib
import io
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import backup_archive
import restore_archive


class ArchiveBackupTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = Path(self.temp_dir.name)

    def tearDown(self) -> None:
        self.temp_dir.cleanup()

    def create_archive(self, root: Path) -> None:
        archive_dir = root / "Archive"
        archive_dir.mkdir(parents=True)
        with sqlite3.connect(archive_dir / "whatsapp-archive.sqlite") as database:
            database.executescript(
                """
                CREATE TABLE chats(id TEXT PRIMARY KEY, title TEXT, jid TEXT);
                CREATE TABLE messages(id TEXT PRIMARY KEY, chat_id TEXT, text TEXT);
                CREATE TABLE media_references(message_id TEXT, local_path TEXT);
                INSERT INTO chats VALUES('chat-1', 'Fixture chat', 'fixture@lid');
                INSERT INTO messages VALUES('message-1', 'chat-1', 'fixture text');
                INSERT INTO media_references VALUES('message-1', 'Media/photo.jpg');
                """
            )
        (archive_dir / "chat-merges.json").write_text(
            json.dumps({"merges": [{"id": "merge-1", "title": "Familie", "sourceChatIDs": ["a", "b"]}]}),
            encoding="utf-8",
        )
        (archive_dir / "chat-names.json").write_text(
            json.dumps({"names": {"chat-1": "Meine Freundin"}}), encoding="utf-8"
        )
        media_dir = root / "Media"
        media_dir.mkdir()
        (media_dir / "photo.jpg").write_bytes(b"test image bytes")

    @staticmethod
    def password_input(value: str) -> io.TextIOWrapper:
        return io.TextIOWrapper(io.BytesIO((value + "\n").encode("utf-8")), encoding="utf-8")

    def run_backup(self, source_root: Path, target: Path, password: str = "test-password") -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(backup_archive, "ROOT", source_root))
            stack.enter_context(mock.patch.object(backup_archive, "DB", source_root / "Archive/whatsapp-archive.sqlite"))
            stack.enter_context(mock.patch.object(backup_archive, "MERGES", source_root / "Archive/chat-merges.json"))
            stack.enter_context(mock.patch.object(backup_archive, "CHAT_NAMES", source_root / "Archive/chat-names.json"))
            stack.enter_context(mock.patch.object(sys, "argv", ["backup_archive.py", str(target)]))
            stack.enter_context(mock.patch.object(sys, "stdin", self.password_input(password)))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            self.assertEqual(backup_archive.main(), 0)

    def run_restore(self, source: Path, target_root: Path, password: str = "test-password") -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(restore_archive, "ROOT", target_root))
            stack.enter_context(mock.patch.object(sys, "argv", ["restore_archive.py", str(source)]))
            stack.enter_context(mock.patch.object(sys, "stdin", self.password_input(password)))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            self.assertEqual(restore_archive.main(), 0)

    def test_encrypted_backup_restore_preserves_archive_metadata_and_media(self) -> None:
        source_root = self.root / "source"
        restored_root = self.root / "restored"
        self.create_archive(source_root)
        backup_file = self.root / "archive.zip"

        self.run_backup(source_root, backup_file)
        self.run_restore(backup_file, restored_root)

        with sqlite3.connect(restored_root / "Archive/whatsapp-archive.sqlite") as database:
            self.assertEqual(database.execute("PRAGMA quick_check").fetchone()[0], "ok")
            self.assertEqual(database.execute("SELECT text FROM messages").fetchone()[0], "fixture text")
        self.assertEqual(
            json.loads((restored_root / "Archive/chat-merges.json").read_text(encoding="utf-8"))["merges"][0]["title"],
            "Familie",
        )
        self.assertEqual(
            json.loads((restored_root / "Archive/chat-names.json").read_text(encoding="utf-8"))["names"]["chat-1"],
            "Meine Freundin",
        )
        self.assertEqual((restored_root / "Media/photo.jpg").read_bytes(), b"test image bytes")

    def test_wrong_password_does_not_replace_existing_archive(self) -> None:
        source_root = self.root / "source"
        restored_root = self.root / "restored"
        self.create_archive(source_root)
        self.create_archive(restored_root)
        existing_database = restored_root / "Archive/whatsapp-archive.sqlite"
        backup_file = self.root / "archive.zip"
        self.run_backup(source_root, backup_file)

        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(restore_archive, "ROOT", restored_root))
            stack.enter_context(mock.patch.object(sys, "argv", ["restore_archive.py", str(backup_file)]))
            stack.enter_context(mock.patch.object(sys, "stdin", self.password_input("incorrect-password")))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            with self.assertRaises(ValueError):
                restore_archive.main()

        with sqlite3.connect(existing_database) as database:
            self.assertEqual(database.execute("SELECT text FROM messages").fetchone()[0], "fixture text")


if __name__ == "__main__":
    unittest.main()
