// Claude Desk ▸ Settings… (⌘,). Values live in UserDefaults; the rest of the app reads them by these keys.
import SwiftUI

enum Pref {
    static let closeTab = "closeTabAction"        // "ask" (or missing), "keep", "stop"
    static let notify = "notifyWhenDone"          // Bool, default on
    static let startFolder = "defaultFolder"      // folder new sessions start in

    static var notifyWhenDone: Bool { UserDefaults.standard.object(forKey: notify) as? Bool ?? true }
    static var newSessionFolder: String { UserDefaults.standard.string(forKey: startFolder) ?? Claude.devFolder }
}

struct SettingsView: View {
    @AppStorage(Pref.closeTab) private var closeTab = "ask"
    @AppStorage(Pref.notify) private var notify = true
    @AppStorage(Pref.startFolder) private var folder = Claude.devFolder

    var body: some View {
        Form {
            Picker("Closing a tab", selection: $closeTab) {
                Text("Ask each time").tag("ask")
                Text("Keep the session running").tag("keep")
                Text("Stop the session").tag("stop")
            }
            Toggle("Notify when a background session finishes", isOn: $notify)
            LabeledContent("New sessions start in") {
                HStack {
                    Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { if let picked = Ask.folder(start: folder) { folder = picked } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }
}
