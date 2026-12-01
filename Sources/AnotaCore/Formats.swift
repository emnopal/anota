import Foundation
import Markdown
import JavaScriptCore
import TOMLKit
import Yams

// MARK: YAML

public enum YAML {
    /// First document only. ponytail: no source ranges (Mark has line/col only), so tree is view-only.
    public static func parse(_ text: String) throws -> Node {
        do {
            guard let root = try Yams.compose(yaml: text) else { return Node(value: .null) }
            return node(root, key: nil)
        } catch let YamlError.scanner(_, problem, mark, _), let YamlError.parser(_, problem, mark, _) {
            throw ParseError(message: problem, line: mark.line, column: mark.column)
        } catch {
            throw ParseError(message: "\(error)", line: 1, column: 1)
        }
    }

    private static func node(_ n: Yams.Node, key: String?) -> Node {
        switch n {
        case .mapping(let m):
            return Node(key: key, value: .object, children: m.map { k, v in node(v, key: k.string ?? "\(k)") })
        case .sequence(let s):
            return Node(key: key, value: .array, children: s.map { node($0, key: nil) })
        case .scalar(let s):
            if n.null != nil, s.style == .plain { return Node(key: key, value: .null) }
            if let b = n.bool, s.style == .plain { return Node(key: key, value: .bool(b)) }
            if (n.int != nil || n.float != nil), s.style == .plain { return Node(key: key, value: .number(s.string)) }
            return Node(key: key, value: .string(s.string))
        default:
            return Node(key: key, value: .string("\(n)"))
        }
    }
}

// MARK: TOML

public enum TOML {
    /// ponytail: goes through toml++'s JSON output, so keys come back sorted, not in file order.
    public static func parse(_ text: String) throws -> Node {
        do {
            return try JSON.parse(TOMLTable(string: text).convert(to: .json))
        } catch let e as TOMLParseError {
            throw ParseError(message: e.description, line: e.source.begin.line, column: e.source.begin.column)
        }
    }
}

// MARK: Markdown

public enum MarkdownHTML {
    /// Full HTML page (GitHub-like styling, theme-aware) for the preview web view.
    public static func page(_ markdown: String, theme: String = "System", title: String = "Markdown Preview") -> String {
        let mode = theme.lowercased()
        let scheme = ["dark", "midnight"].contains(mode) ? "dark" : ["light", "solarized"].contains(mode) ? "light" : "light dark"
        return """
        <!doctype html><html lang="en" data-theme="\(SafeMarkdown.escape(mode))"><head><meta charset="utf-8"><title>\(SafeMarkdown.escape(title))</title>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src file: data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="color-scheme" content="\(scheme)"><style>\(css)</style></head>
        <body><main><article>\(SafeMarkdown.render(Document(parsing: markdown)))</article></main></body></html>
        """
    }

    public static let highlightingScript: String = {
        guard let url = Bundle.module.url(forResource: "highlight.min", withExtension: "js", subdirectory: "Resources") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }()

    fileprivate static let highlighterLock = NSLock()
    nonisolated(unsafe) fileprivate static var sharedContext: JSContext?
    fileprivate static func highlight(code: String, language: String) -> String? {
        highlighterLock.lock()
        defer { highlighterLock.unlock() }
        if sharedContext == nil {
            let ctx = JSContext()
            ctx?.evaluateScript(highlightingScript)
            ctx?.evaluateScript("function colorCode(code, language) { try { return language && hljs.getLanguage(language) ? hljs.highlight(code, {language:language, ignoreIllegals:true}).value : hljs.highlightAuto(code).value; } catch (_) { return null; } }")
            sharedContext = ctx
        }
        let result = sharedContext?.objectForKeyedSubscript("colorCode")?.call(withArguments: [code, language])
        return result?.isString == true ? result?.toString() : nil
    }

