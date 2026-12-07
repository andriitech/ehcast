import Foundation

struct SnippetSuggestionPolicy: Sendable {
    struct Candidate: Equatable, Sendable, Identifiable {
        let id: StoredSnippet.ID
        let name: String
        let keyword: String
        let preview: String

        init(id: StoredSnippet.ID, name: String, keyword: String, preview: String) {
            self.id = id
            self.name = name
            self.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            self.preview = preview
        }

        init?(record: StoredSnippet) {
            guard record.snippet.isEnabled, let keyword = record.snippet.keyword else { return nil }
            self.init(
                id: record.id, name: record.snippet.name, keyword: keyword,
                preview: Self.firstLine(of: record.snippet.text))
        }

        static func firstLine(of text: String) -> String {
            text.split(whereSeparator: \.isNewline)
                .lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
        }
    }

    struct Suggestions: Equatable, Sendable {
        let fragment: String
        let triggerOffset: Int
        let rows: [Candidate]
        let highlight: Int
        let generation: UInt64

        var highlighted: Candidate { rows[highlight] }
    }

    enum Direction: Sendable {
        case up
        case down
    }

    static let minimumTypedLength = 3
    static let maximumRows = 6

    private(set) var suggestions: Suggestions?
    private var entriesByTrigger: [Character: [Entry]] = [:]
    private var buffer = ""
    private var bufferOrigin = 0
    private var dismissedTriggerOffset: Int?
    private var generation: UInt64 = 0

    init(candidates: [Candidate] = []) {
        update(candidates: candidates)
    }

    @discardableResult
    mutating func update(candidates: [Candidate]) -> Suggestions? {
        entriesByTrigger = [:]
        for entry in candidates.compactMap(Entry.init) {
            guard let trigger = entry.trigger else { continue }
            entriesByTrigger[trigger, default: []].append(entry)
        }
        return recompute()
    }

    @discardableResult
    mutating func update(buffer newBuffer: String) -> Suggestions? {
        bufferOrigin += Self.charactersDropped(from: buffer, toReach: newBuffer)
        buffer = newBuffer
        if let dismissed = dismissedTriggerOffset, !(0..<buffer.count).contains(dismissed - bufferOrigin) {
            dismissedTriggerOffset = nil
        }
        return recompute()
    }

    @discardableResult
    mutating func moveHighlight(_ direction: Direction) -> Suggestions? {
        guard let current = suggestions else { return nil }
        let step = direction == .down ? 1 : current.rows.count - 1
        publish(
            fragment: current.fragment, triggerOffset: current.triggerOffset, rows: current.rows,
            highlight: (current.highlight + step) % current.rows.count)
        return suggestions
    }

    mutating func dismiss(at triggerOffset: Int) {
        guard suggestions?.triggerOffset == triggerOffset else { return }
        dismissedTriggerOffset = triggerOffset
        publishNothing()
    }

    private mutating func recompute() -> Suggestions? {
        guard let (fragment, position) = Self.fragment(in: buffer, triggers: entriesByTrigger.keys) else {
            publishNothing()
            return nil
        }
        let triggerOffset = bufferOrigin + position
        let rows = triggerOffset == dismissedTriggerOffset ? [] : rank(fragment)
        guard !rows.isEmpty else {
            publishNothing()
            return nil
        }
        var highlight = 0
        if let current = suggestions, current.triggerOffset == triggerOffset,
            let kept = rows.firstIndex(where: { $0.id == current.highlighted.id })
        {
            highlight = kept
        }
        publish(fragment: fragment, triggerOffset: triggerOffset, rows: rows, highlight: highlight)
        return suggestions
    }

