import Foundation
import NaturalLanguage
import os

/// One preferred spelling or "spoken form -> preferred spelling" per line.
/// A single non-recursive pass avoids dictionary entries rewriting each other.
final class Vocabulary {
    let keywords: [String]
    private let literals: [String: String]
    private let matcher: NSRegularExpression?
    private let asciiLengths: [[Int]]?

    // A session needs only the first 100 provider hints. Start building its full
    // local matcher in parallel with the connection and recording.
    static func hints(_ source: String, prewarm: Bool = false) -> [String] {
        Snapshot.lookup(source, prewarm: prewarm).keywords
    }

    // A short recording may finish before the worker. Suspend delivery in that
    // case so the main actor can still cancel the turn or start another one.
    @MainActor static func prepared(_ source: String) async -> Vocabulary? {
        guard !Task.isCancelled else { return nil }
        let entry = Snapshot.lookup(source)
        if let value = entry.ready { return value }
        return await prepare(enqueue: { finalQueue(for: source).async(execute: $0) }) { entry.compiled() }
    }

    // Dispatch blocks don't inherit the waiting task's cancellation. Each final
    // owns its flag so a retry sharing the snapshot can still build or reuse it.
    @MainActor static func prepare(enqueue: (@escaping @Sendable () -> Void) -> Void,
                                   build: @escaping @Sendable () -> Vocabulary) async -> Vocabulary? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueue {
                    let skip = cancelled.withLock { $0 }
                    continuation.resume(returning: skip ? nil : build())
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    // A small final shouldn't queue behind an unrelated dictionary still prewarming.
    // Allow one extra build at a time. The snapshot lock still shares a concurrent
    // prewarm of the same source. Bound the size check even for bridged strings.
    static func finalQueue(for source: String) -> DispatchQueue {
        let limit = 4 * 1024
        return source.utf8.prefix(limit + 1).count <= limit ? Snapshot.smallFinals : Snapshot.queue
    }

    static func compiled(_ source: String) -> Vocabulary {
        Snapshot.lookup(source).compiled()
    }

    private static func asciiEntry(_ row: Substring, includeSpoken: Bool) -> (String, String?) {
        // After splitting lines, only space and tab remain in whitespacesAndNewlines.
        func trimmed(_ slice: ArraySlice<UInt8>) -> String {
            var bytes = slice
            let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
            while bytes.first == space || bytes.first == tab { bytes = bytes.dropFirst() }
            while bytes.last == space || bytes.last == tab { bytes = bytes.dropLast() }
            return String(decoding: bytes, as: UTF8.self)
        }

        let bytes = Array(row.utf8)
        var spoken: String?
        var start = 0
        // As with components(separatedBy:), only the first and last fields matter.
        for i in bytes.indices.dropFirst() where bytes[i] == UInt8(ascii: ">") && bytes[i - 1] == UInt8(ascii: "-") {
            if includeSpoken && start == 0 { spoken = trimmed(bytes[..<(i - 1)]) }
            start = i + 1
        }
        return (trimmed(bytes[start...]), spoken)
    }

    private static func eligible(_ word: String, ascii: Bool) -> Bool {
        if ascii {
            return word.utf8.count <= 100 && !word.utf8.contains { $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: ">") }
        }
        return !word.contains("<") && !word.contains(">") && word.count <= 100
    }

    private static func parse(_ source: String, local: ((String, String?) -> Void)? = nil) -> [String] {
        var words = [String]()
        var seen = Set<String>()
        // String.split materializes every row, even when only the prefix is needed.
        var remaining = source[...]
        while !remaining.isEmpty {
            // LF, VT, FF and CR are the ASCII newlines. On any non-ASCII byte
            // let Swift find the boundary for the entire row. dropFirst consumes CRLF together.
            let bytes = remaining.utf8
            let stop = bytes.firstIndex { $0 >= 0x80 || (0x0A...0x0D).contains($0) } ?? bytes.endIndex
            let ascii = stop == bytes.endIndex || bytes[stop] < 0x80
            let end = ascii ? stop : remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            let row = remaining[..<end]
            remaining = remaining[end...].dropFirst()
            guard !row.isEmpty else { continue }
            let word: String
            var spoken: String?
            if ascii {
                (word, spoken) = asciiEntry(row, includeSpoken: local != nil)
            } else {
                let pair = String(row).replacingOccurrences(of: "→", with: "->").components(separatedBy: "->")
                word = pair.last?.trimmed ?? ""
                if local != nil && pair.count > 1 { spoken = pair.first?.trimmed }
            }
            guard !word.isEmpty else { continue }
            if words.count < 100, eligible(word, ascii: ascii), seen.insert(word).inserted { words.append(word) }
            if local == nil && words.count == 100 { break }
            local?(word, spoken)
        }
        return words
    }

