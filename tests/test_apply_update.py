from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "apply_update.sh"


class ApplyUpdateTests(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.support = self.root / "Application Support"
        self.installed = self.root / "Applications" / "WhatsApp-Archiv.app"
        self.new = self.root / "staging" / "WhatsApp-Archiv.app"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.command("open", 'printf "%s\\n" "$@" > "$OPEN_LOG"')
        self.command("ditto", 'cp -R "$1" "$2"')

        self.installed.mkdir(parents=True)
        (self.installed / "version").write_text("old")
        new_support = self.new / "Contents" / "Resources" / "Support"
        new_support.mkdir(parents=True)
        (self.new / "version").write_text("new")
        (new_support / "import_chat_archive.py").write_text("new")
        (new_support / "requirements.txt").write_text("new")
        self.support.mkdir()
        (self.support / "import_chat_archive.py").write_text("old")
        (self.support / "requirements.txt").write_text("old")
        (self.support / "archive.sqlite").write_text("private")

    def command(self, name: str, body: str) -> None:
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)

    def run_script(self, *arguments: str) -> int:
        environment = os.environ | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "OPEN_LOG": str(self.root / "open.log"),
            "UPDATE_WAIT_SECONDS": "1",
        }
        return subprocess.run(["/bin/sh", str(SCRIPT), *arguments], env=environment, capture_output=True).returncode

    def install(self, pid: int) -> int:
        return self.run_script("install", str(self.new), str(self.support), str(self.installed), str(pid))

    @staticmethod
    def finished_pid() -> int:
        process = subprocess.Popen(["true"])
        process.wait()
        return process.pid

    def assert_no_leftovers(self) -> None:
        self.assertEqual([path.name for path in self.installed.parent.iterdir()], [self.installed.name])
        self.assertFalse((self.support / ".update-old").exists())

    def test_replaces_app_and_scripts_and_keeps_archive(self) -> None:
        self.assertEqual(self.install(self.finished_pid()), 0)
        self.assertEqual((self.installed / "version").read_text(), "new")
        self.assertEqual((self.support / "import_chat_archive.py").read_text(), "new")
        self.assertEqual((self.support / "archive.sqlite").read_text(), "private")
        self.assertEqual((self.root / "open.log").read_text().splitlines(), [str(self.installed)])
        self.assert_no_leftovers()

    def test_restores_previous_version_when_swap_fails(self) -> None:
        # Fails only for the final move of the new app into place.
        self.command("mv", 'case "$1" in *update-new.app) exit 1;; esac\nexec /bin/mv "$@"')
        self.assertEqual(self.install(self.finished_pid()), 1)
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertEqual((self.support / "import_chat_archive.py").read_text(), "old")
        self.assertIn("--update-failed", (self.root / "open.log").read_text())
        self.assert_no_leftovers()

    def test_does_not_touch_running_app(self) -> None:
        self.assertEqual(self.install(os.getpid()), 1)
        self.assertEqual((self.installed / "version").read_text(), "old")
        self.assertFalse((self.root / "open.log").exists())

    def test_prepare_installs_only_changed_requirements(self) -> None:
        python = self.support / ".venv" / "bin" / "python"
        python.parent.mkdir(parents=True)
        python.write_text(f'#!/bin/sh\necho "$@" >> "{self.root}/pip.log"\n')
        python.chmod(0o755)
        self.assertEqual(self.run_script("prepare", str(self.new), str(self.support)), 0)
        self.assertIn("-m pip install", (self.root / "pip.log").read_text())
        (self.root / "pip.log").unlink()
        (self.support / "requirements.txt").write_text("new")
        self.assertEqual(self.run_script("prepare", str(self.new), str(self.support)), 0)
        self.assertFalse((self.root / "pip.log").exists())


if __name__ == "__main__":
    unittest.main()
