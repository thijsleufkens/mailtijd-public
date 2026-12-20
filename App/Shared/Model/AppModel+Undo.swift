#if os(macOS)
import AppKit
import MailtijdKit

/// ⌘Z: in een tekstveld tekst terugdraaien, anders de laatste mailactie.
extension AppModel {
    /// De store met de meest recente actie die nog terug kan.
    private var latestUndoStore: MailStore? {
        profileAccounts.map { store($0.id) }
            .filter { $0.lastUndo != nil }
            .max { ($0.lastUndo?.at ?? .distantPast) < ($1.lastUndo?.at ?? .distantPast) }
    }

    /// Voor het menu: wat ⌘Z nu terugdraait.
    var mailUndoLabel: String? { latestUndoStore?.lastUndo?.label.lowercased() }

    func undoOrTextUndo() {
        let window = NSApp.keyWindow
        let responder = window?.firstResponder
        // Opstel- en afspraakvensters (webeditor, tekstvelden) houden hun eigen ⌘Z.
        let id = window?.identifier?.rawValue ?? ""
        let otherWindow = id.hasPrefix("compose") || id.hasPrefix("event") || !(window?.isMainWindow ?? true)
        if otherWindow || responder is NSText || responder is NSTextField {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else if let s = latestUndoStore {
            s.performUndo()
        } else {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        }
    }
}
#endif
