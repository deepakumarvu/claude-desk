// Layout follows the Claude desktop app: sessions on the left, the session in the middle with
// tabs on top, details on the right.
import SwiftUI

enum UI {
    static let sidebar = Color(nsColor: Theme.sidebar)
    static let panel = Color(nsColor: Theme.sidebar)
    static let tabBar = Color(nsColor: Theme.sidebar)
    static let border = Color(nsColor: Theme.border)
    static let text = Color(nsColor: Theme.foreground)
    static let dim = Color(nsColor: Theme.dim)
    static let selected = Color(nsColor: Theme.selected)
    static let accent = Color(nsColor: Theme.accent)
}

struct ContentView: View {
    @EnvironmentObject var model: DeskModel

    var body: some View {
        HStack(spacing: 0) {
            if model.showSidebar {
                Sidebar().frame(width: model.sidebarWidth)
                DragDivider(axis: .horizontal, size: $model.sidebarWidth, range: 180...520, invert: false,
                            onEnd: model.saveWorkspace)
            }
            // Drag the dividers to resize the session, the side terminal and the details.
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    TabStrip()
                    if model.memoryLow {
                        Label("Memory is low: Claude may stop idle background sessions", systemImage: "memorychip")
                            .font(.system(size: 12)).foregroundStyle(UI.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(UI.accent.opacity(0.12))
                    }
                    GeometryReader { geo in
                        let pair = model.splitShown
                        let width = geo.size.width, height = geo.size.height
                        let left = min(max(model.splitWidth ?? width / 2, 300), max(300, width - 305))
                        ZStack(alignment: .topLeading) {
                            // Every tab's terminal stays in the window; switching only hides and shows them,
                            // so nothing is resized or re-added and Claude keeps its screen as drawn.
                            // In split view the pair is shown side by side; the current one has the orange line.
                            ForEach(model.tabs) { tab in
                                let side = pair.map { tab.id == $0.left ? 0 : tab.id == $0.right ? 1 : nil } ?? nil
                                SessionPane(tab: tab, visible: tab.id == model.selectedTabId || side != nil)
                                    .overlay(alignment: .top) {
                                        if side != nil, tab.id == model.selectedTabId { Rectangle().fill(UI.accent).frame(height: 2) }
                                    }
                                    .frame(width: side == nil ? width : side == 0 ? left : width - left - 5, height: height)
                                    .offset(x: side == 1 ? left + 5 : 0)
                            }
                            if pair != nil {
                                DragDivider(axis: .horizontal,
                                            size: Binding(get: { left }, set: { model.splitWidth = $0 }),
                                            range: 300...max(300, width - 305), invert: false,
                                            onEnd: model.saveWorkspace)
                                    .frame(height: height)
                                    .offset(x: left)
                            }
                            if model.tabs.isEmpty {
                                EmptyState().frame(width: width, height: height)
                            }
                        }
                    }
                }
                .frame(minWidth: 400, maxWidth: .infinity)
                if model.showRightColumn {
                    DragDivider(axis: .horizontal, size: $model.rightWidth, range: 220...900, invert: true,
                                onEnd: model.saveWorkspace)
                    RightColumn().frame(width: model.rightWidth)
                }
            }
        }
        .background(Color(nsColor: Theme.background))
        .foregroundStyle(UI.text)
        .font(.system(size: 13))
        .overlay(alignment: .top) {
            if model.quickOpen {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.25).onTapGesture { model.quickOpen = false }
                    QuickOpen().padding(.top, 70)
                }
            }
        }
    }
}

/// The tab's terminal, or a "stopped" notice with Resume when the session ended by itself.
struct SessionPane: View {
    @EnvironmentObject var model: DeskModel
    @ObservedObject var tab: SessionTab
    let visible: Bool

    var body: some View {
        if tab.ended {
            VStack(spacing: 10) {
                Text("This session stopped").font(.system(size: 15, weight: .semibold))
                Text((tab.endReason ?? "It ended outside Claude Desk (a restart, or `claude stop`).") + " The conversation is saved.")
                    .foregroundStyle(UI.dim)
                Button("Resume") { model.resume(tab) }.keyboardShortcut(.defaultAction).tint(UI.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: Theme.background))
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
        } else {
            // Hidden tabs draw nothing at all, background included, or the top one covers the shown tab.
            TerminalHost(view: tab.terminal, visible: visible)
                .padding(.leading, 8)
                .background(visible ? Color(nsColor: Theme.background) : .clear)
                .allowsHitTesting(visible)
        }
    }
}

