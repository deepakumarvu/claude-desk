// ⌘P: type a few letters, ↑/↓ to pick, ⏎ to open the session, ⎋ to close.
import SwiftUI

struct QuickOpen: View {
    @EnvironmentObject var model: DeskModel
    @State private var query = ""
    @State private var picked = 0
    @FocusState private var focused: Bool

    /// Open tabs first, then running sessions, then the rest by last message.
    private var results: [SessionInfo] {
        let matches = model.sessions(matching: query)
        func rank(_ s: SessionInfo) -> Int {
            if model.tabs.contains(where: { $0.sessionId == s.id }) { return 0 }
            return model.running[s.id] != nil ? 1 : 2
        }
        return matches.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    var body: some View {
        let results = results
        VStack(spacing: 0) {
            TextField("Go to session…", text: $query)
                .textFieldStyle(.plain).font(.system(size: 15))
                .padding(12)
                .focused($focused)
                .onSubmit { open(results) }
                .onChange(of: query) { picked = 0 }
            Divider().overlay(UI.border)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, session in
                            QuickOpenRow(session: session, picked: index == picked)
                                .id(index)
                                .contentShape(Rectangle())
                                .onTapGesture { picked = index; open(results) }
                        }
                        if results.isEmpty {
                            Text("No sessions match").foregroundStyle(UI.dim).padding(12)
                        }
                    }
                }
                .onChange(of: picked) { scroll.scrollTo(picked) }
            }
            .frame(maxHeight: 380)
        }
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 10).fill(UI.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(UI.border))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { picked = min(picked + 1, max(results.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { picked = max(picked - 1, 0); return .handled }
        .onExitCommand { model.quickOpen = false }
    }

    private func open(_ results: [SessionInfo]) {
        guard results.indices.contains(picked) else { return }
        model.quickOpen = false
        model.open(results[picked])
    }
}

struct QuickOpenRow: View {
    @EnvironmentObject var model: DeskModel
    let session: SessionInfo
    let picked: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(model.title(session)).lineLimit(1)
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
