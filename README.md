# WhatsAppArchive

WhatsAppArchive ist eine lokale macOS-App zum Einlesen und Durchsuchen von WhatsApp-Nachrichten aus einem iOS-Finder-Backup. Das Archiv wird auf dem Mac gespeichert; die App verändert weder das Backup noch WhatsApp auf dem iPhone.

## Funktionen

- Verschlüsselte lokale iOS-Backups auswählen und mit dem Backup-Passwort entschlüsseln.
- Chats, Nachrichten, Kontakte und verfügbare Medienanhänge inkrementell in ein lokales Archiv übernehmen.
- Chats nach Namen durchsuchen und Nachrichten global per Volltextsuche finden.
- Einzelne Chats chronologisch lesen; Systemereignisse vom Typ 6 werden ausgeblendet. Gruppenereignisse vom Typ 10 werden verständlich bezeichnet.
- Nachrichten auf einen Datumsbereich begrenzen und Suchtreffer an der passenden Stelle im Verlauf öffnen.
- Bilder im Verlauf als Vorschau anzeigen; Anhänge per Klick mit der zugeordneten macOS-App öffnen.
- Mehrere Chats zu einer gemeinsamen Ansicht zusammenführen, den sichtbaren Namen auswählen und die Zusammenführung später aufheben. Nachrichten behalten ihre ursprüngliche Chat-Zuordnung.
- Backup-Passwort im macOS-Schlüsselbund speichern.
- Vollständige Archiv-Sicherungen als ZIP erstellen und validierte Sicherungen wiederherstellen.

## Build und Start

Voraussetzungen: macOS 14 oder neuer und Xcode Command Line Tools. Für den Backup-Import wird zusätzlich Python 3 mit `iphone-backup-decrypt==0.11.2` benötigt.

```sh
./scripts/build_app.sh
open .build/WhatsAppArchive.app
```

Das Swift-Paket kann außerdem mit Swift Package Manager gebaut werden:

```sh
swift build -c release
```

## Datenfluss beim Backup-Import

1. In der Seitenleiste **Backup einlesen** wählen und den Finder-Backup-Ordner angeben.
2. `extract_chat_database.py` liest das Manifest des Backups, entschlüsselt `ChatStorage.sqlite` und – falls vorhanden – `ContactsV2.sqlite` aus der WhatsApp-Shared-Domain und extrahiert referenzierte Medien.
3. `import_chat_archive.py` übernimmt Chats und Nachrichten in die lokale Archivdatenbank. Bereits bekannte Nachrichten werden anhand ihrer stabilen IDs aktualisiert oder übersprungen.
4. Die App lädt die Chatliste erneut und zeigt den aktualisierten Archivstand.

Für verschlüsselte Backups fragt `macos_keychain.py` das Passwort verdeckt ab und speichert es im macOS-Anmeldeschlüsselbund. Bei späteren Importen wird es von dort gelesen; macOS kann dafür eine Schlüsselbundbestätigung anzeigen.

Der Import verarbeitet Nachrichten in wiederholbaren Transaktionen. Schlägt ein späterer Abschnitt fehl, bleiben bereits bestätigte Abschnitte erhalten; ein erneuter Import gleicht Nachrichten anhand stabiler IDs ab und erzeugt keine Duplikate. Die Ergebnisanzeige enthält Importzahlen, Medienstatus und den Fehlertext. Nicht verfügbare Medien werden ausgewiesen und verhindern den Nachrichtenimport nicht.

Der Import benötigt die Python-Umgebung und Skripte im Projektordner, neben der gebauten App. Das Backup muss ein lokales Finder-Backup mit `Manifest.db` und `Manifest.plist` sein. Unverschlüsselte Backups werden von der derzeitigen Importstrecke nicht unterstützt.

## Lokale Dateien

| Inhalt | Speicherort |
| --- | --- |
| Archivdatenbank | `~/Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite` |
| Zusammenführungen | `~/Documents/WhatsAppArchive/Archive/chat-merges.json` |
| Temporär extrahierte Chat- und Kontaktdatenbanken | `~/Documents/WhatsAppArchive/Imports/` |
| Medienanhänge | `~/Documents/WhatsAppArchive/Media/` |
| Backup-Passwort | macOS-Anmeldeschlüsselbund |

Eine ZIP-Sicherung enthält einen konsistenten SQLite-Snapshot, Medien und Chat-Zusammenführungen. Während Sicherung und Wiederherstellung zeigt die App Prozentfortschritt und den aktuellen Arbeitsschritt an. Ein Manifest mit SHA-256-Prüfsummen schützt vor beschädigten oder unvollständigen Sicherungen. Die Wiederherstellung validiert Datenbankstruktur und Prüfsummen vor dem Austausch; bei einem Fehler beim Austausch wird der vorherige Archivstand zurückgesetzt. Wiederherstellen ersetzt die aktuelle Archivdatenbank, Medien und Zusammenführungen.

Zusammenführungen liegen getrennt von den importierten Quelldaten und bleiben dadurch bei weiteren Importen erhalten. Das Archiv enthält private Nachrichten und Medien; die Dateien werden lokal mit restriktiven Zugriffsrechten angelegt. Es gibt keine Synchronisierung oder Übertragung durch die App.

## Technische Komponenten

- `Sources/ArchiveViewer/`: SwiftUI-App, Ansichtsmodell und lesender SQLite-Zugriff (`CSQLite`). Nachrichten werden aus dem Archiv geladen; die Chat-Zusammenführungen werden separat als JSON gespeichert.
- `Sources/BackupScanner/`: Kommandozeilen-Scanner für grundlegende Backup-Metadaten.
- `extract_chat_database.py`: Entschlüsselung und Extraktion von Chatdatenbank, Kontaktdatenbank und referenzierten Medien aus dem Backup-Manifest.
- `import_chat_archive.py`: transaktionaler, inkrementeller Import der Nachrichten und Chat-Metadaten in SQLite.
- `verify_chat_archive.py`: Vergleich der importierten Datenbank mit der extrahierten Quelldatenbank.
- `backup_archive.py` und `restore_archive.py`: Erstellung und geprüfte Wiederherstellung einer ZIP-Archiv-Sicherung.
- `macos_keychain.py`: sichere Passwortabfrage und Speicherung im macOS-Schlüsselbund.
- `scripts/build_app.sh`: Erstellung des macOS-App-Bundles unter `.build/WhatsAppArchive.app`.
- `scripts/push.sh`: Erhöhung der Patch-Version, Produktionsbuild, Release-Commit und Push des aktuellen Branches.

Die Swift-App setzt macOS 14 voraus und verwendet SwiftUI, AppKit sowie SQLite. Der Python-Importer benötigt `iphone-backup-decrypt==0.11.2` und die im Projekt definierte Python-Umgebung.

## Importumgebung einrichten

Die App erwartet die virtuelle Umgebung `.venv` und die Importskripte neben dem App-Bundle im Projektordner. Für eine erstmalige Einrichtung:

```sh
python3 -m venv .venv
.venv/bin/pip install "iphone-backup-decrypt==0.11.2"
```