    /// Runs on every keystroke, so only the rows that can show are kept, never a sorted library.
    private func rank(_ fragment: String) -> [Candidate] {
        guard let trigger = fragment.first, let bucket = entriesByTrigger[trigger] else { return [] }
        let typed = fragment.dropFirst().lowercased()
        let fragmentLength = fragment.count
        var best: [Ranked] = []
        best.reserveCapacity(Self.maximumRows + 1)
        for entry in bucket where entry.keywordLength > fragmentLength {
            guard let tier = entry.tier(for: typed) else { continue }
            let ranked = Ranked(tier: tier, entry: entry)
            if best.count == Self.maximumRows, let last = best.last, !ranked.precedes(last) { continue }
            best.insert(ranked, at: best.firstIndex { ranked.precedes($0) } ?? best.endIndex)
            if best.count > Self.maximumRows { best.removeLast() }
        }
        return best.map(\.entry.candidate)
    }

    private mutating func publish(fragment: String, triggerOffset: Int, rows: [Candidate], highlight: Int) {
        if let current = suggestions, current.fragment == fragment, current.triggerOffset == triggerOffset,
            current.rows == rows, current.highlight == highlight
        {
            return
        }
        generation &+= 1
        suggestions = Suggestions(
            fragment: fragment, triggerOffset: triggerOffset, rows: rows, highlight: highlight,
            generation: generation)
    }

    private mutating func publishNothing() {
        guard suggestions != nil else { return }
        generation &+= 1
        suggestions = nil
    }

    private static func fragment(
        in buffer: String, triggers: Dictionary<Character, [Entry]>.Keys
    ) -> (String, Int)? {
        guard let last = buffer.last, !last.isWhitespace else { return nil }
        let wordStart = buffer.lastIndex(where: \.isWhitespace).map(buffer.index(after:)) ?? buffer.startIndex
        let word = buffer[wordStart...]
        guard let trigger = word.first, triggers.contains(trigger),
            word.count - 1 >= minimumTypedLength
        else { return nil }
        return (String(word), buffer.distance(from: buffer.startIndex, to: wordStart))
    }

    // The listener trims a full buffer from the front; a trigger keeps its offset through that.
    private static func charactersDropped(from previous: String, toReach next: String) -> Int {
        if next.starts(with: previous) || previous.starts(with: next) { return 0 }
        guard next.count >= SnippetKeywordPolicy.maximumBufferLength else { return previous.count }
        return (1...previous.count).first { next.starts(with: previous.dropFirst($0)) } ?? previous.count
    }

    private struct Ranked {
        let tier: Int
        let entry: Entry

        func precedes(_ other: Ranked) -> Bool {
            if tier != other.tier { return tier < other.tier }
            if entry.keywordLength != other.entry.keywordLength {
                return entry.keywordLength < other.entry.keywordLength
            }
            if entry.sortName != other.entry.sortName { return entry.sortName < other.entry.sortName }
            if entry.candidate.keyword != other.entry.candidate.keyword {
                return entry.candidate.keyword < other.entry.candidate.keyword
            }
            return entry.candidate.id < other.entry.candidate.id
        }
    }

    private struct Entry: Sendable {
        let candidate: Candidate
        let trigger: Character?
        let keywordLength: Int
        let body: String
        let nameWords: [Substring]
        let sortName: String

        init?(_ candidate: Candidate) {
            guard let first = candidate.keyword.first else { return nil }
            self.candidate = candidate
            trigger = first.isLetter || first.isNumber ? nil : first
            keywordLength = candidate.keyword.count
            body = candidate.keyword.dropFirst().lowercased()
            sortName = candidate.name.lowercased()
            nameWords = Self.wordSuffixes(of: sortName)
        }

        func tier(for typed: String) -> Int? {
            if body.starts(with: typed) { return 0 }
            if body.indices.contains(where: { body[$0...].starts(with: typed) }) { return 1 }
            if nameWords.contains(where: { $0.starts(with: typed) }) { return 2 }
            return nil
        }

        private static func wordSuffixes(of name: String) -> [Substring] {
            var suffixes: [Substring] = []
            var previousIsWordCharacter = false
            for index in name.indices {
                let isWordCharacter = name[index].isLetter || name[index].isNumber
                if isWordCharacter, !previousIsWordCharacter { suffixes.append(name[index...]) }
                previousIsWordCharacter = isWordCharacter
            }
            return suffixes
        }
    }
}
