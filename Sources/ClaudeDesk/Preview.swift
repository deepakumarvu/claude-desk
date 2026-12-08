// Preview of a file the session changed: Markdown formatted, HTML live, images and PDFs as they are,
// other text in a monospace font. Reloads when the file changes.
import SwiftUI
import WebKit

struct PreviewColumn: View {
    @EnvironmentObject var model: DeskModel
    let path: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(UI.dim)
                Text((path as NSString).lastPathComponent).lineLimit(1).help(path)
                Spacer()
                Picker("", selection: $model.previewDiff) {
                    Text("File").tag(false)
                    Text("Changes").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Changes: what differs from the last git commit")
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain).foregroundStyle(UI.dim).help("Open in its app")
                Button { model.previewPath = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(UI.dim).help("Back to the session")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(UI.tabBar)
            .overlay(alignment: .bottom) { Rectangle().fill(UI.border).frame(height: 1) }
            WebPreview(path: path, diff: model.previewDiff) { model.previewPath = $0 }
        }
    }
}

struct WebPreview: NSViewRepresentable {
    let path: String
    let diff: Bool
    let openFile: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(openFile: openFile) }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")   // no white flash on the dark background
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.show(path, diff: diff)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var view: WKWebView?
        let openFile: (String) -> Void
        private var path = ""
        private var diff = false

        init(openFile: @escaping (String) -> Void) { self.openFile = openFile }

        /// A clicked link to a local file opens it here, as a preview; web links open in the browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard action.navigationType == .linkActivated, let url = action.request.url else {
                decisionHandler(.allow)
                return
            }
            if url.isFileURL {
                let samePage = url.path == path || url.path == URL(fileURLWithPath: path).deletingLastPathComponent().path
                if samePage, url.fragment != nil { decisionHandler(.allow); return }   // #heading on this page
                if FileManager.default.fileExists(atPath: url.path) { openFile(url.path) }
            } else {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
        private var modified: Date?
        private var timer: Timer?

        func show(_ newPath: String, diff newDiff: Bool) {
            guard newPath != path || newDiff != diff else { return }
            path = newPath
            diff = newDiff
            load()
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.reloadIfChanged() }
        }

        deinit { timer?.invalidate() }

        private func reloadIfChanged() {
            let current = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
            if current != modified { load() }
        }

        private func load() {
            guard let view else { return }
            let url = URL(fileURLWithPath: path)
            modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
            let folder = url.deletingLastPathComponent()
            if diff {
                let page = Diff.html(path)
                view.loadHTMLString(Page.wrap(page), baseURL: folder)
                return
            }
            switch url.pathExtension.lowercased() {
            case "html", "htm", "pdf", "png", "jpg", "jpeg", "gif", "svg", "webp":
                view.loadFileURL(url, allowingReadAccessTo: folder)
            case "md", "markdown":
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                view.loadHTMLString(Page.wrap(Markdown.html(text)), baseURL: folder)
            default:
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "(can't show this file as text)"
                view.loadHTMLString(Page.wrap("<pre>\(Markdown.escape(text))</pre>"), baseURL: folder)
            }
        }
    }
}

/// A file's changes since the last git commit, as colored lines.
enum Diff {
    static func html(_ path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        guard git(["rev-parse", "--is-inside-work-tree"], in: folder).hasPrefix("true") else {
            return note("Not in a git repository, so there are no changes to show.")
        }
        let diff = git(["diff", "--no-color", "--no-ext-diff", "HEAD", "--", path], in: folder)
        if diff.isEmpty {
            let tracked = !git(["ls-files", "--", path], in: folder).isEmpty
            guard !tracked else { return note("No changes since the last commit.") }
            // Not in git yet: the whole file is new.
            let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            return note("New file, not in git yet.") + lines(text.components(separatedBy: "\n").map { "+" + $0 })
        }
        return lines(diff.components(separatedBy: "\n"))
    }