struct TopHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct Sidebar: View {
    @EnvironmentObject var model: DeskModel
    @State private var topHeight: CGFloat = 80

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { model.newSession() } label: {
                Label("New session", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RowButton())
            .padding(.top, 8)
            Button { model.newProject() } label: {
                Label("New project", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RowButton())

            SearchField(text: $model.search)
                .padding(.horizontal, 4).padding(.vertical, 6)

            if let message = model.message {
                Text(message).font(.caption).foregroundStyle(UI.dim).padding(.horizontal, 12).padding(.top, 4)
            }

            if !model.search.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        let results = model.searchResults
                        SectionHeader(results.isEmpty ? "No matches" : "\(results.count) found")
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, session in
                            SessionRow(session: session, depth: 0, picked: index == model.searchPick)
                        }
                    }
                    .padding(.bottom, 12)
                }
            } else if let list = model.sideList {
                SideListView(list: list)
            } else {
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        // Top: what you're working on. Sized to fit, at most 45% of the height.
                        ScrollViewReader { scroll in ScrollView {
                            VStack(alignment: .leading, spacing: 1) {
                                let pins = model.pins
                                if !pins.isEmpty {
                                    SectionHeader("Pinned")
                                    // One list of projects and sessions; drag to rearrange.
                                    ForEach(pins, id: \.key) { pin in
                                        Group {
                                            switch pin {
                                            case .project(let name): ProjectGroup(name: name)
                                            case .session(let id): SessionList(group: model.pinnedGroup(id), depth: 0)
                                            }
                                        }
                                        .onDrop(of: [.text], delegate: PinDrop(target: pin.key, model: model))
                                    }
                                }
                                SectionHeader("Live")
                                if model.liveSessions.isEmpty {
                                    Text("Nothing running").font(.system(size: 12)).foregroundStyle(UI.dim)
                                        .padding(.horizontal, 8).padding(.bottom, 6)
                                }
                                SessionList(group: model.liveSessions, depth: 0)
                                let restartable = model.restartable.count
                                if restartable > 0 {
                                    Button { model.restartAllOnNewVersion() } label: {
                                        Label("Restart \(restartable) on new Claude", systemImage: "arrow.up.circle")
                                            .foregroundStyle(UI.dim).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(RowButton())
                                    .help("Stop and resume each idle session still on an old Claude version; conversations are kept")
                                }
                            }
                            .padding(.bottom, 8)
                            .background(GeometryReader { inner in
                                Color.clear.preference(key: TopHeight.self, value: inner.size.height)
                            })
                        }
                        .frame(height: min(topHeight, geo.size.height * 0.45))
                        .onPreferenceChange(TopHeight.self) { topHeight = $0 }
                        .onChange(of: model.listPick) { if let id = model.listPick { scroll.scrollTo(id) } }
                        }

                        Rectangle().fill(UI.border).frame(height: 1).padding(.horizontal, 4)

                        // Bottom: everything else.
                        ScrollViewReader { scroll in ScrollView {
                            VStack(alignment: .leading, spacing: 1) {
                                if !model.otherProjects.isEmpty {
                                    SectionHeader("Projects")
                                    ForEach(model.otherProjects, id: \.self) { ProjectGroup(name: $0) }
                                }
                                SectionHeader("Recents")
                                let recents = model.shownRecents
                                SessionList(group: recents.sessions, depth: 0)
                                if recents.hidden > 0 {
                                    Button { model.recentLimit += 20 } label: {
                                        Text("Show more (\(recents.hidden))")
                                            .foregroundStyle(UI.dim).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(RowButton())
                                }
                            }
                            .padding(.bottom, 12)
                        }
                        .onChange(of: model.listPick) { if let id = model.listPick { scroll.scrollTo(id) } }
                        }

                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter() }
        .padding(.horizontal, 6)
        .background(UI.sidebar)
    }
}

/// Right column: the tab's shell on top (when shown), its details below.
struct RightColumn: View {
    @EnvironmentObject var model: DeskModel

    var body: some View {
        if let tab = model.selectedTab {
            ShellAndDetails(tab: tab)
        } else {
            RightPanel()
        }
    }
}

struct ShellAndDetails: View {
    @ObservedObject var tab: SessionTab

    @EnvironmentObject var model: DeskModel

