#!/usr/bin/env python3
"""Create an archive with invented chats for the manual's screenshots."""

from __future__ import annotations

import json
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import import_chat_archive

ROOT = Path(sys.argv[1])
NOW = "2026-12-20T12:00:00+00:00"


def landscape(path: Path) -> None:
    width, height = 1280, 880
    image = Image.new("RGB", (width, height))
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / height
        draw.line([(0, y), (width, y)], fill=(int(70 + 185 * t), int(120 + 80 * t), int(190 - 50 * t)))
    draw.ellipse((880, 250, 1020, 390), fill=(255, 236, 170))
    draw.polygon([(0, 620), (230, 330), (430, 540), (680, 260), (960, 560), (1130, 420), (1280, 590), (1280, 880), (0, 880)], fill=(72, 92, 128))
    draw.polygon([(620, 327), (680, 260), (744, 329), (700, 315), (672, 340)], fill=(240, 244, 250))
    draw.polygon([(0, 720), (300, 600), (640, 700), (980, 610), (1280, 720), (1280, 880), (0, 880)], fill=(38, 84, 72))
    draw.rectangle((0, 800, width, height), fill=(30, 66, 58))
    image.save(path, quality=92)


def main() -> None:
    (ROOT / "Archive").mkdir(parents=True)
    media = ROOT / "Media"
    media.mkdir()
    landscape(media / "Alpenblick.jpg")
    (media / "Packliste.pdf").write_bytes(b"%PDF-1.4\n%%EOF\n")
    (media / "Sprachnachricht.opus").write_bytes(b"OggS")

    database = sqlite3.connect(ROOT / "Archive" / "whatsapp-archive.sqlite")
    database.executescript(import_chat_archive.SCHEMA)

    def chat(key: str, title: str, session: int, messages: list[tuple], account: tuple[str, str] = ("primary", "Hauptkonto")) -> None:
        jid = f"{key}@{'g.us' if session == 1 else 's.whatsapp.net'}"
        database.execute("INSERT INTO chats VALUES (?,?,?,?,?,?,?,?)", (key, title, jid, *account, session, NOW, NOW))
        for index, (when, sender, text, *rest) in enumerate(messages):
            extra = rest[0] if rest else {}
            identifier = f"{key}-{index:03}"
            stamp = datetime.fromisoformat(when).timestamp()
            database.execute(
                "INSERT INTO messages VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (identifier, key, identifier, index, None, sender, stamp, stamp, extra.get("type", 0), int(sender is None),
                 text, extra.get("poll"), extra.get("quote"), extra.get("quoted"), identifier, NOW),
            )
            if "file" in extra:
                name = extra["file"]
                database.execute(
                    "INSERT INTO media_references VALUES (?,?,?,?,?)",
                    (identifier, 1, f"Media/{name}", (media / name).stat().st_size, name),
                )

    lena = "Lena Hoffmann"
    chat("lena", lena, 0, [
        ("2026-12-12T18:02", lena, "Wir sind gut angekommen! Die Hütte ist noch schöner als auf den Bildern."),
        ("2026-12-12T18:04", None, "Super! Wie ist das Wetter bei euch?"),
        ("2026-12-13T09:15", lena, "Schau selbst 😍", {"file": "Alpenblick.jpg"}),
        ("2026-12-13T09:21", None, "Traumhaft! Da wollen wir nächstes Jahr auch hin."),
        ("2026-12-13T09:24", lena, "Dann reserviere ich gleich mit für euch.", {"quote": "Traumhaft! Da wollen wir nächstes Jahr auch hin.", "quoted": "Du"}),
        ("2026-12-13T09:30", lena, None, {"file": "Sprachnachricht.opus"}),
        ("2026-12-13T09:41", None, "Perfekt, danke dir!"),
    ])
    group = "Skiwochenende 2027"
    chat("ski", group, 1, [
        ("2026-12-10T19:00", "Jonas Weber", "Hallo zusammen, wir sollten langsam das Skiwochenende planen."),
        ("2026-12-10T19:06", "Mira Schulz", "Ich bin dabei! Hat jemand Vorschläge für den Termin?"),
        ("2026-12-10T19:12", "Jonas Weber", None, {"type": 46, "poll": json.dumps({
            "question": "Welches Wochenende passt euch?", "options": ["15.–17. Januar", "22.–24. Januar", "5.–7. Februar"]})}),
        ("2026-12-10T19:20", None, "Bei mir geht das zweite am besten."),
        ("2026-12-11T08:03", "Mira Schulz", "Dann buche ich die Hütte. Hier schon mal die Packliste:", {"file": "Packliste.pdf"}),
        ("2026-12-11T08:15", "Jonas Weber", "Klasse, danke!", {"quote": "Dann buche ich die Hütte. Hier schon mal die Packliste:", "quoted": "Mira Schulz"}),
    ])
    chat("papa", "Papa", 0, [
        ("2026-12-08T17:30", "Papa", "Kommt ihr am Sonntag zum Essen?"),
        ("2026-12-08T17:45", None, "Ja, gerne! Sollen wir etwas mitbringen?"),
        ("2026-12-08T17:52", "Papa", "Nur gute Laune und Hunger."),
    ])
    chat("oldnumber", "+49 30 23125001", 0, [
        ("2024-07-02T10:00", "+49 30 23125001", "Hier ist Lena, das ist meine alte Nummer."),
        ("2024-07-02T10:05", None, "Danke, gespeichert!"),
    ])
    chat("buchclub", "Buchclub", 1, [
        ("2026-11-28T20:10", "Sofia Klein", "Nächstes Treffen am 14. Januar bei mir."),
        ("2026-11-28T20:14", "Emil Braun", "Notiert. Ich bringe Kuchen mit."),
    ])
    chat("werkstatt", "Fahrradwerkstatt", 0, [
        ("2026-11-19T11:00", "Fahrradwerkstatt", "Dein Rad ist fertig und kann abgeholt werden."),
        ("2026-11-19T11:20", None, "Prima, ich komme heute noch vorbei."),
    ])
    chat("kunde", "Büro Nordlicht", 0, [
        ("2026-12-15T09:00", "Büro Nordlicht", "Vielen Dank für das Angebot, wir melden uns morgen."),
    ], ("account-1", "Zusatzkonto 1"))
    database.commit()
    database.close()


main()
