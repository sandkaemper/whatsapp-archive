// Drives the real app through the accessibility API and photographs its window.
// Usage: capture PID OUTPUT_DIR main|update
import AppKit
import ApplicationServices

let pid = pid_t(CommandLine.arguments[1])!
let output = CommandLine.arguments[2]
let app = AXUIElementCreateApplication(pid)
var failures = 0
let mainFrame = CGRect(x: 40, y: 40, width: 1120, height: 780)
var main = app

func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, "AXChildren") as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { attribute(element, "AXRole") as? String ?? "?" }
func labels(_ element: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue", "AXHelp", "AXPlaceholderValue"].compactMap { attribute(element, $0) as? String }.filter { !$0.isEmpty }
}

func frame(_ element: AXUIElement) -> CGRect {
    var origin = CGPoint.zero, size = CGSize.zero
    if let value = attribute(element, "AXPosition") { AXValueGetValue(value as! AXValue, .cgPoint, &origin) }
    if let value = attribute(element, "AXSize") { AXValueGetValue(value as! AXValue, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
}

func search(_ element: AXUIElement, depth: Int = 0, _ matches: (AXUIElement) -> Bool) -> AXUIElement? {
    if matches(element) { return element }
    guard depth < 40 else { return nil }
    for child in children(element) {
        if let found = search(child, depth: depth + 1, matches) { return found }
    }
    return nil
}

func dump(_ element: AXUIElement, depth: Int = 0) {
    guard depth < 25 else { return }
    log(String(repeating: "  ", count: depth) + role(element) + " " + labels(element).joined(separator: " | ").prefix(120) + " \(frame(element))")
    children(element).forEach { dump($0, depth: depth + 1) }
}

func windows() -> [AXUIElement] { attribute(app, "AXWindows") as? [AXUIElement] ?? [] }
func sheet() -> AXUIElement? { windows().lazy.compactMap { search($0) { role($0) == "AXSheet" } }.first }

func find(_ text: String, role wanted: String? = nil, in root: () -> AXUIElement? = { app }, seconds: Double = 6) -> AXUIElement? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if let root = root(), let found = search(root, { element in
            (wanted == nil || role(element) == wanted) && role(element) != "AXMenuBarItem"
                && labels(element).contains { $0 == text || $0.hasPrefix(text) } && frame(element).width > 0
        }) { return found }
        usleep(200_000)
    } while Date() < end
    failures += 1
    log("NOT FOUND: \(text)")
    dump(root() ?? app)
    return nil
}

func post(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
    usleep(60_000)
}

func click(_ element: AXUIElement?, right: Bool = false) {
    guard let element else { return }
    let box = frame(element)
    let point = CGPoint(x: box.midX, y: box.midY)
    post(.mouseMoved, point, .left)
    post(right ? .rightMouseDown : .leftMouseDown, point, right ? .right : .left)
    post(right ? .rightMouseUp : .leftMouseUp, point, right ? .right : .left)
    usleep(900_000)
}

func type(_ text: String) {
    for character in text.utf16 {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
            var unit = character
            event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event?.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
    usleep(900_000)
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    usleep(900_000)
}

let escape: CGKeyCode = 53

func scroll(_ root: AXUIElement?, _ lines: Int32) {
    guard let root else { return }
    let box = frame(root)
    post(.mouseMoved, CGPoint(x: box.midX, y: box.midY), .left)
    for _ in 0..<20 {
        CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
    usleep(900_000)
}

/// Photographs what is visible in the area of `element`, so that menus and sheets are included.
func shot(_ name: String, _ element: AXUIElement?) {
    guard let element else { failures += 1; return log("NO ELEMENT FOR \(name)") }
    // The main window keeps its place; its reported frame can be stale while a menu is open.
    let box = CFEqual(element, main) ? mainFrame : frame(element).integral
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-R", "\(Int(box.minX)),\(Int(box.minY)),\(Int(box.width)),\(Int(box.height))", "\(output)/\(name).png"]
    try? process.run()
    process.waitUntilExit()
    log("shot \(name) \(box) status \(process.terminationStatus)")
}

func waitForMainWindow() -> AXUIElement? {
    for _ in 0..<50 {
        if let window = windows().first(where: { frame($0).width > 800 }) { return window }
        usleep(300_000)
    }
    return nil
}

log("AX trusted: \(AXIsProcessTrusted()), screens: \(NSScreen.screens.map { "\($0.frame) @\($0.backingScaleFactor)" })")
NSRunningApplication(processIdentifier: pid)?.activate()

if CommandLine.arguments[3] == "update" {
    _ = find("Installieren und neu starten", seconds: 25)
    let dialog = windows().first { search($0) { labels($0).contains("Installieren und neu starten") } != nil }
    shot("update", dialog)
    exit(failures == 0 ? 0 : 1)
}

guard let mainWindow = waitForMainWindow() else { dump(app); exit(1) }
main = mainWindow
var origin = mainFrame.origin, size = mainFrame.size
AXUIElementSetAttributeValue(main, "AXPosition" as CFString, AXValueCreate(.cgPoint, &origin)!)
AXUIElementSetAttributeValue(main, "AXSize" as CFString, AXValueCreate(.cgSize, &size)!)
sleep(2)

click(find("Lena Hoffmann"))
sleep(3)
shot("uebersicht", main)
click(find("Skiwochenende 2027"))
sleep(1)
shot("gruppe", main)

click(find("Anwenden", role: "AXButton"))
shot("zeitraum", main)
click(find("Zurücksetzen", role: "AXButton"))

sleep(2)
/// Accessibility frames can be stale right after the list changed, so check that the menu opened.
func openContextMenu() {
    for _ in 0..<5 {
        click(find("Lena Hoffmann"), right: true)
        if search(app, { role($0) == "AXMenuItem" && labels($0).contains("Anzeigenamen ändern") }) != nil { return }
        key(escape)
        sleep(1)
    }
}
openContextMenu()
shot("kontextmenue", main)
click(find("Anzeigenamen ändern", role: "AXMenuItem"))
sleep(1)
shot("umbenennen", main)
key(escape)

click(find("Lena Hoffmann"))
click(find("Chat-Aktionen"))
click(find("Chats zusammenführen", role: "AXMenuItem"))
click(find("+49 30 23125001", in: sheet))
shot("zusammenfuehren", main)
click(find("Abbrechen", role: "AXButton", in: sheet))

click(find("Einstellungen", role: "AXButton"))
_ = find("Backup einlesen", in: sheet)
sleep(2)
shot("einstellungen", main)
scroll(sheet(), -10)
shot("konten", main)
scroll(sheet(), 10)
click(find("Archiv sichern", role: "AXButton", in: sheet))
sleep(2)
let savePanel = windows().first { labels($0).contains("Archiv sichern") }
shot("sichern", savePanel)
click(find("Sichern", role: "AXButton", in: { savePanel }))
sleep(1)
let password = find("Sicherungs-Passwort festlegen")
shot("passwort", windows().first { search($0) { labels($0).contains("Sicherungs-Passwort festlegen") } != nil })
if password != nil { key(escape) }

click(find("Chats und Nachrichten suchen"))
type("Hütte")
sleep(1)
shot("suche", main)
log("failures: \(failures)")
exit(failures == 0 ? 0 : 1)
