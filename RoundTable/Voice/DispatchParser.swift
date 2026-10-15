import Foundation

/// Turns a spoken command into actions with fixed phrases: instant and predictable. Messages to agents
/// are passed on as the Chief said them (the agents understand them; nothing gets rewritten or invented).
nonisolated enum DispatchParser {
    enum Action: Equatable {
        case send(agents: [String], message: String)
        case open([String])
        case close([String])
        case stop([String])
        case status([String])        // empty = everyone
        /// A new agent: project and subscription as spoken (matched against the real ones), role and a
        /// first task optional.
        case create(name: String, project: String?, subscription: String?, role: String, message: String?)
    }

    /// "Create an agent called Leo in Garage", "new agent Leo in Garage on Claude": the instant version of
    /// agent creation (the brain handles anything worded differently).
    static func parseCreate(_ raw: String) -> Action? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        guard let m = text.firstMatch(of: /(?i)^(?:please\s+)?(?:create|add|make|new)\s+(?:a\s+|an\s+)?(?:new\s+)?agent\s+(?:called\s+|named\s+)?([A-Za-zÀ-ÿ][\wÀ-ÿ'-]*)(?:\s+in\s+(?:the\s+)?(.+?))?(?:\s+(?:on|using)\s+(?:the\s+)?(.+?))?$/) else { return nil }
        let project = m.2.map { String($0).replacingOccurrences(of: #"\s+project$"#, with: "", options: .regularExpression) }
        let subscription = m.3.map { String($0).replacingOccurrences(of: #"\s+(subscription|plan)$"#, with: "", options: .regularExpression) }
        return .create(name: String(m.1).capitalizedFirst, project: project, subscription: subscription, role: "", message: nil)
    }

    static func parse(_ raw: String, roster: [String]) -> [Action]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
        // Spoken fillers before the actual command: "Hey Dispatch, can you…", "OK so please…".
        let filler = #"^(hey|hi|hello|ok|okay|so|um|uh|alright|all right|dispatch|central|please|can you|could you|would you|i want you to)\b[,\s]*"#
        while let range = text.range(of: filler, options: [.regularExpression, .caseInsensitive]) { text.removeSubrange(range) }
        guard !text.isEmpty else { return nil }
        let clauses = splitClauses(text)
        var actions: [Action] = []
        for clause in clauses {
            guard let action = parseClause(clause, roster: roster) else { return nil }
            actions.append(action)
        }
        return actions.isEmpty ? nil : actions
    }

    // MARK: Clauses

    private static let verbs = ["open", "close", "stop", "tell", "show", "hide", "bring up", "put away", "halt", "have", "ask", "get"]

    /// "close Rick and open Luisa" → two clauses; "Rick and Ana, pull main" stays one.
    private static func splitClauses(_ text: String) -> [String] {
        var clauses: [String] = []
        var rest = text
        while let range = rest.range(of: #",?\s+(and\s+)?then\s+|,?\s+and\s+(?=(open|close|stop|tell|show|hide|bring up|put away|halt|have|ask|get)\b)"#,
                                     options: [.regularExpression, .caseInsensitive]) {
            clauses.append(String(rest[..<range.lowerBound]))
            rest = String(rest[range.upperBound...])
        }
        clauses.append(rest)
        return clauses.map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }.filter { !$0.isEmpty }
    }

    private static func parseClause(_ clause: String, roster: [String]) -> Action? {
        let lower = clause.lowercased()
        func after(_ prefixes: [String]) -> String? {
            for p in prefixes where lower.hasPrefix(p + " ") { return String(clause.dropFirst(p.count + 1)) }
            return nil
        }

        // Everyone's status.
        let everyone = ["status", "status report", "sitrep", "report", "how's everyone", "how is everyone",
                        "how's everybody", "how is everybody", "what's everyone doing", "what is everyone doing",
                        "what's everybody doing", "who needs me", "any updates", "updates"]
        if everyone.contains(where: { lower == $0 || lower.hasPrefix($0 + " ") }) { return .status([]) }

        if let rest = after(["open", "show", "bring up", "pull up"]), let names = names(rest, roster: roster, whole: true) {
            return .open(names)
        }
        if let rest = after(["close", "hide", "dismiss"]), let names = names(rest, roster: roster, whole: true) {
            return .close(names)
        }
        if lower.hasPrefix("put "), lower.hasSuffix(" away"),
           let names = names(String(clause.dropFirst(4).dropLast(5)), roster: roster, whole: true) {
            return .close(names)
        }
        if let rest = after(["put away"]), let names = names(rest, roster: roster, whole: true) { return .close(names) }
        if let rest = after(["stop", "halt", "cancel"]), let names = names(rest, roster: roster, whole: true) {
            return .stop(names)
        }

        // One agent's status: "what does Ana want", "what's Rick doing", "status on Leo", "is Leo done", "how's Ana".
        for pattern in [#"^what (does|did) (?<n>.+?) (want|need|say|ask)( for)?$"#,
                        #"^what('s| is) (?<n>.+?) (doing|up to|working on|stuck on|asking|waiting on|waiting for)$"#,
                        #"^(status|update) (on|of|for) (?<n>.+)$"#,
                        #"^(is|has) (?<n>.+?) (done|finished|ready|busy|working)$"#,
                        #"^how('s| is) (?<n>.+?)( doing| going)?$"#,
                        #"^check (on )?(?<n>.+)$"#] {
            if let n = capture(pattern, in: clause), let names = names(n, roster: roster, whole: true) { return .status(names) }
        }

        // "I need Rick to …", "let Rick know …", "Rick needs to …".
        if let m = capture(#"^(i|we) (need|want|would like) (?<n>.+)$"#, in: clause),
           let (names, rest) = leadingNames(m, roster: roster),
           let msg = rest.range(of: #"^to\s+"#, options: [.regularExpression, .caseInsensitive]).map({ String(rest[$0.upperBound...]) }),
           !msg.isEmpty {
            return .send(agents: names, message: msg)
        }
        if let m = capture(#"^let (?<n>.+)$"#, in: clause), let (names, rest) = leadingNames(m, roster: roster) {
            let msg = rest.replacingOccurrences(of: #"^know( that)?\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            if !msg.isEmpty { return .send(agents: names, message: msg) }
        }

        // "tell Rick to …", "tell Rick …", "have/get/ask Rick (to) …".
        for verbs in [["tell"], ["have", "get", "ask"]] {
            if let rest = after(verbs), let (names, message) = leadingNames(rest, roster: roster) {
                let msg = message.replacingOccurrences(of: #"^(to|that)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
                if !msg.isEmpty { return .send(agents: names, message: msg) }
            }
        }

        // "Rick, run the tests" / "Rick and Ana pull main" / "Dispatch, tell…" is handled above.
        if let (names, message) = leadingNames(clause, roster: roster), !message.isEmpty {
            return .send(agents: names, message: message)
        }
        return nil
    }

    // MARK: Names

    /// Agent names at the start of the text ("Rick", "Rick and Ana", "Rick, Ana and Leo"), and what follows.
    private static func leadingNames(_ text: String, roster: [String]) -> ([String], String)? {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var names: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index].trimmingCharacters(in: .punctuationCharacters)
            if word.lowercased() == "and", !names.isEmpty { index += 1; continue }
            guard let name = match(word, roster: roster) else { break }
            names.append(name)
            index += 1
            if words[index - 1].hasSuffix(",") || words[index - 1].hasSuffix(":") {
                // "Rick, run…" ends the name list unless another name follows ("Rick, Ana and Leo").
                if index < words.count, match(words[index].trimmingCharacters(in: .punctuationCharacters), roster: roster) == nil { break }
            }
        }
        guard !names.isEmpty else { return nil }
        let message = words[index...].joined(separator: " ").trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ",:")))
        return (names, message)
    }

    /// The whole text must be names ("Rick", "Rick and Ana").
    private static func names(_ text: String, roster: [String], whole: Bool) -> [String]? {
        let parts = text.replacingOccurrences(of: #"\s+and\s+|\s*,\s*"#, with: "|", options: .regularExpression)
            .split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) }
            .map { $0.replacingOccurrences(of: #"^(the |agent |card )"#, with: "", options: [.regularExpression, .caseInsensitive]) }
            .map { $0.replacingOccurrences(of: #"('s)? card$"#, with: "", options: [.regularExpression, .caseInsensitive]) }
            .filter { !$0.isEmpty }
        let matched = parts.compactMap { match($0, roster: roster) }
        return !matched.isEmpty && matched.count == parts.count ? matched : nil
    }

    /// Exact, case/accent-insensitive, or within one letter (speech misspellings like "Roberta" → "Roberto").
    static func match(_ word: String, roster: [String]) -> String? {
        let w = sound(word)
        guard w.count >= 2 else { return nil }
        if let exact = roster.first(where: { sound($0) == w }) { return exact }
        guard w.count >= 4 else { return nil }
        let close = roster.filter { distance(sound($0), w) <= 1 }
        return close.count == 1 ? close[0] : nil
    }

    /// How a name sounds, roughly: so speech spellings match ("Sophia" = "Sofia", "Matteo" = "Mateo",
    /// "Louisa" = "Luisa", "Ricky" ≈ "Rick").
    static func sound(_ name: String) -> String {
        var s = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter(\.isLetter)
        for (from, to) in [("ph", "f"), ("th", "t"), ("ck", "k"), ("qu", "k"), ("ou", "u"), ("y", "i"), ("z", "s"), ("v", "b")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        // Collapse doubled letters ("Matteo" → "mateo").
        var out = ""
        for ch in s where out.last != ch { out.append(ch) }
        return out
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(withName: "n"), in: text) else { return nil }
        return String(text[r])
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = a[i - 1] == b[j - 1] ? previous[j - 1] : min(previous[j - 1], previous[j], current[j - 1]) + 1
            }
            previous = current
        }
        return previous[b.count]
    }
}

extension String {
    nonisolated var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
