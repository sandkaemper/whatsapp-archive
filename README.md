# WhatsAppArchive – Backup-Scanner-Prototyp

## macOS-App starten

Die erste SwiftUI-Leseoberfläche ist ein lokales, schreibgeschütztes Archivfenster mit Chatliste, Verlauf und Nachrichtensuche. Sie erwartet das Archiv unter `~/Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite`.

```sh
./scripts/build_app.sh
open .build/WhatsAppArchive.app
```

Die App benötigt macOS 14 oder neuer. Verfügbare Anhänge werden beim Einlesen eines Backups ebenfalls entschlüsselt und lokal gespeichert. In einer Nachricht lassen sie sich per Klick in der macOS-Vorschau öffnen.

Chats lassen sich über das Aktionsmenü im geöffneten Chat zusammenführen. Wähle einen weiteren Chat und einen gemeinsamen Anzeigenamen. Die Zuordnung wird unter `~/Documents/WhatsAppArchive/Archive/chat-merges.json` gespeichert, bleibt bei weiteren Backup-Importen erhalten und kann über dasselbe Aktionsmenü wieder aufgehoben werden. Die Nachrichten bleiben ihren ursprünglichen Chats zugeordnet und werden in der gemeinsamen Ansicht chronologisch sortiert.

Über **Backup einlesen** unter dem Suchfeld in der linken Seitenleiste kann ein neues Finder-Backup ausgewählt werden. Die App entschlüsselt daraus die WhatsApp-Chatdatenbank und Kontakte, importiert sie inkrementell ins lokale Archiv und aktualisiert danach die Chatliste. Beim ersten Lauf wird das Backup-Passwort verdeckt abgefragt und im macOS-Schlüsselbund gespeichert. Dafür müssen die Projektdateien einschließlich `.venv` auf dem Mac vorhanden sein; ein verschlüsseltes Backup wird benötigt.

### Version beim Push erhöhen

Für einen Push mit automatischer Patch-Versionserhöhung den Wrapper verwenden:

```sh
./scripts/push.sh
```

Das Skript erhöht die letzte Versionsstelle, baut die App, erstellt einen Versions-Commit und pusht den Branch. Bei einem fehlgeschlagenen Push kann es denselben Versions-Commit erneut übertragen, ohne die Version nochmals zu erhöhen.

Ein kleiner, nur lesender Swift-Prototyp zur ersten Bestandsaufnahme eines lokalen iOS-Backups. Er liest Dateimetadaten (Pfade und Größen), öffnet keine Nachrichteninhalte und schreibt nichts in das Backup.

## Ausführen

```sh
cd WhatsAppArchive
swift run wa-backup-scan "/Pfad/zum/iOS-Backup"
```

Ein Finder-Backup liegt üblicherweise in `~/Library/Application Support/MobileSync/Backup/`. Bei einem Sandbox-App-Projekt sollte später ein vom Nutzer ausgewählter Backup-Ordner über `NSOpenPanel` geöffnet und der Zugriff mit Security-Scoped Bookmarks fortgesetzt werden.

### Verschlüsseltes Manifest prüfen

Für den Manifest-Check ist eine lokale Python-Umgebung mit einer festgelegten, gepatchten Version der Backup-Bibliothek eingerichtet. Das Passwort wird in einem nativen macOS-Dialog verdeckt eingegeben; der Check gibt WhatsApp-Domains und Dateipfade aus, aber extrahiert keine Nachrichten oder Medien.

```sh
cd WhatsAppArchive
.venv/bin/python scan_encrypted_manifest.py "/Pfad/zum/iOS-Backup"
```

Die Version `iphone-backup-decrypt==0.11.2` ist festgesetzt. Versionen unter 0.10.0 haben eine veröffentlichte Sicherheitslücke bei der Verarbeitung speziell präparierter Backups; nutze für fremde oder nicht vertrauenswürdige Backups keine ältere Version.

Das Backup-Passwort wird bei der ersten Verwendung verdeckt abgefragt und im macOS-Anmeldeschlüsselbund gespeichert. Die Skripte lesen es für spätere Läufe von dort. Der Schlüsselbund kann bei Bedarf eine macOS-Bestätigung anzeigen. Das Passwort wird nicht in Projektdateien oder Kommandozeilenargumente geschrieben.

### Nur die Chatdatenbank extrahieren

```sh
.venv/bin/python extract_chat_database.py "/Pfad/zum/iOS-Backup"
```

Das Skript verlangt genau einen `ChatStorage.sqlite`-Eintrag in der WhatsApp-Shared-Domain und schreibt die Datenbank nach `~/Documents/WhatsAppArchive/Imports/`. Zusätzlich extrahiert es `ContactsV2.sqlite`, damit Gruppenmitglieder, soweit sie im Backup zuordenbar sind, mit lesbaren Namen angezeigt werden. Die in Nachrichten referenzierten Medien werden nach `~/Documents/WhatsAppArchive/Media/` kopiert. Bereits vorhandene Dateien werden anhand des Backup-Änderungsdatums übersprungen. Datenbank und Medienordner bleiben lokal und erhalten restriktive Dateirechte. Eine SQLite-Integritätsprüfung gibt nur Status und Tabellenanzahl aus, keine Nachrichtentexte.

### Chatdaten lokal in ein Archiv importieren

```sh
.venv/bin/python import_chat_archive.py
```

Der Import speichert Chats, Nachrichten und Medienverweise in `~/Documents/WhatsAppArchive/Archive/whatsapp-archive.sqlite`. Er verwendet Nachrichten-Stanza-IDs als stabile Schlüssel, aktualisiert geänderte Nachrichten und ignoriert eine bereits importierte identische Quelldatenbank. Die Quelldatenbank wird unverändert und schreibgeschützt gelesen. Der Archivordner ist lokal; die SQLite-Datei wird mit Dateirechten `0600` angelegt.

### Import mit der Quelldatenbank vergleichen

```sh
.venv/bin/python verify_chat_archive.py
```

Der Check vergleicht Zeilenzahlen und Hashwerte der importierten Nachrichtenfelder und liest den Dateigrößen-Eintrag aus dem verschlüsselten Backup-Manifest. Er gibt keine Nachrichteninhalte aus.

## Was der Scan aussagt

Der Report zählt Dateien und meldet offensichtliche Kandidaten anhand von Namen und Pfaden. iOS-Backups können Nutzdateien unter Hash-Namen speichern; „keine WhatsApp-Kandidaten“ bedeutet daher nicht, dass kein WhatsApp-Inhalt enthalten ist. Für die nächste Machbarkeitsstufe müssen `Manifest.db` beziehungsweise `Manifest.plist` und Backup-Metadaten ausgewertet und die App-Domain von WhatsApp identifiziert werden. Nachrichten werden erst in einem separaten, expliziten Import-Schritt gelesen.

## Nächste technische Schritte

1. Auf einem eigenen Testgerät ein lokales Finder-Backup erstellen und festhalten, ob es verschlüsselt ist.
2. Manifeststruktur und App-Domain bestimmen; dieser Check entschlüsselt nur das Manifest temporär und übernimmt keine Daten in ein Archiv.
3. Einen Manifest-Reader ergänzen, der WhatsApp-Dateieinträge mit Backup-Dateien verknüpft.
4. Erst nach verifizierter Struktur einen Parser und einen separaten, transaktionalen Import in ein lokales Archiv implementieren.

Der Prototyp unterstützt noch keine Entschlüsselung, Nachrichtenextraktion, Medienwiederherstellung oder inkrementelle Archivierung.
