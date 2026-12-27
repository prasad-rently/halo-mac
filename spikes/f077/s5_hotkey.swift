// F-077 spike S5: ⌥Space with RegisterEventHotKey, and a floating panel over a
// full-screen app.
//
//   xcrun swiftc -O -parse-as-library s5_hotkey.swift -o s5
//   ./s5 register                 which combinations register; is the key delivered
//   ./s5 fullscreen               panel over another process's full-screen window
//   ./s5 fsapp                    (helper) a full-screen window
import AppKit
import Carbon.HIToolbox
import SwiftUI

func now() -> Double { CACurrentMediaTime() }
func spin(_ s: Double) {
    let end = Date(timeIntervalSinceNow: s)
    while Date() < end {
        if let e = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.01), inMode: .default, dequeue: true) {
            NSApp.sendEvent(e)
        }
    }
}

var fired = 0

func installHandler() {
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in fired += 1; return noErr }, 1, &type, nil, nil)
}

func register(_ modifiers: Int, _ id: UInt32) -> (OSStatus, EventHotKeyRef?) {
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers),
                                     EventHotKeyID(signature: 0x48414C4F, id: id), GetApplicationEventTarget(), 0, &ref)
    return (status, ref)
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct PanelView: View {
    @State var text = ""
    var body: some View {
        TextField("Search", text: $text).textFieldStyle(.plain).font(.system(size: 20))
            .padding(20).background(.ultraThinMaterial, in: Capsule()).padding(12)
    }
}

func makePanel(joinsFullScreen: Bool) -> KeyPanel {
    let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 90),
                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isFloatingPanel = true
    p.level = .floating
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hidesOnDeactivate = false
    if joinsFullScreen { p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary] }
    p.contentView = NSHostingView(rootView: PanelView())
    p.center()
    return p
}

/// WindowServer's view: is our window on the current space? Needs no permission.
func onScreen(_ window: NSWindow) -> Bool {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.contains { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
}

@main struct Main {
    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "register"
        let app = NSApplication.shared
        // "--regular": a Dock app like Halo, rather than a menu-bar-only one.
        app.setActivationPolicy(mode == "fsapp" || CommandLine.arguments.contains("--regular") ? .regular : .accessory)
        app.finishLaunching()

        switch mode {
        case "fsapp":
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400),
                             styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            w.collectionBehavior = [.fullScreenPrimary]
            w.backgroundColor = .systemTeal
            w.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            spin(1)
            w.toggleFullScreen(nil)
            spin(14)
            w.toggleFullScreen(nil)
            spin(1.5)

        case "register":
            installHandler()
            let trusted = AXIsProcessTrusted()
            print("process has Accessibility permission: \(trusted)")
            for (label, mods) in [("⌥Space", optionKey), ("⌥⇧Space", optionKey | shiftKey),
                                  ("⌃⌥Space", controlKey | optionKey), ("⌘⇧Space", cmdKey | shiftKey)] {
                let (status, ref) = register(mods, UInt32(mods))
                print("\(label): RegisterEventHotKey status \(status)")
                if let ref { UnregisterEventHotKey(ref) }
            }
            let (status, ref) = register(optionKey, 1)
            guard status == noErr else { return }
            if CGPreflightPostEventAccess() {
                for _ in 0..<3 {
                    for down in [true, false] {
                        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: down)!
                        e.flags = .maskAlternate
                        e.post(tap: .cghidEventTap)
                    }
                    spin(0.3)
                }
                print("synthetic ⌥Space presses delivered to the handler: \(fired) of 3")
            } else {
                print("key delivery: NOT TESTED (posting a synthetic key needs a permission this process lacks)")
            }
            if let ref { UnregisterEventHotKey(ref) }

        case "fullscreen":
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["fsapp"]
            // Made before the other app goes full screen, as a long-lived panel would be.
            let early = [makePanel(joinsFullScreen: false), makePanel(joinsFullScreen: true)]
            for panel in early { panel.orderFront(nil); spin(0.2); panel.orderOut(nil) }
            try! child.run()
            spin(6)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            print("helper is frontmost and full screen: \(front == child.processIdentifier)")
            for joins in [false, true] {
                let panel = early[joins ? 1 : 0]
                var times: [Double] = []
                var visible = false, key = false, stoleFocus = false
                for _ in 0..<5 {
                    let t = now()
                    panel.makeKeyAndOrderFront(nil)
                    panel.displayIfNeeded()
                    CATransaction.flush()
                    var seen = false
                    while now() - t < 1 {
                        if onScreen(panel) { seen = true; break }
                        usleep(1000)
                    }
                    if seen { times.append((now() - t) * 1000) }
                    spin(0.4)
                    visible = onScreen(panel)
                    key = panel.isKeyWindow
                    stoleFocus = NSWorkspace.shared.frontmostApplication?.processIdentifier != child.processIdentifier
                    panel.orderOut(nil)
                    spin(0.3)
                }
                times.sort()
                print("collectionBehavior \(joins ? "canJoinAllSpaces + fullScreenAuxiliary" : "default"): on screen over full screen: \(visible), key window: \(key), took focus from the app: \(stoleFocus), show latency median \(times.isEmpty ? "n/a" : String(format: "%.0f ms", times[times.count / 2])), worst \(times.last.map { String(format: "%.0f ms", $0) } ?? "n/a")")
            }
            child.waitUntilExit()

        default:
            print("usage: s5 register | fullscreen | fsapp")
        }
    }
}
