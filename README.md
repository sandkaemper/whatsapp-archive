# WhatsAppArchive

**Wichtige Chats und geteilte Medien können über Jahre viel Speicherplatz auf dem iPhone belegen. Wird der Speicher knapp, bedeutet mehr Platz oft ein teureres Gerät. WhatsAppArchive bringt deinen Verlauf auf den Mac: Dort kannst du ihn lokal aufbewahren, durchsuchen und später wieder nachlesen – auch wenn du ältere Chats auf dem iPhone löschst.**

WhatsAppArchive ist eine lokale macOS-App zum Einlesen und Durchsuchen von WhatsApp-Nachrichten aus einem verschlüsselten iOS-Finder-Backup. **Neue Backups erweitern das bestehende Archiv inkrementell, ohne bereits importierte Nachrichten zu duplizieren.** Die App verändert weder das Backup noch WhatsApp auf dem iPhone und löscht dort keine Chats. So entscheidest du selbst, wann du das iPhone entlastest; dein importiertes Archiv bleibt auf dem Mac erhalten.

## Funktionen

- Verschlüsselte lokale iOS-Backups auswählen und mit dem Backup-Passwort entschlüsseln.
- Chats, Nachrichten, Kontakte und verfügbare Medienanhänge inkrementell in ein lokales Archiv übernehmen.
- Mehrere WhatsApp-Konten aus getrennten ChatStorage-Datenbanken im iOS-Backup übernehmen und die Chatliste nach Konto filtern.
- Chats nach Namen durchsuchen und Nachrichten global per Volltextsuche finden.
- Anzeigenamen einzelner Chats per Rechtsklick lokal ändern und bei Bedarf auf den Originalnamen zurücksetzen.
- Einzelne Chats chronologisch lesen; Chats ohne sichtbare Nachrichten sowie Systemereignisse der Typen 6 und 66 werden ausgeblendet. Typ-10-Ereignisse in Einzelchats werden ausgeblendet; in Gruppen als Gruppenereignisse bezeichnet.
- Nachrichten auf einen Datumsbereich begrenzen und Suchtreffer an der passenden Stelle im Verlauf öffnen.
- Bilder im Verlauf als Vorschau anzeigen; Anhänge per Klick mit der zugeordneten macOS-App öffnen.
- Sprachnachrichten im Opus-Format als eigene Sprachkarten mit Wellenformdarstellung anzeigen.
- Technische WhatsApp-LIDs in Gruppennachrichten nicht als Namen anzeigen; wenn verfügbar, stattdessen die Telefonnummer verwenden.
- Technische `.protobuf`-Verlaufspakete in der Chatansicht ausblenden und im Archiv erhalten.
- Mehrere Chats zu einer gemeinsamen Ansicht zusammenführen, den sichtbaren Namen auswählen und die Zusammenführung später aufheben. Nachrichten behalten ihre ursprüngliche Chat-Zuordnung.
- Backup-Passwort im macOS-Schlüsselbund speichern.
- Archivspeicherort ändern; neue Installationen verwenden standardmäßig einen lokalen Ordner außerhalb von „Dokumente“ und iCloud Drive.
- Vollständige Archiv-Sicherungen als ZIP erstellen und validierte Sicherungen wiederherstellen.
- Beim Start nach einer neuen Version suchen und sie nach Zustimmung installieren.

## Build und Start

Das deutschsprachige [Benutzerhandbuch](docs/Benutzerhandbuch.pdf) beschreibt Finder-Backups, Import, Archiv-Sicherung und Wiederherstellung. Die Bilder darin erzeugt `docs/screenshots/capture.sh` auf einem Mac mit erfundenen Chats; der Workflow „Screenshots“ übernimmt das auf GitHub. Der Text steht in `docs/handbuch/quelle.html`; nach Änderungen erzeugt `node docs/handbuch/build_pdf.js` das PDF neu.

Voraussetzungen: macOS 14 oder neuer und Xcode Command Line Tools. Für den Backup-Import wird zusätzlich Python 3 mit `iphone-backup-decrypt==0.11.2` benötigt.

```sh
./scripts/build_app.sh
open .build/WhatsAppArchive.app
```

Für die Installation in `~/Applications` inklusive eigener Python-Umgebung und benötigter Importscripte:

```sh
./scripts/install_app.sh
```

Der Prozess für signierte und notarisierte DMG-Downloads ist in [docs/distribution.md](docs/distribution.md) beschrieben.

Das Swift-Paket kann außerdem mit Swift Package Manager gebaut werden:

```sh
swift build -c release
```

## Datenfluss beim Backup-Import

