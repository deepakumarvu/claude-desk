// ⌘P: type a few letters, ↑/↓ to pick, ⏎ to open the session, ⎋ to close.
import SwiftUI

struct QuickOpen: View {
    @EnvironmentObject var model: DeskModel
    @State private var query = ""
    @State private var picked = 0

    /// Best match first (title, then older titles, then folder); within that, open tabs, then running
    /// sessions, then the rest by last message.
    private var results: [SessionInfo] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        let matches = model.sessions(matching: query)
        func rank(_ s: SessionInfo) -> (Int, Int) {
            let level = model.matchLevel(s, words) ?? 3
            if model.tabs.contains(where: { $0.sessionId == s.id }) { return (level, 0) }
            return (level, model.running[s.id] != nil ? 1 : 2)
        }
        return matches.enumerated().sorted {
            let (a, b) = (rank($0.element), rank($1.element))
            return (a.0, a.1, $0.offset) < (b.0, b.1, $1.offset)
        }.map(\.element)
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            QuickField(text: $query,
                       onMove: { step in picked = min(max(picked + step, 0), max(results.count - 1, 0)) },
                       onEnter: { open(results) },
                       onCancel: { model.quickOpen = false })
                .frame(height: 22)
                .padding(12)
                .onChange(of: query) { picked = 0 }
            if model.quickOpenBeside, let tab = model.selectedTab {
                Text("Open beside “\(tab.title)”").font(.system(size: 11)).foregroundStyle(UI.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            Divider().overlay(UI.border)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, session in
                            // Keyed by session, not position: an index key kept the old first row's
                            // name on screen as typing narrowed the list.
                            QuickOpenRow(session: session, picked: index == picked)
                                .contentShape(Rectangle())
                                .onTapGesture { picked = index; open(results) }
                        }
                        if results.isEmpty {
                            Text("No sessions match").foregroundStyle(UI.dim).padding(12)
                        }
                    }
                }
                .onChange(of: picked) { if results.indices.contains(picked) { scroll.scrollTo(results[picked].id) } }
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 10).fill(UI.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(UI.border))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
    }

    private func open(_ results: [SessionInfo]) {
        guard results.indices.contains(picked) else { return }
        let beside = model.quickOpenBeside
        model.quickOpen = false
        if beside { model.openBeside(results[picked]) } else { model.open(results[picked]) }
    }
}

struct QuickOpenRow: View {
    @EnvironmentObject var model: DeskModel
    let session: SessionInfo
    let picked: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(model.title(session)).lineLimit(1)
            if model.isArchived(session) { ArchivedTag() }
            if let project = model.state.project(of: session.id) {
                Text(project).foregroundStyle(UI.dim).lineLimit(1)
            }
            Spacer()
            if model.tabs.contains(where: { $0.sessionId == session.id }) {
                Text("open").foregroundStyle(UI.dim)
            } else if let running = model.running[session.id] {
                if running.kind == "interactive" {
                    Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(UI.dim)
                } else {
                    Circle().fill(Color.green.opacity(0.7)).frame(width: 6, height: 6)
                }
            }
        }
        .padding(.horizontal, 12).frame(height: 30)
        .background(picked ? UI.selected : .clear)
    }
}

/// The ⌘P text box. An AppKit field so it can take the keyboard from the terminal the moment it
/// appears (SwiftUI focus loses to the terminal, and the sidebar search got it instead), and so
/// ↑/↓/⏎/⎋ reach us while typing.
struct QuickField: NSViewRepresentable {
    @Binding var text: String
    let onMove: (Int) -> Void
    let onEnter: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = "Go to session…"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = Theme.foreground
        field.delegate = context.coordinator
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QuickField
        init(_ parent: QuickField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.onEnter()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}
