import Foundation

/// Languages the built-in editor highlights. Detection is by file name only (no content
/// sniffing), so opening a file never needs more than its name.
public enum SyntaxLanguage: String, Sendable, CaseIterable, Identifiable, Codable {
    case plain, html, php, xml, css, scss, javascript, typescript, json
    case python, ruby, shell, yaml, markdown, sql, ini, clike

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .plain: "Plain Text"
        case .html: "HTML"
        case .php: "PHP"
        case .xml: "XML"
        case .css: "CSS"
        case .scss: "SCSS / Less"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .json: "JSON"
        case .python: "Python"
        case .ruby: "Ruby"
        case .shell: "Shell"
        case .yaml: "YAML"
        case .markdown: "Markdown"
        case .sql: "SQL"
        case .ini: "Config (INI, .env, nginx)"
        case .clike: "C-like (C, Go, Swift, Java…)"
        }
    }

    /// Short badge for document tiles ("HTML", "CSS", "PHP").
    public var badge: String {
        switch self {
        case .plain: "TXT"
        case .javascript: "JS"
        case .typescript: "TS"
        case .markdown: "MD"
        case .python: "PY"
        case .ruby: "RB"
        case .shell: "SH"
        case .yaml: "YML"
        case .ini: "CONF"
        case .clike: "CODE"
        case .scss: "SCSS"
        default: rawValue.uppercased()
        }
    }

    /// Prefix for "Toggle Comment" (⌘/); nil where only block comments exist.
    public var lineComment: String? {
        switch self {
        case .javascript, .typescript, .clike, .scss, .php: "//"
        case .python, .ruby, .shell, .yaml, .ini: "#"
        case .sql: "--"
        case .plain, .html, .xml, .css, .json, .markdown: nil
        }
    }

    /// Lines ending with one of these get one more indent level on Return.
    var indentOpeners: Set<Character> {
        switch self {
        case .python, .yaml: ["{", "[", "(", ":"]
        case .plain, .markdown: []
        default: ["{", "[", "("]
        }
    }

    public static func detect(fileName: String) -> SyntaxLanguage {
        let lower = fileName.lowercased()
        if let byName = names[lower] { return byName }
        if lower.hasPrefix(".env") || lower.hasSuffix(".conf") { return .ini }
        let ext = (lower as NSString).pathExtension
        return extensions[ext] ?? .plain
    }

    private static let names: [String: SyntaxLanguage] = [
        "dockerfile": .shell, "makefile": .shell, ".bashrc": .shell, ".zshrc": .shell,
        ".profile": .shell, ".bash_profile": .shell, "gemfile": .ruby, "rakefile": .ruby,
        ".htaccess": .ini, ".gitignore": .ini, ".dockerignore": .ini, ".editorconfig": .ini,
        "caddyfile": .ini, "procfile": .ini, ".npmrc": .ini,
    ]

    private static let extensions: [String: SyntaxLanguage] = {
        var map: [String: SyntaxLanguage] = [:]
        func add(_ language: SyntaxLanguage, _ list: String) {
            for ext in list.split(separator: " ") { map[String(ext)] = language }
        }
        add(.html, "html htm xhtml shtml tpl twig vue svelte erb ejs hbs mustache njk liquid")
        add(.php, "php phtml php3 php4 php5 php7 php8 inc")
        add(.xml, "xml svg plist xsl xslt rss atom xib storyboard csproj")
        add(.css, "css")
        add(.scss, "scss sass less styl")
        add(.javascript, "js mjs cjs jsx")
        add(.typescript, "ts tsx mts cts")
        add(.json, "json jsonc json5 webmanifest map babelrc eslintrc prettierrc")
        add(.python, "py pyw pyi")
        add(.ruby, "rb rake gemspec ru")
        add(.shell, "sh bash zsh fish ksh command")
        add(.yaml, "yml yaml")
        add(.markdown, "md markdown mdown mkd")
        add(.sql, "sql")
        add(.ini, "ini cfg cnf toml env properties conf")
        add(.clike, "c h cc cpp cxx hpp hh m mm java kt kts go rs swift cs scala dart groovy")
        return map
    }()
}
