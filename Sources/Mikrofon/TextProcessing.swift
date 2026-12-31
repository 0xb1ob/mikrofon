import Foundation
import NaturalLanguage

/// One preferred spelling or "spoken form -> preferred spelling" per line.
/// A single non-recursive pass avoids dictionary entries rewriting each other.
final class Vocabulary {
    let keywords: [String]
    private let literals: [String: String]
    private let matcher: NSRegularExpression?

    // A session needs only the first 100 provider hints. Start building its full
    // local matcher in parallel with the connection and recording.
    static func hints(_ source: String, prewarm: Bool = false) -> [String] {
        Snapshot.lookup(source, prewarm: prewarm).keywords
    }

    // A short recording may finish before the worker. Suspend delivery in that
    // case so the main actor can still cancel the turn or start another one.
    @MainActor static func prepared(_ source: String) async -> Vocabulary {
        let entry = Snapshot.lookup(source)
        if let value = entry.ready { return value }
        return await withCheckedContinuation { continuation in
            Snapshot.queue.async { continuation.resume(returning: entry.compiled()) }
        }
    }

    static func compiled(_ source: String) -> Vocabulary {
        Snapshot.lookup(source).compiled()
    }

    private static func parse(_ source: String, local: ((String, String?) -> Void)? = nil) -> [String] {
        var words = [String]()
        var seen = Set<String>()
        // String.split materializes every row, even when only the prefix is needed.
        var remaining = source[...]
        while !remaining.isEmpty {
            let end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            let row = remaining[..<end]
            remaining = remaining[end...].dropFirst()
            guard !row.isEmpty else { continue }
            let pair = String(row).replacingOccurrences(of: "→", with: "->").components(separatedBy: "->")
            guard let word = pair.last?.trimmed, !word.isEmpty else { continue }
            if words.count < 100, !word.contains("<"), !word.contains(">"), word.count <= 100,
               seen.insert(word).inserted { words.append(word) }
            if local == nil && words.count == 100 { break }
            local?(word, pair.count > 1 ? pair.first?.trimmed : nil)
        }
        return words
    }

    init(_ source: String) {
        var entries = [String: String]()
        keywords = Self.parse(source) { word, spoken in
            if entries[word.lowercased()] == nil { entries[word.lowercased()] = word }
            if let spoken, !spoken.isEmpty { entries[spoken.lowercased()] = word }
        }
        literals = entries
        let alternatives = entries.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        matcher = alternatives.isEmpty ? nil : try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{N}\p{M}_])(?:"# + alternatives + #")(?![\p{L}\p{N}\p{M}_])"#,
            options: .caseInsensitive)
    }

    func apply(to text: String) -> String {
        guard let matcher else { return text }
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
}

private extension Vocabulary {
    // Cache state, hints and matcher construction each have a separate lock.
    // No lookup or hint request waits for an in-progress regex build.
    final class Snapshot: @unchecked Sendable {
        // Exact source identity matters even when the provider hints are unchanged.
        // Keep the two most recent snapshots, including any in-flight compilation.
        private static let cacheLock = NSLock()
        private static var recent = [Snapshot]()
        private static var pending: Snapshot?
        static let queue = DispatchQueue(label: "Mikrofon.vocabulary", qos: .userInitiated)
        private static let worker: DispatchSourceUserDataAdd = {
            // Dispatch coalesces signals during a build. Only the latest request waits.
            let source = DispatchSource.makeUserDataAddSource(queue: queue)
            source.setEventHandler {
                let next = cacheLock.withLock {
                    defer { pending = nil }
                    return pending
                }
                _ = next?.compiled()
            }
            source.activate()
            return source
        }()

        static func lookup(_ source: String, prewarm: Bool = false) -> Snapshot {
            let key = source as NSString
            return cacheLock.withLock {
                let entry: Snapshot
                if let index = recent.firstIndex(where: { $0.key.isEqual(key) }) {
                    entry = recent[index]
                    if index != 0 { recent.swapAt(0, index) }
                } else {
                    entry = Snapshot(key)
                    recent.insert(entry, at: 0)
                    if recent.count > 2 { recent.removeLast() }
                }
                if prewarm && !entry.scheduled {
                    pending?.scheduled = false
                    pending = entry
                    entry.scheduled = true
                    worker.add(data: 1)
                }
                return entry
            }
        }

        private let key: NSString
        private var scheduled = false // guarded by cacheLock
        private let hintsLock = NSLock()
        private var words: [String]?
        private let buildLock = NSLock()
        private var value: Vocabulary?

        private init(_ key: NSString) { self.key = key }

        var keywords: [String] {
            hintsLock.withLock {
                if let words { return words }
                let result = Vocabulary.parse(key as String)
                words = result
                return result
            }
        }

        var ready: Vocabulary? {
            guard buildLock.try() else { return nil }
            defer { buildLock.unlock() }
            return value
        }

        func compiled() -> Vocabulary {
            buildLock.withLock {
                if let value { return value }
                let result = Vocabulary(key as String)
                value = result
                return result
            }
        }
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
        finish(original, cleanup: settings.cleanup, vocabulary: Vocabulary.compiled(settings.dictionary))
    }

    static func finish(_ original: String, cleanup: CleanupMode, vocabulary: Vocabulary) -> String {
        vocabulary.apply(to: cleanup != .off ? clean(original) : original.trimmed)
    }
}