1. In der Seitenleiste **Backup einlesen** wählen und den Finder-Backup-Ordner angeben.
2. `extract_chat_database.py` liest das Manifest des Backups und entschlüsselt die Hauptdatenbank sowie zusätzliche `data/<UUID>/ChatStorage.sqlite`-Datenbanken für weitere WhatsApp-Konten. Zugehörige Kontakte und Medien werden je Konto extrahiert.
3. `import_chat_archive.py` übernimmt Konten, Chats und Nachrichten in die lokale Archivdatenbank. Konten bleiben getrennt auswählbar; bereits bekannte Nachrichten werden anhand ihrer stabilen IDs aktualisiert oder übersprungen.
4. Die App lädt die Chatliste erneut und zeigt den aktualisierten Archivstand.

Für verschlüsselte Backups fragt `macos_keychain.py` das Passwort verdeckt ab und speichert es im macOS-Anmeldeschlüsselbund. Bei späteren Importen wird es von dort gelesen; macOS kann dafür eine Schlüsselbundbestätigung anzeigen.

Der Import verarbeitet Nachrichten in wiederholbaren Transaktionen. Schlägt ein späterer Abschnitt fehl, bleiben bereits bestätigte Abschnitte erhalten; ein erneuter Import gleicht Nachrichten anhand stabiler IDs ab und erzeugt keine Duplikate. Die Ergebnisanzeige enthält Importzahlen, Medienstatus und den Fehlertext. Nicht verfügbare Medien werden ausgewiesen und verhindern den Nachrichtenimport nicht.

Bei der installierten App liegen die Python-Umgebung und Hilfsskripte unter `~/Library/Application Support/WhatsAppArchive/`; bei Entwicklungsstarts nutzt die App die Umgebung im Projektordner. Das Backup muss ein lokales Finder-Backup mit `Manifest.db` und `Manifest.plist` sein. Unverschlüsselte Backups werden von der derzeitigen Importstrecke nicht unterstützt.

## Lokale Dateien

| Inhalt | Speicherort |
| --- | --- |
| Archivdatenbank | `<Archivordner>/Archive/whatsapp-archive.sqlite` |
| Zusammenführungen | `<Archivordner>/Archive/chat-merges.json` |
| Eigene Chat-Anzeigenamen | `<Archivordner>/Archive/chat-names.json` |
| Temporär extrahierte Chat- und Kontaktdatenbanken | `<Archivordner>/Imports/` |
| Medienanhänge | `<Archivordner>/Media/` |
| Backup-Passwort | macOS-Anmeldeschlüsselbund |

Der Standardordner neuer Installationen ist `~/Library/Application Support/WhatsAppArchive/ArchiveData/`. Bei bestehenden Installationen mit einem Archiv in `~/Documents/WhatsAppArchive/` bleibt dieser Pfad zunächst aktiv, damit vorhandene Daten erhalten bleiben. Unter **Einstellungen → Archivordner ändern …** kann ein anderer Speicherort gewählt werden; vorhandene Archivdaten werden dabei verschoben. Datenbank, Medien und Importe folgen gemeinsam diesem Ordner. Die ZIP-Sicherung wird unabhängig davon beim Sichern manuell an einem gewählten Ort abgelegt.

Eine ZIP-Sicherung enthält einen konsistenten SQLite-Snapshot, Medien, Chat-Zusammenführungen und eigene Chat-Anzeigenamen. Beim Erstellen wird zweimal ein mindestens acht Zeichen langes Passwort abgefragt; beim Wiederherstellen muss dasselbe Passwort eingegeben werden. Die ZIP-Einträge werden mit WinZip AES-256 verschlüsselt. Das Passwort wird nicht gespeichert oder in die Kommandozeile geschrieben. Ein zufälliger Salt und PBKDF2-HMAC-SHA-256 mit 600.000 Runden leiten den Verschlüsselungsschlüssel ab. Während Sicherung und Wiederherstellung zeigt die App Prozentfortschritt und den aktuellen Arbeitsschritt an. Ein Manifest mit SHA-256-Prüfsummen schützt vor beschädigten oder unvollständigen Sicherungen. Die Wiederherstellung validiert Datenbankstruktur und Prüfsummen vor dem Austausch; bei einem Fehler beim Austausch wird der vorherige Archivstand zurückgesetzt. Wiederherstellen ersetzt die aktuelle Archivdatenbank, Medien, Zusammenführungen und eigene Chat-Anzeigenamen.

Zusammenführungen und eigene Chat-Anzeigenamen liegen getrennt von den importierten Quelldaten und bleiben dadurch bei weiteren Importen erhalten. Eine ZIP-Sicherung enthält auch diese Einstellungen. Das Archiv enthält private Nachrichten und Medien; die Dateien werden lokal mit restriktiven Zugriffsrechten angelegt. Es gibt keine Synchronisierung oder Übertragung von Archivdaten durch die App. Für die Updateprüfung fragt sie beim Start die neueste Version bei GitHub ab; das lässt sich in den Einstellungen abschalten.

## Updates