    var body: some View {
        VStack(spacing: 0) {
            if tab.showShell, let shell = tab.shell {
                HStack(spacing: 8) {
                    Image(systemName: "terminal").foregroundStyle(UI.dim)
                    Text("Terminal")
                    Text((tab.cwd as NSString).lastPathComponent).foregroundStyle(UI.dim).lineLimit(1)
                    Spacer()
                    Button { tab.toggleShell() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(UI.dim).help("Hide the terminal, keep the panel; it keeps running")
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(UI.tabBar)
                .overlay(alignment: .bottom) { Rectangle().fill(UI.border).frame(height: 1) }
                TerminalHost(view: shell)
                    .padding(.leading, 6)
                    .frame(height: model.shellHeight)
                    .background(Color(nsColor: Theme.background))
                DragDivider(axis: .vertical, size: $model.shellHeight, range: 100...1400, invert: false,
                            onEnd: model.saveWorkspace)
            }
            RightPanel()
        }
    }
}

/// A 1-pixel line you can drag to resize the view next to it.
extension View {
    /// Scrolls when taller than the space it gets, instead of pushing its neighbours off screen.
    func scrollIn() -> some View { ScrollView(.vertical) { self } }
}

struct DragDivider: View {
    let axis: Axis
    @Binding var size: CGFloat
    let range: ClosedRange<CGFloat>
    let invert: Bool        // the resized view sits before the line (right column) → dragging toward it grows it
    var onEnd: () -> Void = {}
    @State private var start: CGFloat?

    var body: some View {
        let horizontal = axis == .horizontal
        Rectangle().fill(UI.border)
            .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
            .padding(horizontal ? .horizontal : .vertical, 2)
            .background(UI.panel)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { (horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let begin = start ?? size
                    start = begin
                    let delta = horizontal ? drag.translation.width : drag.translation.height
                    size = min(max(begin + (invert ? -delta : delta), range.lowerBound), range.upperBound)
                }
                .onEnded { _ in start = nil; onEnd() })
    }
}

struct SearchField: View {
    @Binding var text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(UI.dim)
            TextField("Search sessions", text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(UI.dim) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(UI.selected))
        .background {
            // ⌘K focuses search, ⎋ clears it
            Button("") { NSApp.keyWindow?.makeFirstResponder(nil); SearchField.focus() }
                .keyboardShortcut("k", modifiers: .command).opacity(0)
        }
        .onExitCommand { text = "" }
    }

    static func focus() {
        // The search box is the only text field in the window (the ⌘P box is closed when this runs).
        func find(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(find).first
        }
        if let window = NSApp.keyWindow ?? NSApp.windows.first, let field = window.contentView.flatMap(find) {
            window.makeFirstResponder(field)
        }
    }
}

struct SectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: 12)).foregroundStyle(UI.dim)
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
    }
}

/// A project: a folding header with its sessions under it.
struct ProjectGroup: View {
    @EnvironmentObject var model: DeskModel
    let name: String
    @State private var hover = false
    @State private var targeted = false   // a session is dragged over it

    var body: some View {
        // Folded until you open it; the choice is saved.
        let expanded = model.state.projects[name]?.open == true
        Button { model.setOpen(project: name, !expanded) } label: {
            HStack(spacing: 6) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(UI.dim).frame(width: 10)
                Image(systemName: "folder").foregroundStyle(UI.dim)
                Text(name).lineLimit(1)
                Spacer(minLength: 4)
                // The same actions as right-click, behind a ⋯ that shows on hover (as on session rows).
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                        .frame(width: 18, height: 16).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(UI.dim)
                .opacity(hover ? 1 : 0)
                .help("Options")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButton(selected: targeted))
        .help(model.state.projects[name]?.cwd ?? "")
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        .onDrag {
            model.dragging = DeskModel.Pin.project(name).key
            return NSItemProvider(object: DeskModel.Pin.project(name).key as NSString)
        }
        .onDrop(of: [.text], delegate: ProjectDrop(name: name, model: model, targeted: $targeted))
        if expanded {
            SessionList(group: model.sessions(inProject: name), depth: 1)
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("New session here") { model.newSession(inProject: name) }
        Button(model.state.projects[name]?.pinned == true ? "Unpin" : "Pin") { model.togglePin(project: name) }
        Button("Rename…") { model.rename(project: name) }
        Divider()
        Button("Delete project (keeps its sessions)") { model.delete(project: name) }
    }
}

/// Sessions of one group, each followed by its forks, nested.
struct SessionList: View {
    @EnvironmentObject var model: DeskModel
    let group: [SessionInfo]
    let depth: Int

    var body: some View {
        let ids = Set(group.map(\.id))
        // A fork is drawn under its parent when the parent is in this group.
        let roots = group.filter { model.state.meta($0.id).parent.map { !ids.contains($0) } ?? true }
        ForEach(roots) { SessionTree(session: $0, group: group, depth: depth) }
    }
}

struct SessionTree: View {
    @EnvironmentObject var model: DeskModel
    let session: SessionInfo
    let group: [SessionInfo]
    let depth: Int

    var body: some View {
        let forks = group.filter { model.state.meta($0.id).parent == session.id }
        let collapsed = model.state.meta(session.id).collapsed == true
        SessionRow(session: session, depth: depth, forkCount: forks.count)
        if !collapsed {
            ForEach(forks) { fork in
                SessionTree(session: fork, group: group, depth: depth + 1)
            }
        }
    }
}

struct SessionRow: View {
    @EnvironmentObject var model: DeskModel
    let session: SessionInfo
    let depth: Int
    var forkCount = 0
    var picked = false   // highlighted with ↑/↓ in search results
    var note: String? = nil   // a grey line under the name (Background list)
    @State private var hover = false