    static let css = """
    :root { --bg:transparent; --fg:#1f2328; --muted:#57606a; --border:#d1d9e0; --code:#f6f8fa; --link:#0960c6; --kw:#ad1457; --str:#b3261e; --num:#6e35b8; --fn:#005d7a; }
    @media (prefers-color-scheme: dark) {
      :root:not([data-theme="light"]):not([data-theme="solarized"]) { --fg:#e6edf3; --muted:#9198a1; --border:#3d444d; --code:#1c2128; --link:#6cb6ff; --kw:#ff7597; --str:#ff8066; --num:#c695ff; --fn:#5cd3f8; }
    }
    :root[data-theme="dark"] { --bg:#1e1e1e; --fg:#e6edf3; --muted:#9198a1; --border:#3d444d; --code:#1c2128; --link:#6cb6ff; --kw:#ff7597; --str:#ff8066; --num:#c695ff; --fn:#5cd3f8; }
    :root[data-theme="midnight"] { --bg:#121726; --fg:#e6edf3; --muted:#9198a1; --border:#2b3550; --code:#182034; --link:#6cb6ff; --kw:#ff7597; --str:#ff8066; --num:#c695ff; --fn:#5cd3f8; }
    :root[data-theme="light"] { --bg:#ffffff; }
    :root[data-theme="solarized"] { --bg:#fcf5e3; --code:#f2ebd9; --border:#dfd6c1; }
    html { background: var(--bg); }
    body { font: 15px/1.6 -apple-system, BlinkMacSystemFont, sans-serif; color: var(--fg); background: var(--bg); margin: 0; padding: 20px 28px; }
    article { max-width: 780px; margin: 0 auto; }
    article > :first-child { margin-top: 0; }
    h1, h2 { border-bottom: 1px solid var(--border); padding-bottom: .3em; }
    h1, h2, h3, h4 { margin: 1.4em 0 .6em; line-height: 1.25; font-weight: 600; }
    a { color: var(--link); text-decoration: none; } a:hover { text-decoration: underline; }
    code, pre { font: 13px ui-monospace, "SF Mono", Menlo, monospace; background: var(--code); border-radius: 6px; }
    code { padding: .15em .35em; } pre { padding: 14px 16px; overflow: auto; } pre code { padding: 0; background: none; }
    blockquote { margin: 0; padding: 0 1em; color: var(--muted); border-left: 3px solid var(--border); }
    table { border-collapse: collapse; } th, td { border: 1px solid var(--border); padding: 6px 12px; }
    tr:nth-child(2n) { background: var(--code); }
    img { max-width: 100%; } hr { border: 0; border-top: 1px solid var(--border); margin: 2em 0; }
    .hljs-keyword, .hljs-selector-tag, .hljs-literal { color: var(--kw); }
    .hljs-string, .hljs-regexp { color: var(--str); }
    .hljs-number, .hljs-built_in, .hljs-type { color: var(--num); }
    .hljs-title, .hljs-attr { color: var(--fn); }
    .hljs-comment { color: var(--muted); font-style: italic; }
    @media print { body { padding: 0; } pre { white-space: pre-wrap; overflow-wrap: anywhere; } }
    ul:has(> li > input[type=checkbox]) { padding-left: 1.4em; }
    li:has(> input[type=checkbox]) { list-style: none; }
    li > input[type=checkbox] { margin-right: .45em; }
    li > input[type=checkbox] + p { display: inline; }
    """
}

private struct SafeMarkdown: MarkupWalker {
    var html = ""
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    static func render(_ markup: Markup) -> String { var w = Self(); w.visit(markup); return w.html }
    mutating func defaultVisit(_ markup: Markup) {
        let tag: String?
        switch markup {
        case let h as Heading: tag = "h\(h.level)"
        case is Paragraph: tag = "p"
        case is Strong: tag = "strong"
        case is Emphasis: tag = "em"
        case is Strikethrough: tag = "del"
        case is BlockQuote: tag = "blockquote"
        case is OrderedList: tag = "ol"
        case is UnorderedList: tag = "ul"
        case is ListItem: tag = "li"
        case is Table: tag = "table"
        case is Table.Head: tag = "thead"
        case is Table.Body: tag = "tbody"
        case is Table.Row: tag = "tr"
        case is Table.Cell: tag = "td"
        default: tag = nil
        }
        if let tag { html += "<\(tag)>" }
        if let item = markup as? ListItem, let checkbox = item.checkbox {
            html += "<input type=\"checkbox\" disabled" + (checkbox == .checked ? " checked" : "") + ">"
        }
        descendInto(markup)
        if let tag { html += "</\(tag)>" }
    }
    mutating func visitText(_ text: Text) { html += Self.escape(text.string) }
    mutating func visitCodeBlock(_ code: CodeBlock) {
        let language = code.language?.split(separator: " ").first.map(String.init) ?? ""
        // Bound expensive auto-detection for large pasted logs; reuse cached JSContext across renders.
        let highlighted = code.code.utf8.count < 200_000 ? MarkdownHTML.highlight(code: code.code, language: language) : nil
        let content = highlighted ?? Self.escape(code.code)
        html += "<pre><code class=\"hljs language-" + Self.escape(language) + "\">" + content + "</code></pre>"
    }
    mutating func visitInlineCode(_ code: InlineCode) { html += "<code>" + Self.escape(code.code) + "</code>" }
    mutating func visitHTMLBlock(_ block: HTMLBlock) { html += Self.escape(block.rawHTML) }
    mutating func visitInlineHTML(_ inline: InlineHTML) { html += Self.escape(inline.rawHTML) }
    mutating func visitSoftBreak(_ br: SoftBreak) { html += "\n" }
    mutating func visitLineBreak(_ br: LineBreak) { html += "<br>" }
    mutating func visitThematicBreak(_ br: ThematicBreak) { html += "<hr>" }
    mutating func visitLink(_ link: Link) {
        if let destination = link.destination, let scheme = URL(string: destination)?.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) {
            html += "<a href=\"" + Self.escape(destination) + "\">"; descendInto(link); html += "</a>"
        } else { descendInto(link) }
    }
    mutating func visitImage(_ image: Image) {
        guard let source = image.source, URL(string: source)?.scheme == nil, !source.hasPrefix("//") else { return }
        html += "<img src=\"" + Self.escape(source) + "\" alt=\"" + Self.escape(image.plainText) + "\">"
    }
}