    /// git directly, not through a login shell: this runs on every reload of the preview.
    private static func git(_ args: [String], in folder: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func lines(_ lines: [String]) -> String {
        let header = ["diff --git", "index ", "--- ", "+++ ", "new file mode", "deleted file mode", "similarity", "rename "]
        let rows = lines.filter { line in !header.contains { line.hasPrefix($0) } }.map { line -> String in
            let kind = line.hasPrefix("@@") ? "hunk" : line.hasPrefix("+") ? "add" : line.hasPrefix("-") ? "del" : "same"
            return "<div class=\"\(kind)\">\(Markdown.escape(line.isEmpty ? " " : line))</div>"
        }
        return """
        <style>
        .diff { font: 12.5px "MesloLGS NF", Menlo, monospace; white-space: pre-wrap; }
        .diff div { padding: 0 8px; }
        .add { background: rgba(80, 160, 90, 0.22); }
        .del { background: rgba(200, 80, 70, 0.22); }
        .hunk { color: #9c9a92; margin-top: 10px; }
        </style>
        <div class="diff">\(rows.joined())</div>
        """
    }

    private static func note(_ text: String) -> String { "<p style=\"color:#9c9a92\">\(text)</p>" }
}

enum Page {
    static func wrap(_ body: String) -> String {
        """
        <html><head><meta charset="utf-8"><style>
        body { background: #262624; color: #faf9f5; font: 14px -apple-system, sans-serif; line-height: 1.55;
               padding: 8px 22px 40px; }
        a { color: #d97757; }
        h1, h2, h3, h4 { font-weight: 600; margin: 1.2em 0 0.4em; }
        h1 { font-size: 1.6em; } h2 { font-size: 1.3em; } h3 { font-size: 1.1em; }
        code, pre { font: 12.5px "MesloLGS NF", Menlo, monospace; }
        code { background: #3a3936; padding: 1px 4px; border-radius: 4px; }
        pre { background: #1f1e1d; padding: 12px; border-radius: 6px; overflow-x: auto; white-space: pre-wrap; }
        pre code { background: none; padding: 0; }
        table { border-collapse: collapse; margin: 0.6em 0; }
        td, th { border: 1px solid #3a3936; padding: 4px 10px; text-align: left; }
        th { background: #1f1e1d; }
        blockquote { border-left: 3px solid #3a3936; margin: 0; padding-left: 12px; color: #9c9a92; }
        hr { border: none; border-top: 1px solid #3a3936; }
        </style></head><body>\(body)</body></html>
        """
    }
}

/// Small Markdown → HTML: headings, lists, code blocks, tables, quotes, rules, bold, italic, code, links.
enum Markdown {
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func inline(_ text: String) -> String {
        var s = escape(text)
        let rules: [(String, String)] = [
            (#"`([^`]+)`"#, "<code>$1</code>"),
            (#"\*\*([^*]+)\*\*"#, "<b>$1</b>"),
            (#"(?<![\w*])\*([^*\n]+)\*(?![\w*])"#, "<i>$1</i>"),
            (#"\[([^\]]+)\]\(([^)\s]+)\)"#, "<a href=\"$2\">$1</a>"),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return s
    }

    static func html(_ markdown: String) -> String {
        var out: [String] = []
        var lines = markdown.components(separatedBy: "\n")[...]
        var list: String?   // "ul" or "ol" while inside a list
        var previousBlank = true
        func closeList() { if let tag = list { out.append("</\(tag)>"); list = nil } }
        /// A plain line right after a paragraph or list item continues it.
        func continueLast(_ text: String) -> Bool {
            guard !previousBlank, let last = out.last else { return false }
            for end in ["</p>", "</li>"] where last.hasSuffix(end) {
                out[out.count - 1] = String(last.dropLast(end.count)) + " " + inline(text) + end
                return true
            }
            return false
        }

        while let line = lines.first {
            lines = lines.dropFirst()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            defer { previousBlank = trimmed.isEmpty }
            if trimmed.hasPrefix("```") {
                closeList()
                var code: [String] = []
                while let next = lines.first, !next.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(next)
                    lines = lines.dropFirst()
                }
                lines = lines.dropFirst()
                out.append("<pre><code>\(escape(code.joined(separator: "\n")))</code></pre>")
            } else if trimmed.hasPrefix("|") {
                closeList()
                var rows = [trimmed]
                while let next = lines.first?.trimmingCharacters(in: .whitespaces), next.hasPrefix("|") {
                    rows.append(next)
                    lines = lines.dropFirst()
                }
                out.append(table(rows))
            } else if let level = trimmed.prefix(while: { $0 == "#" }).count as Int?, (1...6).contains(level),
                      trimmed.dropFirst(level).hasPrefix(" ") {
                closeList()
                out.append("<h\(level)>\(inline(String(trimmed.dropFirst(level + 1))))</h\(level)>")
            } else if trimmed.range(of: #"^[-*+] "#, options: .regularExpression) != nil {
                if list != "ul" { closeList(); out.append("<ul>"); list = "ul" }
                out.append("<li>\(inline(String(trimmed.dropFirst(2))))</li>")
            } else if let match = trimmed.range(of: #"^\d+[.)] "#, options: .regularExpression) {
                if list != "ol" { closeList(); out.append("<ol>"); list = "ol" }
                out.append("<li>\(inline(String(trimmed[match.upperBound...])))</li>")
            } else if trimmed.hasPrefix(">") {
                closeList()
                out.append("<blockquote>\(inline(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))</blockquote>")
            } else if trimmed == "---" || trimmed == "***" {
                closeList()
                out.append("<hr>")
            } else if trimmed.isEmpty {
                if lines.first.map({ $0.hasPrefix(" ") || $0.hasPrefix("\t") }) != true { closeList() }
            } else if continueLast(trimmed) {
                continue
            } else {
                closeList()
                out.append("<p>\(inline(trimmed))</p>")
            }
        }
        closeList()
        return out.joined(separator: "\n")
    }

    private static func table(_ rows: [String]) -> String {
        func cells(_ row: String) -> [String] {
            row.trimmingCharacters(in: CharacterSet(charactersIn: "| ")).components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let isRule = { (row: String) in row.range(of: #"^[|\s:-]+$"#, options: .regularExpression) != nil }
        var html = "<table>"
        for (index, row) in rows.enumerated() where !isRule(row) {
            let tag = index == 0 && rows.count > 1 && isRule(rows[1]) ? "th" : "td"
            html += "<tr>" + cells(row).map { "<\(tag)>\(inline($0))</\(tag)>" }.joined() + "</tr>"
        }
        return html + "</table>"
    }
}
