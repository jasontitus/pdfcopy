import AppKit
import ApplicationServices
// ax: prints identified texts, window title, sheets/alerts, and how long the app took to answer.
let t = Date()
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "local.pdfcopy.app").first else { print("DEAD"); exit(0) }
let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 20)
func get(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil }
var out: [String] = []
func walk(_ e: AXUIElement, _ d: Int) {
    let role = get(e, "AXRole") as? String ?? ""
    if role == "AXWindow" { out.append("win=\(get(e, "AXTitle") as? String ?? "")") }
    let inSheet = role == "AXSheet" || role == "AXDialog"
    if role == "AXStaticText", let s = get(e, "AXValue") as? String, !s.isEmpty { out.append(s) }
    if inSheet { out.append("[sheet]") }
    if d > 9 || role == "AXScrollArea" || role == "AXMenuBar" { return }
    for c in get(e, "AXChildren") as? [AXUIElement] ?? [] { walk(c, d + 1) }
}
for w in get(root, "AXWindows") as? [AXUIElement] ?? [] { walk(w, 0) }
print("\(Int(Date().timeIntervalSince(t) * 1000))ms trusted=\(AXIsProcessTrusted()) | " + out.joined(separator: " | "))
