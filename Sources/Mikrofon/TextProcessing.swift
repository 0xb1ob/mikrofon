import Foundation
import NaturalLanguage

/// One preferred spelling or "spoken form -> preferred spelling" per line.
/// A single non-recursive pass avoids dictionary entries rewriting each other.
final class Vocabulary {
    let keywords: [String]
    private let literals: [String: String]
    private let matcher: NSRegularExpression?
    private let asciiLengths: [[Int]]?

    // Reuse the immutable matcher across setup, final cleanup and preview.
    // Key by the snapshot's complete source, including local-only aliases.
    private static let cache: NSCache<NSString, Vocabulary> = {
        let cache = NSCache<NSString, Vocabulary>()
        cache.countLimit = 2
        return cache
    }()

    static func compiled(_ source: String) -> Vocabulary {
        let key = source as NSString
        if let value = cache.object(forKey: key) { return value }
        let value = Vocabulary(source)
        cache.setObject(value, forKey: key)
        return value
    }

    init(_ source: String) {
        var words = [String]()
        var seen = Set<String>()
        var entries = [String: String]()
        for row in source.split(whereSeparator: \.isNewline) {
            let pair = String(row).replacingOccurrences(of: "→", with: "->").components(separatedBy: "->")
            guard let word = pair.last?.trimmed, !word.isEmpty else { continue }
            if words.count < 100, !word.contains("<"), !word.contains(">"), word.count <= 100,
               seen.insert(word).inserted { words.append(word) }
            if entries[word.lowercased()] == nil { entries[word.lowercased()] = word }
            if pair.count > 1, let spoken = pair.first?.trimmed, !spoken.isEmpty {
                entries[spoken.lowercased()] = word
            }
        }
        keywords = words
        literals = entries
        // Each byte here is one Character and a literal in the ICU alternation.
        // Hyphens (Wi-Fi, USB-C) are outside character classes.
        let plainKeys = entries.keys.allSatisfy { key in
            !key.isEmpty && key.utf8.allSatisfy { byte in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) ||
                    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) ||
                    byte == UInt8(ascii: " ") || byte == UInt8(ascii: "-")
            }
        }
        let keys = plainKeys
            ? entries.keys.sorted { $0.utf8.count > $1.utf8.count }
            : entries.keys.sorted { $0.count > $1.count }
        asciiLengths = Self.indexLengths(keys)
        let alternatives = plainKeys
            ? keys.joined(separator: "|")
            : keys.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        matcher = alternatives.isEmpty ? nil : try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}\p{M}_])(?:"# + alternatives + #")(?![\p{L}\p{N}\p{M}_])"#,
            options: .caseInsensitive)
    }

    func apply(to text: String) -> String {
        guard let matcher else { return text }
        if let asciiLengths, text.utf8.allSatisfy({ $0 < 128 }) {
            return applyASCII(to: text, lengths: asciiLengths)
        }
        let input = text as NSString
        let matches = matcher.matches(in: text, range: NSRange(location: 0, length: input.length))
        guard !matches.isEmpty else { return text }
        let output = NSMutableString(string: text)
        for match in matches.reversed() {
            let key = input.substring(with: match.range).lowercased()
            if let replacement = literals[key] { output.replaceCharacters(in: match.range, with: replacement) }
        }
        return String(output)
    }

    // Large alternations try thousands of literals at every boundary. For ASCII
    // keys we can probe the existing map by first byte and distinct length,
    // longest first. Bound the work per position even for very long aliases.
    private static func indexLengths(_ keys: [String]) -> [[Int]]? {
        guard keys.count >= 256 else { return nil }
        var lengths = [[Int]](repeating: [], count: 128)
        for key in keys {
            let bytes = key.utf8
            guard bytes.count <= 128, bytes.allSatisfy({ $0 < 128 }), let first = bytes.first else { return nil }
            let index = Int(first)
            if lengths[index].last == bytes.count { continue }
            // A hash lookup costs more than a failed literal comparison. Keep
            // ICU when many different lengths share an initial (e.g. !, !!, …).
            guard lengths[index].count < keys.count / 64 else { return nil }
            lengths[index].append(bytes.count)
        }
        return lengths
    }

    private func applyASCII(to text: String, lengths: [[Int]]) -> String {
        // Only ASCII reaches here, so UTF-8 and UTF-16 offsets agree and the
        // regex's letter/number/mark/underscore class reduces to [a-z0-9_].
        let bytes = Array(text.lowercased().utf8)
        func isWord(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) ||
                (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "_")
        }
        let input = text as NSString
        var output = ""
        var copied = 0
        var start = 0
        scan: while start < bytes.count {
            if start == 0 || !isWord(bytes[start - 1]) {
                for length in lengths[Int(bytes[start])] {
                    let end = start + length
                    guard end <= bytes.count, end == bytes.count || !isWord(bytes[end]) else { continue }
                    let key = String(decoding: bytes[start..<end], as: UTF8.self)
                    guard let replacement = literals[key] else { continue }
                    output += input.substring(with: NSRange(location: copied, length: start - copied))
                    output += replacement
                    copied = end
                    start = end
                    continue scan
                }
            }
            start += 1
        }
        guard copied > 0 else { return text }
        output += input.substring(from: copied)
        return output
    }
}

