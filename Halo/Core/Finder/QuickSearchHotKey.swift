import Carbon.HIToolbox
import Foundation

// MARK: - QuickSearchHotKey  (F-077)
//
// The global shortcut for Quick Search. Carbon's hot-key registration works in
// any app without the Accessibility permission (spike S5). ⌘Space is not
// offered: it belongs to Spotlight unless the user frees it.

enum QuickSearchShortcut: String, CaseIterable, Identifiable, Sendable {
    case optionSpace, controlSpace, optionShiftSpace, commandShiftF, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionSpace: return "⌥ Space"
        case .controlSpace: return "⌃ Space"
        case .optionShiftSpace: return "⌥⇧ Space"
        case .commandShiftF: return "⌘⇧ F"
        case .off: return "Off"
        }
    }

    var combination: (key: UInt32, modifiers: UInt32)? {
        switch self {
        case .optionSpace: return (UInt32(kVK_Space), UInt32(optionKey))
        case .controlSpace: return (UInt32(kVK_Space), UInt32(controlKey))
        case .optionShiftSpace: return (UInt32(kVK_Space), UInt32(optionKey | shiftKey))
        case .commandShiftF: return (UInt32(kVK_ANSI_F), UInt32(cmdKey | shiftKey))
        case .off: return nil
        }
    }

    static let defaultsKey = "haloFinder.hotKey"

    static var saved: QuickSearchShortcut {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(QuickSearchShortcut.init) ?? .optionSpace
    }
}

@MainActor
final class QuickSearchHotKey {

    static let shared = QuickSearchHotKey()

    var onPress: (() -> Void)?

    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x484C_4653  // "HLFS"

    private init() {}

    /// False when another app already holds the combination.
    @discardableResult
    func register(_ shortcut: QuickSearchShortcut) -> Bool {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        guard let combination = shortcut.combination else { return true }
        installHandler()
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(combination.key, combination.modifiers, id,
                                         GetApplicationEventTarget(), 0, &reference)
        return status == noErr
    }

    private func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            // Other hot keys in the app pass through.
            guard status == noErr, id.signature == 0x484C_4653 else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { QuickSearchHotKey.shared.onPress?() }
            return noErr
        }, 1, &type, nil, &handler)
    }
}
