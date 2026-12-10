import Foundation

/// Regex grammars. Deliberately simple (no full parsers): fast enough to re-highlight a
/// 1 MB file in well under a second, and forgiving while code is half typed (unterminated
/// strings and comments stop at the end of the line or file).
enum Grammars {
    typealias Rule = Grammar.Rule

    static func grammar(for language: SyntaxLanguage) -> Grammar? {
        switch language {
        case .plain: nil
        case .html, .php, .xml: html
        case .css: css
        case .scss: scss
        case .javascript, .typescript: javascript
        case .json: json
        case .python: python
        case .ruby: ruby
        case .shell: shell
        case .yaml: yaml
        case .markdown: markdown
        case .sql: sql
        case .ini: ini
        case .clike: clike
        }
    }

    // MARK: Building blocks

    static func words(_ list: String) -> String {
        #"\b(?:"# + list.split(separator: " ").joined(separator: "|") + #")\b"#
    }

    static let doubleQuoted = #""(?:[^"\\\n]|\\.)*"?"#
    static let singleQuoted = #"'(?:[^'\\\n]|\\.)*'?"#
    static let backtick = #"`(?:[^`\\]|\\[\s\S])*`?"#
    static let blockComment = #"/\*[\s\S]*?(?:\*/|\z)"#
    static let slashComment = #"//[^\n]*"#
    static let hashComment = #"(?<!\S)#[^\n]*"#
    static let number = #"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
    static let call = #"\b[A-Za-z_$][\w$]*(?=\s*\()"#
    static let capitalized = #"\b[A-Z][A-Za-z0-9_]*\b"#

    // MARK: Markup