    var body: some View {
        let meta = model.state.meta(session.id)
        let running = model.running[session.id]
        let isSelected = model.selectedTab?.sessionId == session.id
        let isOpen = model.tabs.contains { $0.sessionId == session.id }
        Button { model.open(session) } label: {
            HStack(spacing: 6) {
                if forkCount > 0 {
                    // Folds the forks away; shows how many when folded.
                    Button { model.toggleCollapsed(session) } label: {
                        Image(systemName: meta.collapsed == true ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(UI.dim)
                            .frame(width: 12, height: 16).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(meta.collapsed == true ? "Show forks" : "Hide forks")
                } else if meta.parent != nil {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 9)).foregroundStyle(UI.dim)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(model.title(session)).lineLimit(1)
                            .fontWeight(isOpen ? .medium : .regular)
                        if model.isArchived(session), model.sideList != .archived || !model.search.isEmpty {   // not inside the Archived list
                            ArchivedTag()
                        }
                    }
                    if let past = model.matchedPastTitle(session) {
                        Text("was: \(past)").font(.system(size: 11)).foregroundStyle(UI.dim).lineLimit(1)
                    }
                    if let note {
                        Text(note).font(.system(size: 11)).foregroundStyle(UI.dim).lineLimit(2).help(note)
                    }
                }
                Spacer(minLength: 4)
                if forkCount > 0, meta.collapsed == true {
                    Text("\(forkCount)").font(.system(size: 10)).foregroundStyle(UI.dim)
                        .padding(.horizontal, 5).background(Capsule().fill(UI.border))
                        .help("\(forkCount) hidden fork\(forkCount == 1 ? "" : "s")")
                }
                if let original = session.copiedFrom {
                    let name = model.sessions.first { $0.id == original }.map(model.title)
                    Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .medium)).foregroundStyle(UI.dim)
                        .frame(width: 12, height: 12)
                        .help("A copy of “\(name ?? "an earlier session")”: Claude continued it in a copy"
                              + (name == nil ? "." : ". Both are kept; ⋯ → Delete the original if you don't need it."))
                }
                if let old = model.oldVersions[session.id] {
                    Image(systemName: "arrow.up.circle").font(.system(size: 11, weight: .medium)).foregroundStyle(UI.dim)
                        .frame(width: 12, height: 12)
                        .help("Still on Claude \(old); a newer version is installed. ⋯ → Restart on new version")
                }
                if model.isAsking(session.id) {
                    Text("Allow?").font(.system(size: 10, weight: .semibold)).foregroundStyle(UI.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().stroke(UI.accent, lineWidth: 1))
                        .help("Asking for your permission")
                } else if model.waiting.contains(session.id) {
                    Text("Your turn").font(.system(size: 10, weight: .semibold)).foregroundStyle(UI.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().stroke(UI.accent, lineWidth: 1))
                        .help("Finished and waiting for you")
                } else if let running, running.kind == "interactive" {
                    // Open in a plain terminal (e.g. Ghostty): Claude Desk can't attach to it.
                    Image(systemName: "terminal").font(.system(size: 10))
                        .foregroundStyle(model.isWorking(session.id) ? UI.accent : UI.dim)
                        .help("Open in another terminal (pid \(running.pid ?? 0)) — close it there to open it here")
                } else if model.jobRunning.contains(session.id) {
                    JobMark()
                } else if running != nil {
                    Circle().fill(model.isWorking(session.id) ? UI.accent : Color.green.opacity(0.7))
                        .frame(width: 6, height: 6)
                        .help("Running in the background")
                }
                // The same actions as right-click, behind a ⋯ that shows on hover.
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                        .frame(width: 18, height: 16).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(UI.dim)
                .opacity(hover ? 1 : 0)
                .help("Options")
            }
            .padding(.leading, CGFloat(depth) * 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButton(selected: isSelected || picked || model.listPick == session.id))
        .id(session.id)   // ↑/↓ scroll the picked row into view
        .help(session.cwd + (model.memory[session.id].map { " · " + Usage.bytes($0) + " in memory" } ?? ""))
        .onHover { hover = $0 }
        .contextMenu { menuItems }
        // Drag onto a project to move it there, or along the pinned list to reorder.
        .onDrag {
            model.dragging = "session:" + session.id
            return NSItemProvider(object: ("session:" + session.id) as NSString)
        }
    }

    @ViewBuilder private var menuItems: some View {
        let meta = model.state.meta(session.id)
        let running = model.running[session.id]
            Button("Open") { model.open(session) }
            Button("Fork") { model.fork(session) }
            Button(meta.pinned ? "Unpin" : "Pin") { model.togglePin(session) }
            if model.isArchived(session) {
                Button("Unarchive") { model.setArchived(session, false) }
            } else if running == nil, !meta.pinned {
                Button("Archive") { model.setArchived(session, true) }
            }
            Button("Rename…") { model.rename(session) }
            Button("Copy resume command") { model.copyResumeCommand(session) }
            Menu("Move to project") {
                ForEach(model.state.projects.keys.sorted(), id: \.self) { name in
                    Button(name) { model.move(session, to: name) }
                }
                Divider()
                Button("New project…") { model.newProject(adding: session) }
                if meta.project != nil {
                    Button("Remove from project") { model.move(session, to: nil) }
                }
            }
            if let tab = model.tabs.first(where: { $0.sessionId == session.id }) {
                Divider()
                Button("Close tab (keeps running)") { model.close(tab) }
            }
            if let original = session.copiedFrom.flatMap({ id in model.sessions.first { $0.id == id } }) {
                // This session is a copy: the original holds the same history up to the copy.
                Button("Delete the original “\(model.title(original))”…") { model.delete(original) }
            }
            Divider()
            if running?.kind == "background" {
                if let old = model.oldVersions[session.id] {
                    Button("Restart on new version (now \(old))") { model.restartOnNewVersion(session) }
                        .disabled(model.isWorking(session.id) || model.isAsking(session.id))
                }
                Button("Stop session") { model.stop(session) }
            }
            if running?.kind != "interactive" {
                Button("Delete session…", role: .destructive) { model.delete(session) }
            }
    }
}

