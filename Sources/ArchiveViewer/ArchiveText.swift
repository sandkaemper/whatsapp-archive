import Foundation

enum ArchiveText {
    private static let languageKey = "preferredLanguage"

    static var language: String {
        get { UserDefaults.standard.string(forKey: languageKey) ?? "automatic" }
        set { UserDefaults.standard.set(newValue, forKey: languageKey) }
    }

    static var bundle: Bundle {
        let selected = resolvedLanguage
        guard let path = Bundle.main.path(forResource: selected, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }

    static var locale: Locale { Locale(identifier: resolvedLanguage) }

    private static var resolvedLanguage: String {
        if language != "automatic" { return language }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("de") == true ? "de" : "en"
    }

    static func localized(_ source: String) -> String {
        NSLocalizedString(source, tableName: "Localizable", bundle: bundle, value: source, comment: "")
    }

    static func format(_ source: String, _ arguments: CVarArg...) -> String {
        String(format: localized(source), locale: Locale.current, arguments: arguments)
    }

    static func accountName(_ name: String) -> String {
        if name == "Hauptkonto" { return localized("Hauptkonto") }
        if name == "Kontenübergreifend" { return localized("Kontenübergreifend") }
        if name.hasPrefix("Zusatzkonto ") {
            return format("Zusatzkonto %@", String(name.dropFirst("Zusatzkonto ".count)))
        }
        return name
    }

    static func progress(_ source: String) -> String {
        let exact: Set<String> = [
            "Quelldatenbank wird geprüft …", "Datenbank und Kontakte werden geöffnet …",
            "Chats werden zugeordnet …", "Absendernamen werden abgeglichen …", "Import abgeschlossen.",
            "Backup wird geprüft und entschlüsselt …", "WhatsApp-Datenbank wird im Backup gesucht …",
            "ChatStorage-Datenbank wird entschlüsselt …", "Medienanhänge werden vorbereitet …",
            "Keine Medienanhänge gefunden.", "Kontaktdatenbank wird geprüft …", "Extraktion wird abgeschlossen …",
            "Backup-Extraktion abgeschlossen.", "Datenbank-Snapshot wird erstellt", "Sicherung abgeschlossen",
            "Archivdateien werden übernommen", "Wiederherstellung abgeschlossen"
        ]
        if exact.contains(source) { return localized(source) }

        if let values = captures(in: source, pattern: #"^Nachrichten ([0-9.,]+)/([0-9.,]+)$"#) {
            return format("Nachrichten %@/%@", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^Medien ([0-9.,]+)/([0-9.,]+)$"#) {
            return format("Medien %@/%@", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^Dateien werden vorbereitet \(([0-9.,]+)/([0-9.,]+)\)$"#) {
            return format("Dateien werden vorbereitet (%@/%@)", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^Sicherung wird gepackt \(([0-9.,]+)/([0-9.,]+)\)$"#) {
            return format("Sicherung wird gepackt (%@/%@)", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^Sicherung wird geprüft \(([0-9.,]+)/([0-9.,]+)\)$"#) {
            return format("Sicherung wird geprüft (%@/%@)", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^Dateien werden entpackt \(([0-9.,]+)/([0-9.,]+)\)$"#) {
            return format("Dateien werden entpackt (%@/%@)", values[0], values[1])
        }
        if let values = captures(in: source, pattern: #"^([0-9.,]+) Medienanhänge werden ausgewertet …$"#) {
            return format("%@ Medienanhänge werden ausgewertet …", values[0])
        }
        if let values = captures(in: source, pattern: #"^([0-9.,]+) weitere WhatsApp-Konten werden geprüft …$"#) {
            return format("%@ weitere WhatsApp-Konten werden geprüft …", values[0])
        }
        if let values = captures(in: source, pattern: #"^([0-9.,]+) Chats vorbereitet; Nachrichten werden übernommen …$"#) {
            return format("%@ Chats vorbereitet; Nachrichten werden übernommen …", values[0])
        }
        if let values = captures(in: source, pattern: #"^(.+) wird ins Archiv übernommen …$"#) {
            return format("%@ wird ins Archiv übernommen …", values[0])
        }
        if let values = captures(in: source, pattern: #"^Zusatzkonto ([0-9]+): Chatdatenbank wird extrahiert …$"#) {
            return format("Zusatzkonto %@: Chatdatenbank wird extrahiert …", values[0])
        }
        if let values = captures(in: source, pattern: #"^Zusatzkonto ([0-9]+): Medien werden extrahiert …$"#) {
            return format("Zusatzkonto %@: Medien werden extrahiert …", values[0])
        }
        if let values = captures(in: source, pattern: #"^Zusatzkonto ([0-9]+): Medien ([0-9.,]+)/([0-9.,]+)$"#) {
            return format("Zusatzkonto %@: Medien %@/%@", values[0], values[1], values[2])
        }
        return localized(source)
    }

    private static func captures(in source: String, pattern: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) else {
            return nil
        }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: source).map { String(source[$0]) }
        }
    }
}