    init(_ source: String) {
        var entries = [String: String]()
        keywords = Self.parse(source) { word, spoken in
            let key = word.lowercased()
            if entries[key] == nil { entries[key] = word }
            if let spoken, !spoken.isEmpty { entries[spoken.lowercased()] = word }
        }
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
        if let asciiLengths {
            if text.utf8.allSatisfy({ $0 < 128 }) { return applyASCII(to: text, lengths: asciiLengths) }
            if let result = applyPunctuated(to: text, lengths: asciiLengths) { return result }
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

    // Large alternations try thousands of literals at every boundary. Use the
    // regex's lowercased, longest-first keys to index ASCII candidates by
    // first byte and distinct length. Bound the work for very long aliases.
    static func indexLengths(_ keys: [String]) -> [[Int]]? {
        guard keys.count >= 256 else { return nil }
        var lengths = [[Int]](repeating: [], count: 128)
        var skipped = 0
        for key in keys {
            let bytes = key.utf8
            guard bytes.count <= 128, let first = bytes.first else { return nil }
            if !bytes.allSatisfy({ $0 < 128 }) {
                // Bound extra setup for dictionaries made up of Unicode keys.
                guard skipped < 64, key.unicodeScalars.contains(where: cannotMatchIndexedText) else { return nil }
                skipped += 1
                continue
            }
            let index = Int(first)
            if lengths[index].last == bytes.count { continue }
            // A hash lookup costs more than a failed literal comparison. Keep
            // ICU when many different lengths share an initial (e.g. !, !!, …).
            guard lengths[index].count < keys.count / 64 else { return nil }
            lengths[index].append(bytes.count)
        }
        return lengths
    }

    // These lowercase Latin-1 letters and CJK ideographs fold to themselves,
    // outside ASCII and the six separators below. A single such scalar rules
    // out the entire literal. Others (e.g. ß, ſ, ﬀ) can match ASCII and consume a
    // longer regex match even when there's no replacement for that spelling.
    private static func cannotMatchIndexedText(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00E0...0x00F6, 0x00F8...0x00FF, 0x4E00...0x9FFF: return true
        default: return false
        }
    }

    // These marks are outside the regex's word class and cannot occur in an
    // ASCII key. Check the whole transcript before processing any runs.
    private func applyPunctuated(to text: String, lengths: [[Int]]) -> String? {
        let scalars = text.unicodeScalars
        guard scalars.allSatisfy({ $0.isASCII || "‘’“”–—".unicodeScalars.contains($0) }) else { return nil }

        // Keep byte offsets local to ASCII runs and copy each separator verbatim.
        var start = scalars.startIndex
        var output = ""
        for i in scalars.indices where !scalars[i].isASCII {
            if start < i { output += applyASCII(to: String(scalars[start..<i]), lengths: lengths) }
            output.unicodeScalars.append(scalars[i])
            start = scalars.index(after: i)
        }
        if start < scalars.endIndex { output += applyASCII(to: String(scalars[start...]), lengths: lengths) }
        return output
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
        static let smallFinals = DispatchQueue(label: "Mikrofon.vocabulary.smallFinals", qos: .userInitiated)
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
        // Collapse runs before punctuation can retry every suffix. ICU can skip very
        // long runs with {2,}, so match one space or tab followed by one or more.
        (try! NSRegularExpression(pattern: #"[ \t][ \t]+"#), " "),
        (try! NSRegularExpression(pattern: #"[ \t]+([,;:.!?])"#), "$1"),
        (try! NSRegularExpression(pattern: #",[ \t]*([,;:.!?])"#), "$1"),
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