struct RowButton: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(selected || configuration.isPressed ? UI.selected : .clear))
            .contentShape(Rectangle())
    }
}

/// VS Code-style tabs over the session.
struct TabStrip: View {
    @EnvironmentObject var model: DeskModel
    @State private var dragging: UUID?

    var body: some View {
        HStack(spacing: 0) {
            Button { model.showSidebar.toggle() } label: {
                Image(systemName: "sidebar.left").font(.system(size: 13))
                    .foregroundStyle(model.showSidebar ? UI.text : UI.dim)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("b", modifiers: .command)
            .help("Show or hide the sessions list (⌘B)")
            // Tabs keep their width; when they don't fit, the row scrolls sideways (trackpad swipe or
            // Shift+wheel) and follows the current tab.
            SidewaysScroll(selected: model.selectedTabId) { report in
                HStack(spacing: 0) {
                    ForEach(Array(model.tabs.enumerated()), id: \.element.id) { index, tab in
                        // Drag a tab sideways to move it; the others make room as you go.
                        TabItem(tab: tab, index: index)
                            .fixedSize()
                            .background(GeometryReader { geo in
                                Color.clear.preference(key: TabFrames.self, value: [tab.id: geo.frame(in: .named("tabs"))])
                            })
                            .onDrag { dragging = tab.id; return NSItemProvider(object: tab.id.uuidString as NSString) }
                            .onDrop(of: [.text], delegate: TabDrop(target: tab.id, dragging: $dragging, model: model))
                    }
                }
                .frame(height: 36)
                .coordinateSpace(name: "tabs")
                .onPreferenceChange(TabFrames.self, perform: report)
                .environmentObject(model)
            }
            .frame(maxWidth: .infinity, maxHeight: 36)
            if let tab = model.selectedTab {
                ShellToggle(tab: tab)
            }
            Button { model.showRightColumn.toggle() } label: {
                Image(systemName: "sidebar.right").font(.system(size: 13))
                    .foregroundStyle(model.showRightColumn ? UI.text : UI.dim)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("b", modifiers: [.command, .option])
            .help("Show or hide the right column (⌥⌘B)")
        }
        .frame(height: 36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(UI.tabBar)
        .overlay(alignment: .bottom) { Rectangle().fill(UI.border).frame(height: 1) }
    }
}

struct ShellToggle: View {
    @EnvironmentObject var model: DeskModel
    @ObservedObject var tab: SessionTab
    var body: some View {
        Button {
            model.toggleTerminalPanel(tab)
        } label: {
            Image(systemName: "terminal").font(.system(size: 13))
                .foregroundStyle(tab.showShell && model.showRightColumn ? UI.accent : UI.dim)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("t", modifiers: .command)
        .help("Open or close the terminal panel (⌘T); the terminal keeps running")
    }
}

/// Working: a spinning ring. Waiting for you: a solid orange dot. Idle: a hollow gray dot.
/// The turn is over, but a background job the session started is still running.
struct JobMark: View {
    var yourTurn = false
    var body: some View {
        // Same size as the working spinner, so the tab's mark doesn't jump in size between states.
        Image(systemName: "clock").font(.system(size: 11, weight: yourTurn ? .semibold : .medium))
            .foregroundStyle(yourTurn ? UI.accent : UI.dim)
            .frame(width: 12, height: 12)
            .help(yourTurn ? "Finished — waiting for you; a background job is still running" : "A background job is running")
    }
}

struct TabStatus: View {
    @EnvironmentObject var model: DeskModel
    let sessionId: String

    var body: some View {
        // One mark per tab: the clock stands in for the dot while a job is running.
        Group {
            switch model.mark(sessionId) ?? .idle {
            case .working:
                Spinner().help("Working")
            case .asking:
                Image(systemName: "hand.raised.fill").font(.system(size: 13)).foregroundStyle(UI.accent)
                    .frame(width: 14, height: 14)
                    .help("Asking for your permission")
            case .job(let yourTurn):
                JobMark(yourTurn: yourTurn)
            case .yourTurn:
                Circle().fill(UI.accent).frame(width: 7, height: 7)
                    .help("Finished — waiting for you")
            case .idle:
                Circle().stroke(UI.dim, lineWidth: 1).frame(width: 7, height: 7)
                    .help("Idle")
            }
        }
        .frame(width: 12, height: 12)
    }
}

/// An orange ring with a gap, turning: easy to spot on a dark tab.
/// A spark (rays of uneven length, like Claude's thinking mark) whose rays light up in turn, with a short
/// fading trail. Driven by the clock, not a repeat-forever animation: that one also repeats any move of the
/// mark (a tab growing a tag as it appears), so it slid left and right forever.
struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let lit = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 8
            ZStack {
                ForEach(0..<8, id: \.self) { i in
                    let behind = (lit - Double(i) + 8).truncatingRemainder(dividingBy: 8)   // 0…8 rays behind the lit one
                    SparkRay(index: i)
                        // The lit ray stands out in a lighter orange; the rest dim as before.
                        .stroke(behind < 1 ? Color(red: 1, green: 0.72, blue: 0.55)
                                           : UI.accent.opacity(max(0.4, 1 - (behind - 1) * 0.25)),
                                style: StrokeStyle(lineWidth: behind < 1 ? 2.2 : 1.8, lineCap: .round))
                }
            }
            .frame(width: 12, height: 12)
        }
        .frame(width: 12, height: 12)
    }
}

/// One ray of the spark: eight from the centre, long and short in turn.
struct SparkRay: Shape {
    let index: Int
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY), radius = min(rect.width, rect.height) / 2
        let angle = Double(index) * .pi / 4 - .pi / 2   // the first ray points up
        let length = radius * (index.isMultiple(of: 2) ? 1 : 0.62)
        var path = Path()
        path.move(to: CGPoint(x: center.x + cos(angle) * radius * 0.18, y: center.y + sin(angle) * radius * 0.18))
        path.addLine(to: CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length))
        return path
    }
}

