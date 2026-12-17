// Claude Desk ▸ Settings… (⌘,). Values live in UserDefaults; the rest of the app reads them by these keys.
import ServiceManagement
import SwiftUI

enum Pref {
    static let closeTab = "closeTabAction"        // "ask" (or missing), "keep", "stop"
    static let notify = "notifyWhenDone"          // Bool, default on
    static let startFolder = "defaultFolder"      // folder new sessions start in
    static let sound = "notificationSound"        // "default", "none", or a Mac alert sound name (Glass, Ping…)
    static let notifyAsk = "notifyWhenAsking"     // Bool, default on: a session stopped on a permission prompt
    static let askSound = "askingSound"           // as `sound`, for those
    static let keepAwake = "keepMacAwake"         // Bool, default on: no idle sleep while the app is open
    static let restartOnNew = "restartOnNewClaude" // Bool, default on: quiet sessions move to a new Claude by themselves
    static var restartOnNewClaude: Bool { UserDefaults.standard.object(forKey: restartOnNew) as? Bool ?? true }

    /// The Mac alert sounds; make-app.sh copies them into the app, where notifications can use them.
    static let sounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop",
                         "Purr", "Sosumi", "Submarine", "Tink"]
    static var notificationSound: String { UserDefaults.standard.string(forKey: sound) ?? "default" }

    static var notifyWhenDone: Bool { UserDefaults.standard.object(forKey: notify) as? Bool ?? true }
    static var notifyWhenAsking: Bool { UserDefaults.standard.object(forKey: notifyAsk) as? Bool ?? true }
    static var askingSound: String { UserDefaults.standard.string(forKey: askSound) ?? "default" }
    static var newSessionFolder: String { UserDefaults.standard.string(forKey: startFolder) ?? Claude.devFolder }
}

/// Like `caffeinate -i` with no time limit, while the app runs (and the setting is on): the Mac doesn't
/// idle-sleep, so sessions keep going while you're away (Claude's own caffeinate lasts 5 minutes and only
/// while a session is busy). The screen still sleeps; closing the lid still sleeps the Mac.
@MainActor
enum KeepAwake {
    private static var activity: NSObjectProtocol?

    static func apply() {
        let on = UserDefaults.standard.object(forKey: Pref.keepAwake) as? Bool ?? true
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                             reason: "Claude Desk keeps sessions running")
        } else if !on, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
}

struct SettingsView: View {
    @AppStorage(Pref.closeTab) private var closeTab = "ask"
    @AppStorage(Pref.notify) private var notify = true
    @AppStorage(Pref.startFolder) private var folder = Claude.devFolder
    @AppStorage(Pref.sound) private var sound = "default"
    @AppStorage(Pref.notifyAsk) private var notifyAsk = true
    @AppStorage(Pref.askSound) private var askSound = "default"
    @AppStorage(Pref.keepAwake) private var keepAwake = true
    @AppStorage(Pref.restartOnNew) private var restartOnNew = true
    /// Kept by macOS (System Settings ▸ General ▸ Login Items), not by the app.
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Picker("Closing a tab", selection: $closeTab) {
                Text("Ask each time").tag("ask")
                Text("Keep the session running").tag("keep")
                Text("Stop the session").tag("stop")
            }
            Toggle("Notify when a background session finishes", isOn: $notify)
            Picker("Notification sound", selection: $sound) {
                Text("macOS default").tag("default")
                Text("None").tag("none")
                Divider()
                ForEach(Pref.sounds, id: \.self) { Text($0).tag($0) }
            }
            .disabled(!notify)
            .onChange(of: sound) { NSSound(named: NSSound.Name(sound))?.play() }   // hear it as you pick
            Toggle("Notify when a background session asks for permission", isOn: $notifyAsk)
            Picker("Permission sound", selection: $askSound) {
                Text("macOS default").tag("default")
                Text("None").tag("none")
                Divider()
                ForEach(Pref.sounds, id: \.self) { Text($0).tag($0) }
            }
            .disabled(!notifyAsk)
            .onChange(of: askSound) { NSSound(named: NSSound.Name(askSound))?.play() }
            Toggle("Keep the Mac awake while the app is open", isOn: $keepAwake)
                .onChange(of: keepAwake) { KeepAwake.apply() }
                .help("No idle sleep, so sessions keep running while you're away. The screen still sleeps; closing the lid still sleeps the Mac.")
            Toggle("Move quiet sessions to a new Claude version by themselves", isOn: $restartOnNew)
                .help("After a Claude Code update, a session still on the old version restarts on the new one once it has had no message for 10 minutes. Its conversation is kept; the tab you're on stays selected.")
            Toggle("Open at login", isOn: $openAtLogin)
                .disabled(!Notify.available)   // only the installed app, not a bare build
                .onChange(of: openAtLogin) {
                    if openAtLogin { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    openAtLogin = SMAppService.mainApp.status == .enabled   // show what macOS actually did
                }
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