Beim Start vergleicht die installierte App ihre Version mit dem neuesten GitHub-Release. Gibt es eine neuere, kann der Nutzer sie installieren, auf später verschieben oder überspringen. Über **WhatsApp-Archiv → Nach Updates suchen …** oder die Einstellungen lässt sich jederzeit manuell suchen. Entwicklungsstarts aus `.build` prüfen nicht automatisch.

Vor der Installation prüft die App SHA-256-Prüfsumme, Bundle-ID, Version und Signatur-Integrität des Pakets. Danach beendet sie sich, `apply_update.sh` tauscht App und Hilfsskripte aus und startet die neue Version. Schlägt der Austausch fehl, wird die vorherige Version wiederhergestellt; das Protokoll liegt in `~/Library/Application Support/WhatsAppArchive/update.log`. Das Archiv wird nicht verändert.

Neue Releases erzeugt `.github/workflows/release.yml`, sobald auf `main` eine `VERSION` ohne zugehöriges Release liegt. Das Repository muss öffentlich sein, damit die App Releases ohne Anmeldung abrufen kann.

## Technische Komponenten

- `Sources/ArchiveViewer/`: SwiftUI-App, Ansichtsmodell und lesender SQLite-Zugriff (`CSQLite`). Nachrichten werden aus dem Archiv geladen; Chat-Zusammenführungen und eigene Anzeigenamen werden separat als JSON gespeichert.
- `Sources/BackupScanner/`: Kommandozeilen-Scanner für grundlegende Backup-Metadaten.
- `extract_chat_database.py`: Entschlüsselung und Extraktion der WhatsApp-Kontodatenbanken, Kontaktdatenbanken und referenzierten Medien aus dem Backup-Manifest.
- `import_chat_archive.py`: transaktionaler, inkrementeller Import von Konten, Nachrichten und Chat-Metadaten in SQLite.
- `verify_chat_archive.py`: Vergleich der importierten Datenbank mit der extrahierten Quelldatenbank.
- `backup_archive.py` und `restore_archive.py`: Erstellung und geprüfte Wiederherstellung einer ZIP-Archiv-Sicherung.
- `macos_keychain.py`: sichere Passwortabfrage und Speicherung im macOS-Schlüsselbund.
- `scripts/build_app.sh`: Erstellung des macOS-App-Bundles unter `.build/WhatsAppArchive.app`.
- `scripts/push.sh`: Erhöhung der Patch-Version, Produktionsbuild, Release-Commit und Push des aktuellen Branches.

Die Swift-App setzt macOS 14 voraus und verwendet SwiftUI, AppKit sowie SQLite. Die Python-Skripte benötigen die in `requirements.txt` festgelegten Abhängigkeiten.

## Automatisierte Prüfungen

Die automatisierten Tests verwenden künstliche SQLite-Datenbanken und keine persönlichen Chatdaten. Sie prüfen den inkrementellen Zweitimport, Idempotenz, Kontentrennung, Erkennung gespiegelter Nachrichten sowie eine passwortgeschützte Sicherung und Wiederherstellung einschließlich Medien, Zusammenführungen und eigenen Chatnamen. Ein falsches Passwort darf das vorhandene Archiv nicht ersetzen.

```sh
python3 -m pip install -r requirements.txt
python3 -m unittest discover -s tests -v
swift build -c release --product whatsapp-archive
```

`scripts/push.sh` führt beide Befehle vor dem Versionsschritt und Push aus. GitHub Actions führt sie bei Pushes und Pull Requests gegen `main` ebenfalls aus.

### Manuelle Abnahme vor Version 1.0

- Auf einem frischen Finder-Backup importieren und die angezeigte Zusammenfassung prüfen.
- Ein neueres Backup importieren; neue Nachrichten müssen hinzukommen, vorhandene dürfen nicht doppelt erscheinen.
- Bei mehreren Konten prüfen, dass Konten getrennt bleiben und gespiegelte Nachrichten nur einmal sichtbar sind.
- Suche, Datumsfilter, Gruppen-Absender, Medienvorschau sowie einen großen Chat prüfen.
- Chats zusammenführen und umbenennen, ZIP sichern, das Archiv zurücksetzen und wiederherstellen; danach müssen Zusammenführung, Anzeigename und Medien vorhanden sein.
- Die installierte App aus `~/Applications` starten, ohne Entwicklungsumgebung oder Projektordner.

## Importumgebung einrichten

`scripts/install_app.sh` baut und installiert die App unter `~/Applications/WhatsApp-Archiv.app` und legt die Python-Umgebung sowie benötigte Skripte unter `~/Library/Application Support/WhatsAppArchive/` ab. Beende die App vor einem Update. Für Entwicklung ohne Installation wird die virtuelle Umgebung im Projektordner verwendet. Für eine erstmalige Entwicklungseinrichtung:

```sh
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
```