/// Moves the dragged pin into the place of the pin it's over; the order is saved.
struct PinDrop: DropDelegate {
    let target: String
    let model: DeskModel

    func dropEntered(info: DropInfo) {
        guard let dragging = model.dragging, dragging != target else { return }
        withAnimation(.easeOut(duration: 0.15)) { model.movePin(dragging, to: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        model.dragging = nil
        return true
    }
}

/// A project row as a drop target: a session dropped on it joins the project; a pin dragged
/// over a pinned project swaps places with it, as on any other pinned row.
struct ProjectDrop: DropDelegate {
    let name: String
    let model: DeskModel
    @Binding var targeted: Bool

    private var takesSession: Bool {
        guard let key = model.dragging, key.hasPrefix("session:") else { return false }
        let id = String(key.dropFirst("session:".count))
        return !model.state.meta(id).pinned && model.state.project(of: id) != name
    }

    func dropEntered(info: DropInfo) {
        targeted = takesSession
        let key = DeskModel.Pin.project(name).key
        if let dragging = model.dragging, dragging != key, model.state.projects[name]?.pinned == true {
            withAnimation(.easeOut(duration: 0.15)) { model.movePin(dragging, to: key) }
        }
    }

    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: takesSession ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        defer { targeted = false; model.dragging = nil }
        guard let key = model.dragging else { return false }
        _ = model.drop(key, onProject: name)
        return true
    }
}

/// Moves the dragged tab into the place of the tab it's over. The order is saved with the workspace.
struct TabDrop: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let model: DeskModel

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target,
              let from = model.tabs.firstIndex(where: { $0.id == dragging }),
              let to = model.tabs.firstIndex(where: { $0.id == target }) else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            model.tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// The tab's ×: a 20-point target with a hover background, not just the glyph.
struct CloseButton: View {
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(hover ? UI.selected : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(hover ? UI.text : UI.dim)
        .onHover { hover = $0 }
        .help("Close tab")
    }
}

struct TabItem: View {
    @EnvironmentObject var model: DeskModel
    @ObservedObject var tab: SessionTab
    let index: Int

    var body: some View {
        let selected = model.selectedTabId == tab.id
        HStack(spacing: 8) {
            TabStatus(sessionId: tab.sessionId)
            Text(tab.title.count > 28 ? tab.title.prefix(27) + "…" : tab.title).lineLimit(1)
            if let tree = model.worktrees[tab.sessionId] {
                Text("worktree").font(.system(size: 10, weight: .medium)).foregroundStyle(.orange)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.orange.opacity(0.18)))
                    .help("Working in worktree \(tree), so it can't reach other repos. Ask it to run ExitWorktree.")
            }
            if let folder = model.movedTo[tab.sessionId] {
                Text(folder.count > 22 ? folder.prefix(21) + "…" : folder).font(.system(size: 10, weight: .medium))
                    .foregroundStyle(UI.dim)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(UI.dim.opacity(0.18)))
                    .help("Working in \(folder) now, not the folder the tab started in")
            }
            if let percent = model.contextPercent[tab.sessionId] {
                let color = percent > 80 ? Color.red : percent > 60 ? .orange : UI.dim
                Text("\(percent)%").font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(color)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.18)))
                    .help("Context used: \(percent)%")
            }
            CloseButton { model.closeAsking(tab) }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(selected ? Color(nsColor: Theme.background) : .clear)
        .overlay(alignment: .top) { Rectangle().fill(selected ? UI.accent : .clear).frame(height: 2) }
        .overlay(alignment: .trailing) { Rectangle().fill(UI.border).frame(width: 1) }
        .foregroundStyle(selected ? UI.text : UI.dim)
        .contentShape(Rectangle())
        .onTapGesture { model.select(tab) }
        .contextMenu {
            Button("Open beside") { model.openBeside(tab) }.disabled(selected)
            Button("Reload") { model.reload(tab) }.disabled(tab.ended)
            if let split = model.split, [split.left, split.right].contains(tab.id) {
                Button("Close split") { model.split = nil }
            }
        }
        .background {
            // ⌘1…⌘9 switch tabs
            if index < 9 {
                Button("") { model.select(tab) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .opacity(0)
            }
        }
    }
}

