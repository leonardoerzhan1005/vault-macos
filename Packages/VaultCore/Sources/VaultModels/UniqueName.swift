import Foundation

/// Finder-style names for copies: "report.pdf" → "report copy.pdf" → "report copy 2.pdf".
public enum UniqueName {
    public static func copy(of name: String, existing: Set<String>) -> String {
        let (base, ext) = split(name)
        var candidate = "\(base) copy\(ext)"
        var counter = 2
        while existing.contains(candidate) {
            candidate = "\(base) copy \(counter)\(ext)"
            counter += 1
        }
        return candidate
    }

    /// "untitled folder", "untitled folder 2", ...
    public static func fresh(_ base: String, existing: Set<String>) -> String {
        var candidate = base
        var counter = 2
        while existing.contains(candidate) {
            candidate = "\(base) \(counter)"
            counter += 1
        }
        return candidate
    }

    /// Splits "archive.tar.gz" as ("archive.tar", ".gz"); dotfiles keep their name: (".bashrc", "").
    static func split(_ name: String) -> (String, String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        return (String(name[..<dot]), String(name[dot...]))
    }

    /// Names that would break a path or are reserved.
    public static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}