    static let html = Grammar([
        Rule(#"<!--[\s\S]*?(?:-->|\z)"#, .comment),
        Rule(#"<!\[CDATA\[[\s\S]*?(?:\]\]>|\z)"#, .string),
        Rule(#"<![A-Za-z][^>]*>?"#, .meta),
        Rule(#"(?<all><\?(?:php|=)?[\s\S]*?(?:\?>|\z))"#, nil, captures: [("all", .grammar { Grammars.php })]),
        Rule(#"(?<open><script\b[^>]*>)(?<body>[\s\S]*?)(?<close></script\s*>|\z)"#, nil, captures: [
            ("open", .grammar { Grammars.tag }), ("body", .grammar { Grammars.javascript }), ("close", .grammar { Grammars.tag }),
        ]),
        Rule(#"(?<open><style\b[^>]*>)(?<body>[\s\S]*?)(?<close></style\s*>|\z)"#, nil, captures: [
            ("open", .grammar { Grammars.tag }), ("body", .grammar { Grammars.css }), ("close", .grammar { Grammars.tag }),
        ]),
        Rule(#"(?<all></?[A-Za-z][\w:.-]*(?:[^<>"']|"[^"]*"|'[^']*')*+>?)"#, nil, captures: [("all", .grammar { Grammars.tag })]),
        Rule(#"&(?:#\d+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);"#, .entity),
    ])

    /// Inside one tag: name, attributes, quoted values.
    static let tag = Grammar([
        Rule(#"</?[A-Za-z][\w:.-]*"#, .tag),
        Rule(#"/?>"#, .tag),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(#"[A-Za-z_:@#\[(*][\w:.@\-\[\]()*]*"#, .attribute),
    ])

    // MARK: Code

    static let php = Grammar([
        Rule(#"<\?(?:php|=)?|\?>"#, .meta),
        Rule(blockComment, .comment),
        Rule(slashComment, .comment),
        Rule(#"#(?!\[)[^\n]*"#, .comment),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(#"\$[A-Za-z_]\w*"#, .variable),
        Rule(words("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while xor yield"), .keyword),
        Rule(#"(?i:\b(?:true|false|null)\b)|\b__[A-Z]+__\b"#, .constant),
        Rule(number, .number),
        Rule(call, .function),
        Rule(capitalized, .type),
    ])

    static let javascript = Grammar([
        Rule(blockComment, .comment),
        Rule(slashComment, .comment),
        Rule(backtick, .string),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(words("async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch throw try typeof var void while with yield type interface enum implements private protected public readonly declare namespace abstract as keyof"), .keyword),
        Rule(words("true false null undefined NaN Infinity this"), .constant),
        Rule(number, .number),
        Rule(call, .function),
        Rule(capitalized, .type),
    ])

    static let clike = Grammar([
        Rule(blockComment, .comment),
        Rule(slashComment, .comment),
        Rule(#"(?m:^[ \t]*#[ \t]*[a-z]+)"#, .meta),
        Rule(doubleQuoted, .string),
        Rule(#"'(?:[^'\\\n]|\\.){1,4}'"#, .string),
        Rule(backtick, .string),
        Rule(words("auto break case catch class const continue default defer delete do else enum extends extern final finally for fn func go guard if impl implements import in inline interface internal let loop match mod module mut namespace new override package private protected public pub return self Self sizeof static struct super switch template this throw throws trait try typedef typename union unsafe use using var virtual void volatile where while yield int long short char float double bool boolean byte string String unsigned signed"), .keyword),
        Rule(words("true false null nil None nullptr YES NO"), .constant),
        Rule(#"@[A-Za-z_]\w*"#, .meta),
        Rule(number, .number),
        Rule(call, .function),
        Rule(capitalized, .type),
    ])

    static let python = Grammar([
        Rule(#"(?i:[rbuf]{0,2})(?:"""[\s\S]*?(?:"""|\z)|'''[\s\S]*?(?:'''|\z))"#, .string),
        Rule(#"#[^\n]*"#, .comment),
        Rule(#"(?i:[rbuf]{0,2})"# + doubleQuoted, .string),
        Rule(#"(?i:[rbuf]{0,2})"# + singleQuoted, .string),
        Rule(#"(?m:^[ \t]*@[\w.]+)"#, .meta),
        Rule(#"(?<=\bdef )[A-Za-z_]\w*"#, .function),
        Rule(#"(?<=\bclass )[A-Za-z_]\w*"#, .type),
        Rule(words("and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return try while with yield"), .keyword),
        Rule(words("True False None self cls"), .constant),
        Rule(number, .number),
        Rule(call, .function),
    ])

    static let ruby = Grammar([
        Rule(#"(?m:^=begin[\s\S]*?(?:^=end|\z))"#, .comment),
        Rule(#"#[^\n]*"#, .comment),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(#"(?<![:\w]):[A-Za-z_]\w*[?!]?"#, .constant),
        Rule(#"@{1,2}[A-Za-z_]\w*|\$[A-Za-z_]\w*"#, .variable),
        Rule(#"(?<=\bdef )[A-Za-z_][\w.]*[?!=]?"#, .function),
        Rule(words("alias and begin break case class def defined do else elsif end ensure for if in module next not or redo rescue retry return self super then undef unless until when while yield require require_relative include extend attr_accessor attr_reader attr_writer private protected public lambda proc"), .keyword),
        Rule(words("true false nil"), .constant),
        Rule(number, .number),
        Rule(capitalized, .type),
    ])

    static let shell = Grammar([
        Rule(hashComment, .comment),
        Rule(doubleQuoted, .string),
        Rule(#"'[^'\n]*'?"#, .string),
        Rule(#"\$(?:\{[^}\n]*\}?|[A-Za-z_]\w*|[0-9@#?$!*\-])"#, .variable),
        Rule(words("if then else elif fi for while until do done case esac in function return export local readonly unset select time FROM RUN CMD ENTRYPOINT COPY ADD ENV ARG WORKDIR EXPOSE USER VOLUME LABEL"), .keyword),
        Rule(words("echo printf cd ls cp mv rm mkdir chmod chown grep sed awk cat source exit set test read sudo"), .function),
        Rule(number, .number),
    ])

    static let sql = Grammar([
        Rule(#"--[^\n]*"#, .comment),
        Rule(blockComment, .comment),
        Rule(singleQuoted, .string),
        Rule(doubleQuoted, .string),
        Rule(#"`[^`\n]*`?"#, .property),
        Rule(#"(?i:\b(?:add|all|alter|and|as|asc|begin|between|by|case|check|column|commit|constraint|create|cross|database|default|delete|desc|distinct|drop|else|end|exists|foreign|from|full|group|having|if|in|index|inner|insert|into|is|join|key|left|like|limit|not|offset|on|or|order|outer|primary|references|replace|returning|right|rollback|select|set|table|then|transaction|trigger|truncate|union|unique|update|using|values|view|when|where|with)\b)"#, .keyword),
        Rule(#"(?i:\b(?:true|false|null)\b)"#, .constant),
        Rule(#"(?i:\b(?:int|integer|bigint|smallint|tinyint|varchar|char|text|blob|boolean|bool|date|datetime|timestamp|decimal|numeric|float|double|json|jsonb|uuid|serial)\b)"#, .type),
        Rule(number, .number),
        Rule(call, .function),
    ])

    // MARK: Styles

    static let css = Grammar(cssRules(lineComments: false))
    static let scss = Grammar(cssRules(lineComments: true))

    static func cssRules(lineComments: Bool) -> [Rule] {
        var rules = [Rule(blockComment, .comment)]
        if lineComments { rules.append(Rule(#"(?<!:)//[^\n]*"#, .comment)) }
        rules += [
            Rule(doubleQuoted, .string),
            Rule(singleQuoted, .string),
            Rule(#"@[\w-]+"#, .keyword),
            Rule(#"!important\b"#, .keyword),
            Rule(#"\$[\w-]+|--[\w-]+"#, .variable),
            Rule(#"-?[A-Za-z][\w-]*(?=\s*:(?!:)[^{};\n]*(?:;|\}|\n|\z))"#, .property),
            Rule(#"#[0-9a-fA-F]{3,8}\b(?![\w-]*\s*[{,])"#, .number),
            Rule(#"(?<![\w-])-?(?:\d+\.?\d*|\.\d+)(?:%|[A-Za-z]+)?"#, .number),
            Rule(#"[\w-]+(?=\()"#, .function),
            Rule(#"::?[\w-]+"#, .meta),
            Rule(#"[.#][A-Za-z_-][\w-]*"#, .type),
            Rule(#"\b(?:a|abbr|article|aside|body|button|div|footer|form|h[1-6]|header|html|img|input|label|li|main|nav|ol|p|section|select|span|table|tbody|td|textarea|th|thead|tr|ul|video)\b"#, .tag),
        ]
        return rules
    }

    // MARK: Data

    static let json = Grammar([
        Rule(blockComment, .comment),
        Rule(slashComment, .comment),
        Rule(#""(?:[^"\\\n]|\\.)*"(?=\s*:)"#, .property),
        Rule(doubleQuoted, .string),
        Rule(words("true false null"), .constant),
        Rule(#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number),
    ])

    static let yaml = Grammar([
        Rule(hashComment, .comment),
        Rule(#"(?m:^(?:---|\.\.\.)(?=\s|\z))"#, .meta),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(#"[A-Za-z_][\w.\-/ ]*?(?=[ \t]*:(?:[ \t]|\n|\z))"#, .property),
        Rule(#"[&*][\w-]+"#, .variable),
        Rule(#"![\w!/-]+"#, .meta),
        Rule(words("true false null yes no on off True False Null Yes No"), .constant),
        Rule(#"-?\b\d+(?:\.\d+)?\b"#, .number),
    ])

    static let ini = Grammar([
        Rule(#"(?<!\S)[#;][^\n]*"#, .comment),
        Rule(#"(?m:^[ \t]*\[[^\]\n]*\]?)"#, .type),
        Rule(doubleQuoted, .string),
        Rule(singleQuoted, .string),
        Rule(#"\$\{[^}\n]*\}?|\$[A-Za-z_]\w*"#, .variable),
        Rule(#"(?m:^[ \t]*[\w.\-]+(?=[ \t]*[=:]))"#, .property),
        Rule(#"(?m:^[ \t]*[A-Za-z_][\w.\-]*(?=[ \t]))"#, .keyword),
        Rule(words("true false on off yes no"), .constant),
        Rule(#"-?\b\d+(?:\.\d+)?[kKmMgGsh]?\b"#, .number),
    ])

    static let markdown = Grammar([
        Rule(#"(?m:^[ \t]*```[^\n]*\n[\s\S]*?(?:^[ \t]*```[^\n]*|\z))"#, .string),
        Rule(#"(?m:^#{1,6}[ \t][^\n]*)"#, .heading),
        Rule(#"(?m:^[ \t]*>[^\n]*)"#, .comment),
        Rule(#"`[^`\n]+`"#, .string),
        Rule(#"!?\[[^\]\n]*\]\([^)\n]*\)"#, .link),
        Rule(#"<https?://[^>\s]+>"#, .link),
        Rule(#"\*\*[^*\n]+\*\*|__[^_\n]+__"#, .emphasis),
        Rule(#"(?<![*\w])\*[^*\n]+\*(?![*\w])|(?<![_\w])_[^_\n]+_(?![_\w])"#, .emphasis),
        Rule(#"(?m:^[ \t]*(?:[-*+]|\d+[.)])(?=[ \t]))"#, .keyword),
        Rule(#"(?m:^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$)"#, .meta),
    ])
}
