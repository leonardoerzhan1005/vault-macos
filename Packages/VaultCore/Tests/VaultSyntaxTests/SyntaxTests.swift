import Foundation
import Testing
@testable import VaultSyntax

struct SyntaxHighlightingTests {
    /// Kind shown at the first occurrence of `needle` (+ `shift` characters).
    func kind(of needle: String, in text: String, _ language: SyntaxLanguage, shift: Int = 0) -> SyntaxKind? {
        let tokens = SyntaxHighlighter.tokens(in: text, language: language)
        let location = (text as NSString).range(of: needle).location
        precondition(location != NSNotFound, "\(needle) not in sample")
        return SyntaxHighlighter.kind(at: location + shift, in: tokens)
    }

    @Test func everyGrammarCompilesAndHandlesEmptyAndHalfTypedText() {
        for language in SyntaxLanguage.allCases {
            _ = SyntaxHighlighter.tokens(in: "", language: language)
            _ = SyntaxHighlighter.tokens(in: "\"unterminated /* <div class=\"x {", language: language)
        }
    }

    @Test func detectsLanguagesFromFileNames() {
        #expect(SyntaxLanguage.detect(fileName: "index.HTML") == .html)
        #expect(SyntaxLanguage.detect(fileName: "wp-config.php") == .php)
        #expect(SyntaxLanguage.detect(fileName: "app.min.js") == .javascript)
        #expect(SyntaxLanguage.detect(fileName: ".env.production") == .ini)
        #expect(SyntaxLanguage.detect(fileName: "nginx.conf") == .ini)
        #expect(SyntaxLanguage.detect(fileName: "Dockerfile") == .shell)
        #expect(SyntaxLanguage.detect(fileName: "docker-compose.yml") == .yaml)
        #expect(SyntaxLanguage.detect(fileName: "photo.jpg") == .plain)
    }

    @Test func htmlWithEmbeddedCSSAndJavaScript() {
        let html = """
        <!-- header -->
        <div class="box" id='main'>Tom &amp; Jerry</div>
        <style>.box { color: #fff; margin: 0 4px; }</style>
        <script>const answer = 42; // done
        if (answer) { run("x") }</script>
        """
        #expect(kind(of: "header", in: html, .html) == .comment)
        #expect(kind(of: "<div", in: html, .html) == .tag)
        #expect(kind(of: "class", in: html, .html) == .attribute)
        #expect(kind(of: "\"box\"", in: html, .html) == .string)
        #expect(kind(of: "&amp;", in: html, .html) == .entity)
        #expect(kind(of: "Jerry", in: html, .html) == nil)
        #expect(kind(of: "color", in: html, .html) == .property)
        #expect(kind(of: "#fff", in: html, .html) == .number)
        #expect(kind(of: ".box", in: html, .html) == .type)
        #expect(kind(of: "const", in: html, .html) == .keyword)
        #expect(kind(of: "42", in: html, .html) == .number)
        #expect(kind(of: "// done", in: html, .html) == .comment)
        #expect(kind(of: "run", in: html, .html) == .function)
        #expect(kind(of: "</script>", in: html, .html) == .tag)
    }

    @Test func keywordsInsideStringsAndCommentsStayStrings() {
        let js = #"let s = "if return // not a comment"; /* const */ let n = 1"#
        #expect(kind(of: "if return", in: js, .javascript) == .string)
        #expect(kind(of: "// not", in: js, .javascript) == .string)
        #expect(kind(of: "const", in: js, .javascript) == .comment)
        #expect(kind(of: "let n", in: js, .javascript) == .keyword)
    }

    @Test func phpInsideHTML() {
        let php = """
        <h1><?php echo $title; ?></h1>
        <?php
        function greet($name) { return "Hi " . $name; } // greet
        """
        #expect(kind(of: "<?php", in: php, .php) == .meta)
        #expect(kind(of: "echo", in: php, .php) == .keyword)
        #expect(kind(of: "$title", in: php, .php) == .variable)
        #expect(kind(of: "greet(", in: php, .php) == .function)
        #expect(kind(of: "\"Hi ", in: php, .php) == .string)
        #expect(kind(of: "// greet", in: php, .php) == .comment)
        #expect(kind(of: "<h1>", in: php, .php) == .tag)
    }