struct EmptyState: View {
    @EnvironmentObject var model: DeskModel
    var body: some View {
        VStack(spacing: 10) {
            Text("No session open").foregroundStyle(UI.dim)
            Button("New session") { model.newSession() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RightPanel: View {
    @EnvironmentObject var model: DeskModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let tab = model.selectedTab {
                PanelSection("Environment") {
                    PanelLine(icon: "folder", text: (tab.cwd as NSString).lastPathComponent)
                        .help(tab.cwd)
                    if let branch = model.branch, !branch.isEmpty {
                        PanelLine(icon: "arrow.triangle.branch", text: branch)
                    }
                }
                PanelSection("Model") {
                    if let id = model.details?.model {
                        PanelLine(icon: "sparkle", text: ModelName.display(id)).help(id)
                    } else {
                        Text("Not started yet").foregroundStyle(UI.dim)
                    }
                }
                if let tokens = model.details?.contextTokens, let id = model.details?.model {
                    PanelSection("Context") { ContextMeter(used: tokens, window: ModelName.window(id)) }
                }
                if let details = model.details, details.model != nil {
                    PanelSection("Usage") {
                        PanelLine(icon: "dollarsign.circle",
                                  text: "≈ " + Usage.dollars(details.cost) + " at API prices"
                                      + (details.unpricedModels ? " (some models unpriced)" : ""))
                            .help("What these tokens would cost at Anthropic's public API prices. Nothing is billed per token on a subscription.")
                        PanelLine(icon: "clock", text: Usage.duration(details.workingSeconds) + " working")
                            .help("Time while messages kept coming; gaps over 5 minutes are left out.")
                        if let id = model.selectedTab?.sessionId, let bytes = model.memory[id] {
                            PanelLine(icon: "memorychip", text: Usage.bytes(bytes) + " in memory")
                                .help("This session's process plus what it started (tools, MCP servers), as Activity Monitor counts it.")
                        }
                    }
                }
                let artifacts = model.details?.artifacts ?? []
                if !artifacts.isEmpty {
                    PanelSection("Artifacts") {
                        ForEach(artifacts.reversed(), id: \.self) { page in
                            Button { NSWorkspace.shared.open(URL(string: page.url)!) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "sparkles.rectangle.stack").foregroundStyle(UI.dim).frame(width: 16)
                                    Text(page.title).lineLimit(1)
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(UI.dim)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(page.url)
                            .contextMenu {
                                Button("Open in browser") { NSWorkspace.shared.open(URL(string: page.url)!) }
                                Button("Copy link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(page.url, forType: .string)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Open a session to see its details").foregroundStyle(UI.dim)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .scrollIn()
        .background(UI.panel)
    }
}

/// "claude-opus-5-5" → "Claude Opus 5.5"; context window per model (1M from the 4.6 family on).
enum ModelName {
    static func parts(_ id: String) -> (family: String, version: [Int])? {
        let words = id.replacingOccurrences(of: "[1m]", with: "").split(separator: "-")
        guard words.count >= 2, words[0] == "claude" else { return nil }
        let version = words.dropFirst(2).prefix(2).compactMap { Int($0) }.filter { $0 < 100 }  // drop date suffixes
        return (String(words[1]), version)
    }

    static func display(_ id: String) -> String {
        guard let p = parts(id) else { return id }
        return "Claude \(p.family.capitalized) " + p.version.map(String.init).joined(separator: ".")
    }

    static func window(_ id: String) -> Int {
        guard let p = parts(id), let major = p.version.first else { return 1_000_000 }
        let minor = p.version.count > 1 ? p.version[1] : 0
        return (major, minor) >= (4, 6) || id.contains("[1m]") ? 1_000_000 : 200_000
    }
}

struct ContextMeter: View {
    let used: Int
    let window: Int

    private var share: Double { min(Double(used) / Double(window), 1) }
    private var color: Color { share > 0.8 ? .red : share > 0.6 ? .orange : UI.accent }

    private func short(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? String(format: "%gM", Double(tokens) / 1_000_000) : "\(tokens / 1000)k"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(UI.border)
                    Capsule().fill(color).frame(width: max(4, geo.size.width * share))
                }
            }
            .frame(height: 6)
            HStack {
                Text("\(short(used)) of \(short(window)) used")
                Spacer()
                Text("\(Int((share * 100).rounded()))%").foregroundStyle(UI.dim)
            }
            .font(.system(size: 12))
        }
        .help("Tokens in the conversation the model reads each turn")
    }
}

enum Usage {
    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    static func dollars(_ value: Double) -> String {
        value < 0.01 ? "<$0.01" : String(format: value < 100 ? "$%.2f" : "$%.0f", value)
    }
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "<1 min" }
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(UI.dim)
            content
        }
    }
}

struct PanelLine: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(UI.dim).frame(width: 16)
            Text(text).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// "Archived" next to a session's name in search and ⌘P.
struct ArchivedTag: View {
    var body: some View {
        Text("Archived").font(.system(size: 10)).foregroundStyle(UI.dim)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(Capsule().stroke(UI.dim.opacity(0.6)))
    }
}

struct TabFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// A row that scrolls sideways only. SwiftUI's ScrollView here sits right under the title bar and padded
/// its content by the bar's height (28 pt), so the tabs could be dragged up and down; a plain AppKit
/// scroll view with a hosting view of exactly the tabs' size has nothing to scroll vertically.
struct SidewaysScroll<Content: View>: NSViewRepresentable {
    let selected: UUID?
    @ViewBuilder let content: (@escaping ([UUID: CGRect]) -> Void) -> Content

    final class Coordinator {
        var frames: [UUID: CGRect] = [:]
        var shown: UUID?
        weak var scrollView: NSScrollView?
        func reveal(_ id: UUID?) {
            guard let id, let frame = frames[id], let doc = scrollView?.documentView else { return }
            doc.scrollToVisible(frame)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        let host = NSHostingView(rootView: content(report(context.coordinator)))
        host.safeAreaRegions = []
        scroll.documentView = host
        context.coordinator.scrollView = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let host = scroll.documentView as? NSHostingView<Content> else { return }
        host.rootView = content(report(context.coordinator))
        let size = host.fittingSize
        host.frame = NSRect(x: 0, y: 0, width: max(size.width, 1), height: 36)
        if context.coordinator.shown != selected {
            context.coordinator.shown = selected
            DispatchQueue.main.async { context.coordinator.reveal(selected) }
        }
    }

    private func report(_ coordinator: Coordinator) -> ([UUID: CGRect]) -> Void {
        { frames in coordinator.frames = frames }
    }
}


/// One row pinned to the bottom of the sidebar: Background and Archived, each showing its list in place.
struct SidebarFooter: View {
    @EnvironmentObject var model: DeskModel

    var body: some View {
        let background = model.automatedSessions.count, archived = model.archivedSessions.count
        let stale = model.staleRecents.count
        if background > 0 || archived > 0 || stale > 0 {
            VStack(spacing: 0) {
                Rectangle().fill(UI.border).frame(height: 1).padding(.horizontal, 4)
                HStack(spacing: 2) {
                    if background > 0 { item(.background, "Background", background, "hourglass") }
                    if archived > 0 || stale > 0 { item(.archived, "Archived", archived, "archivebox") }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
            .background(UI.sidebar)
        }
    }

    private func item(_ list: DeskModel.SideList, _ name: String, _ count: Int, _ icon: String) -> some View {
        let on = model.sideList == list
        return Button { model.sideList = on ? nil : list } label: {
            Label("\(name) \(count)", systemImage: icon)
                .font(.system(size: 12))
                .foregroundStyle(on ? UI.text : UI.dim)
        }
        .buttonStyle(RowButton())
        .fixedSize()
    }
}

/// Background or Archived sessions, shown in place of the usual sidebar sections.
struct SideListView: View {
    @EnvironmentObject var model: DeskModel
    let list: DeskModel.SideList

    var body: some View {
        let sessions = list == .background ? model.automatedSessions : model.archivedSessions
        let stale = model.staleRecents.count
        VStack(alignment: .leading, spacing: 1) {
            Button { model.sideList = nil } label: {
                Label(list == .background ? "Background sessions" : "Archived", systemImage: "chevron.left")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RowButton())
            .help("Back to all sessions")
            Text(list == .background ? "Started by scripts. They don't notify; open one to see it under Live."
                                     : "Hidden from Recents. Opening one brings it back.")
                .font(.system(size: 11)).foregroundStyle(UI.dim).padding(.horizontal, 8).padding(.bottom, 4)
            let idle = sessions.filter { model.idleRuns.contains($0.id) }.count
            if list == .background && idle > 0 {
                Button { model.clearIdleRuns() } label: {
                    Label("Delete \(idle) that did nothing", systemImage: "trash")
                        .foregroundStyle(UI.dim).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButton())
                .help("Stopped without running a single tool: test messages and the like. Asks first.")
            }
            if list == .archived && stale > 0 {
                Button { model.archiveStale() } label: {
                    Label("Archive older than 30 days (\(stale))", systemImage: "archivebox")
                        .foregroundStyle(UI.dim).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(RowButton())
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if sessions.isEmpty {
                            Text("Nothing here").font(.system(size: 12)).foregroundStyle(UI.dim).padding(8)
                        }
                        ForEach(sessions) { session in
                            SessionRow(session: session, depth: 0, note: list == .background ? model.backgroundNote(session) : nil)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .onChange(of: model.listPick) { if let id = model.listPick { scroll.scrollTo(id) } }
            }
        }
    }
}