enum TextProcessing {
    private static let hesitation = try! NSRegularExpression(pattern: #"(?i)(?<!\S)(?:u+m+h*|u+h+m*|e+rm+)(?=[ \t\n,.!?…]|$)"#)
    private static let bareUm = try! NSRegularExpression(pattern: #"(?i)(?<!\S)um(?=[ \t]+\p{L})"#)

    private static func fillerRules(_ filler: String) -> [NSRegularExpression] {
        [
            try! NSRegularExpression(pattern: #"(?i),[ \t]+"# + filler + #",(?=\s|$)"#),
            try! NSRegularExpression(pattern: #"(?i)(?<!\S)"# + filler + #"(?=[ \t\n,.!?…]|$)[,.!?…]*[ \t]*"#)
        ]
    }
    private static let fillers = fillerRules(#"(?:u+m+h*|u+h+m*|e+rm+)"#)
    private static let keepUm = fillerRules(#"(?:um(?![ \t]+\p{L})|umm+h*|u+h+m*|e+rm+)"#)
    private static let spacing = [
        (try! NSRegularExpression(pattern: #"[ \t]+([,;:.!?])"#), "$1"),
        (try! NSRegularExpression(pattern: #",[ \t]*([,;:.!?])"#), "$1"),
        (try! NSRegularExpression(pattern: #"[ \t]{2,}"#), " "),
        (try! NSRegularExpression(pattern: #"(?m)^[ \t]+|[ \t]+$"#), "")
    ]

    // Avoid changing quoted words, queries, paths, addresses, and bare "um"
    // in languages where it commonly carries meaning. Run language detection
    // only for ambiguous transcripts, never on the audio streaming path.
    static func clean(_ original: String) -> String {
        var text = original.trimmed
        let range = NSRange(location: 0, length: text.utf16.count)
        let firstHesitation = hesitation.rangeOfFirstMatch(in: text, range: range)
        if firstHesitation.location != NSNotFound {
            var rules = fillers
            if bareUm.firstMatch(in: text, range: range) != nil,
               let language = NLLanguageRecognizer.dominantLanguage(for: text),
               language == .german || language == .portuguese {
                rules = keepUm
            }
            for rule in rules {
                text = rule.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: "")
            }
        }
        for (pattern, replacement) in spacing {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count),
                                                    withTemplate: replacement)
        }
        text = text.trimmed
        if firstHesitation.location == 0, let first = text.first, first.isLowercase,
           !text.dropFirst().prefix(while: { $0.isLetter }).contains(where: \.isUppercase) {
            text = first.uppercased() + text.dropFirst()
        }
        return text
    }

    static func finish(_ original: String, settings: Preferences) -> String {
        let text = settings.cleanup != .off ? clean(original) : original.trimmed
        return Vocabulary.compiled(settings.dictionary).apply(to: text)
    }
}
