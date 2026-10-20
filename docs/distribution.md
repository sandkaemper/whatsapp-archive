# macOS-Download veröffentlichen

WhatsApp-Archiv kann außerhalb des Mac App Store als signiertes und von Apple notarisiertes Disk-Image (`.dmg`) verteilt werden. Das Image enthält die App, die Python-Hilfsskripte, einen Installationsstarter und das Benutzerhandbuch. Bei der Installation lädt `pip` die festgelegten Python-Abhängigkeiten; deshalb wird eine Internetverbindung benötigt.

## Einmalige Einrichtung

1. Dem [Apple Developer Program](https://developer.apple.com/programs/) beitreten.
2. In Xcode oder im Apple Developer Account ein **Developer ID Application**-Zertifikat erstellen und im Schlüsselbund dieses Macs installieren.
3. Den Zertifikatsnamen oder SHA-1-Fingerabdruck ermitteln:

   ```sh
   security find-identity -v -p codesigning
   ```

4. Anmeldedaten für Apples Notarisierungsdienst als Schlüsselbundprofil hinterlegen. Für den Apple-ID-Weg benötigt man Apple-ID, Team-ID und ein app-spezifisches Passwort:

   ```sh
   xcrun notarytool store-credentials WhatsAppArchive \
     --apple-id "APPLE-ID" \
     --team-id "TEAM-ID"
   ```

   `notarytool` fragt anschließend das app-spezifische Passwort ab und speichert es im Schlüsselbund. Das Passwort nicht in Dateien oder im Repository ablegen. Alternativ können App Store Connect API-Schlüssel für das Profil verwendet werden.

## Release erzeugen

Im Projektordner mit Xcode und den Python-Entwicklungswerkzeugen:

```sh
DEVELOPER_ID_APPLICATION="Developer ID Application: Name (TEAMID)" \
NOTARY_PROFILE="WhatsAppArchive" \
./scripts/package_dmg.sh
```

Das Skript baut die App, signiert sie mit Hardened Runtime, prüft die Signatur und Gatekeeper-Bewertung, erstellt das DMG, sendet es zur Notarisierung, heftet das Notarisierungsticket an und erzeugt eine SHA-256-Datei. Ergebnisdateien:

- `.build/WhatsApp-Archiv-<Version>.dmg`
- `.build/WhatsApp-Archiv-<Version>.dmg.sha256`

Vor Veröffentlichung das DMG auf einem zweiten Mac beziehungsweise in einem frischen macOS-Benutzerkonto herunterladen, öffnen, `Installieren.command` starten und Import, Backup und Wiederherstellung durchspielen. Die Installation legt die App in `~/Applications` ab und die Hilfsskripte samt virtueller Python-Umgebung in `~/Library/Application Support/WhatsAppArchive`.

## Webseite oder GitHub Release

Die `.dmg`-Datei und ihre `.sha256`-Datei können auf der eigenen Downloadseite oder als Assets eines GitHub Releases bereitgestellt werden. Auf der Downloadseite sollten die unterstützte macOS-Version (macOS 14+), benötigte Internetverbindung beim ersten Installieren, Installationsschritte, Versionshinweise und SHA-256-Prüfsumme stehen. Der Download enthält Software für lokale Verarbeitung persönlicher Nachrichten; darauf sollte die Seite klar hinweisen.

Notarisierung macht die App für Gatekeeper überprüfbar. Sie ersetzt weder Funktionstests auf frischen Systemen noch eine eigene Datenschutz- und Lizenzprüfung vor öffentlicher Verteilung.