    @Test func otherLanguages() {
        let py = "@app.route('/')\ndef home():\n    return None  # done"
        #expect(kind(of: "@app", in: py, .python) == .meta)
        #expect(kind(of: "home", in: py, .python) == .function)
        #expect(kind(of: "None", in: py, .python) == .constant)
        #expect(kind(of: "# done", in: py, .python) == .comment)

        let sh = "export PATH=\"$HOME/bin\" # comment\necho ${USER}"
        #expect(kind(of: "export", in: sh, .shell) == .keyword)
        #expect(kind(of: "# comment", in: sh, .shell) == .comment)
        #expect(kind(of: "${USER}", in: sh, .shell) == .variable)

        let yaml = "services:\n  web:\n    image: nginx # latest\n    ports: [80]"
        #expect(kind(of: "services", in: yaml, .yaml) == .property)
        #expect(kind(of: "# latest", in: yaml, .yaml) == .comment)
        #expect(kind(of: "80", in: yaml, .yaml) == .number)

        let json = #"{"name": "vault", "ok": true, "n": -1.5}"#
        #expect(kind(of: "\"name\"", in: json, .json) == .property)
        #expect(kind(of: "\"vault\"", in: json, .json) == .string)
        #expect(kind(of: "true", in: json, .json) == .constant)
        #expect(kind(of: "-1.5", in: json, .json) == .number)

        let md = "# Title\n\nSome **bold** and `code` and [a link](https://x.y)."
        #expect(kind(of: "Title", in: md, .markdown) == .heading)
        #expect(kind(of: "**bold**", in: md, .markdown) == .emphasis)
        #expect(kind(of: "`code`", in: md, .markdown) == .string)
        #expect(kind(of: "[a link]", in: md, .markdown) == .link)

        let sql = "SELECT id FROM users WHERE name = 'x' -- note"
        #expect(kind(of: "SELECT", in: sql, .sql) == .keyword)
        #expect(kind(of: "'x'", in: sql, .sql) == .string)
        #expect(kind(of: "-- note", in: sql, .sql) == .comment)

        let ini = "[server]\nlisten = 8080 ; port\nDB_HOST=${HOST}"
        #expect(kind(of: "[server]", in: ini, .ini) == .type)
        #expect(kind(of: "listen", in: ini, .ini) == .property)
        #expect(kind(of: "; port", in: ini, .ini) == .comment)
        #expect(kind(of: "${HOST}", in: ini, .ini) == .variable)
    }

    @Test func largeFilesHighlightQuickly() {
        let line = #"<div class="row"><a href="/x?id=1">Link &amp; more</a><script>var x = "y"; // c</script></div>"#
        let text = Array(repeating: line, count: 10_000).joined(separator: "\n")  // ~1 MB
        let clock = ContinuousClock()
        var tokens: [SyntaxToken] = []
        let elapsed = clock.measure { tokens = SyntaxHighlighter.tokens(in: text, language: .html) }
        #expect(tokens.count > 50_000)
        #expect(elapsed < .seconds(3), "took \(elapsed)")
    }
}

struct TextEditingTests {
    @Test func lineIndexStaysInSyncWithEdits() {
        let storage = NSMutableString(string: "one\ntwo\nthree")
        var index = LineIndex(storage)
        #expect(index.starts == [0, 4, 8])
        #expect(index.position(of: 9).line == 3 && index.position(of: 9).column == 2)

        let edits: [(NSRange, String)] = [
            (NSRange(location: 3, length: 0), "\nnew"),     // insert a line
            (NSRange(location: 0, length: 8), ""),          // delete across lines
            (NSRange(location: 2, length: 3), "a\nb\nc\n"), // replace with several lines
            (NSRange(location: -1, length: 0), "\n"),           // -1: append at the end
        ]
        for (planned, replacement) in edits {
            let range = planned.location < 0 ? NSRange(location: storage.length, length: 0) : planned
            storage.replaceCharacters(in: range, with: replacement)
            let edited = NSRange(location: range.location, length: (replacement as NSString).length)
            index.update(editedRange: edited, delta: edited.length - range.length, in: storage)
            #expect(index == LineIndex(storage), "after replacing \(range) with \(replacement.debugDescription)")
        }
    }

    @Test func newlineKeepsAndDeepensIndentation() {
        #expect(TextEditing.newline(after: "    if (x) {", language: .javascript, indentUnit: "  ") == "\n      ")
        #expect(TextEditing.newline(after: "\tfoo();", language: .javascript, indentUnit: "\t") == "\n\t")
        #expect(TextEditing.newline(after: "def f():", language: .python, indentUnit: "    ") == "\n    ")
        #expect(TextEditing.newline(after: "Note:", language: .markdown, indentUnit: "    ") == "\n")
    }

    @Test func togglesLineComments() {
        let code: [Substring] = ["  a = 1", "", "    b = 2"]
        let commented = TextEditing.toggleComment(code, token: "#")
        #expect(commented == ["  # a = 1", "", "  #   b = 2"])
        #expect(TextEditing.toggleComment(commented.map { Substring($0) }, token: "#") == ["  a = 1", "", "    b = 2"])
    }

    @Test func shiftsLines() {
        #expect(TextEditing.shift(["a", "", "\tb"], right: true, indentUnit: "  ", tabWidth: 4) == ["  a", "", "  \tb"])
        #expect(TextEditing.shift(["    a", "\tb", "c"], right: false, indentUnit: "    ", tabWidth: 4) == ["a", "b", "c"])
    }

    @Test func refusesBinaryAndKeepsLineEndings() {
        #expect(TextEditing.decodeText(Data([0x89, 0x50, 0x4E, 0x47, 0, 1])) == nil)
        #expect(TextEditing.decodeText(Data("héllo".utf8)) == "héllo")
        #expect(TextEditing.decodeText(Data([0xFF, 0xFE, 0x41])) == nil)
        #expect(TextEditing.dominantLineEnding("a\r\nb\r\nc") == "\r\n")
        #expect(TextEditing.dominantLineEnding("a\nb") == "\n")
    }
}
