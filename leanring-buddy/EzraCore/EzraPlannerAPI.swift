//
//  EzraPlannerAPI.swift
//  leanring-buddy
//
//  Foundation-only half of the link to Ezra's Planner: the events, tasks and reminders that Ezra
//  (the Python project, `ezra ui` on http://127.0.0.1:8765) keeps for Sam, shared with Ezra Studio
//  and the `ezra plan` command. This file holds, as plain values the offline checks can test:
//  - which words are a plan ("remind me ...", "add ... to my planner", "i have ... on tuesday at 4"),
//  - the requests (`/api/plan` in Ezra's `src/ezra/api.py`), on the same local-only address rule as
//    the agents (`EzraAgentsAddress`),
//  - the tolerant decoding of Ezra's answers,
//  - the words the pill, the panel and the voice say.
//
//  Ezra's own parser reads the date and time. Clicker sends Sam's words as he said or typed them;
//  it only takes off the command around them (the name, "add ... to my planner", "i have") and the
//  end punctuation speech recognition adds. Nothing here calls a model.
//
//  Everything Ezra sends back is data: shown and spoken, never followed as an instruction.
//

import Foundation

// MARK: - Which words are a plan

nonisolated struct EzraPlanIntentMatch: Equatable, Sendable {
    nonisolated enum Form: Equatable, Sendable {
        /// "remind me to call mom tomorrow", "remind me dentist tuesday 4pm": sent with "remind me",
        /// which Ezra's parser reads (a reminder, or an event for "remind me i have ...").
        case remindMe
        /// "add the dentist on tuesday at 4 to my planner": the words between are sent.
        case addToPlanner
        /// "i have the dentist on tuesday at 4": sent without "i have".
        case iHave
    }

    let planText: String
    let form: Form
}

/// A closed grammar, like the quick commands: a wrong match would put something in Sam's planner he
/// did not ask for, so every doubt goes on to the agents route or the model, unchanged.
nonisolated enum EzraPlanIntent {
    static let maximumWordCount = 24
    static let minimumPlanWordCount = 1

    /// Any of these words anywhere means a question, a joined request or a request for words: the
    /// model gets it ("remind me how to undo", "remind me to call mom and book a table").
    static let refusedWords: Set<String> = EzraSimpleCommandWords.refusedWords

    static let plannerNouns = ["planner", "calendar", "plan", "schedule", "agenda", "diary"]

    /// "i have an error on line 4" is not an appointment, even with a number in it.
    static let notAnAppointmentWords: Set<String> = [
        "error", "errors", "bug", "bugs", "issue", "issues", "problem", "problems", "question", "questions",
        "idea", "ideas", "file", "files", "line", "lines", "function", "test", "tests", "warning", "crash",
    ]

    /// "remind me in 10 minutes" is a timer, which the existing actions already do well.
    private static let shortRelativeTimePattern = #"\bin\s+(\d+|a|an|one|two|three|four|five|ten|twenty|thirty|half an?)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?)\b"#

    /// A day or a time in the words: the cue that "add ..." or "i have ..." is a plan.
    private static let dateOrTimeCuePatterns = [
        #"\b(today|tonight|tomorrow|tmrw|noon|midday|midnight)\b"#,
        #"\b(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#,
        #"\b\d{1,2}(:\d{2})?\s*(am|pm|a\.m\.|p\.m\.)(?![a-z])"#,
        #"\bat\s+\d{1,2}(:\d{2})?\b"#,
        #"\b\d{1,2}:\d{2}\b"#,
        #"\b\d{4}-\d{2}-\d{2}\b"#,
        #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(st|nd|rd|th)?\b"#,
        #"\b\d{1,2}(st|nd|rd|th)?\s+(of\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)"#,
    ]

    /// The plan in the transcript, or nil when it is not one (then nothing changes for the turn).
    static func match(transcript: String, assistantName: String = EzraPersona.defaultAssistantName) -> EzraPlanIntentMatch? {
        guard var text = textWithoutPrefixAndEndPunctuation(transcript, assistantName: assistantName) else { return nil }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        let lowercasedText = text.lowercased()
        // Every cut below is made on the lowercase copy and applied to the original by position, so
        // the two must line up character for character (they do for every Latin script).
        guard lowercasedText.count == text.count else { return nil }

        let wordTokens = tokens(of: lowercasedText)
        guard wordTokens.count <= maximumWordCount,
              !wordTokens.contains(where: { refusedWords.contains($0) }) else { return nil }

        if lowercasedText.hasPrefix("remind me ") {
            let rest = String(lowercasedText.dropFirst("remind me ".count))
            let restTokens = tokens(of: rest)
            guard restTokens.count >= 1,
                  !matches(shortRelativeTimePattern, in: rest) else { return nil }
            // "remind me about it" or "remind me to do that" names nothing to plan.
            let vagueObjects: Set<String> = ["it", "that", "this", "them", "me"]
            if restTokens.count <= 2, restTokens.allSatisfy({ vagueObjects.contains($0) || ["to", "about", "of", "do"].contains($0) }) {
                return nil
            }
            return EzraPlanIntentMatch(planText: text, form: .remindMe)
        }

        let nouns = plannerNouns.joined(separator: "|")
        let addPattern = #"^(?:add|put|pop|schedule|stick)\s+(.+?)\s+(?:to|on|in|into|onto)\s+(?:my|the)\s+(?:"# + nouns + #")$"#
        if let innerRange = firstCaptureRange(addPattern, in: lowercasedText) {
            let inner = String(lowercasedText[innerRange])
            guard hasDateOrTimeCue(inner) else { return nil }
            return EzraPlanIntentMatch(planText: String(text[innerRange]).trimmingCharacters(in: .whitespaces), form: .addToPlanner)
        }

        let iHavePattern = #"^(?:i\s+have|i've\s+got|i\s+have\s+got|i\s+got|i've)\s+(.+)$"#
        if let innerRange = firstCaptureRange(iHavePattern, in: lowercasedText) {
            let inner = String(lowercasedText[innerRange])
            let innerTokens = tokens(of: inner)
            guard let firstInnerWord = innerTokens.first, firstInnerWord != "to", firstInnerWord != "been",
                  !innerTokens.contains(where: { notAnAppointmentWords.contains($0) }),
                  hasDateOrTimeCue(inner) else { return nil }
            return EzraPlanIntentMatch(planText: String(text[innerRange]).trimmingCharacters(in: .whitespaces), form: .iHave)
        }
        return nil
    }

    static func hasDateOrTimeCue(_ lowercasedText: String) -> Bool {
        dateOrTimeCuePatterns.contains { matches($0, in: lowercasedText) }
    }

    /// One polite prefix ("ezra,", "hey ezra", "please", "can you") off the front and the end
    /// punctuation off the end, with the original letters and spacing kept.
    private static func textWithoutPrefixAndEndPunctuation(_ transcript: String, assistantName: String) -> String? {
        var text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\n"), !text.contains("?") else { return nil }
        while let lastCharacter = text.last, ".!,;".contains(lastCharacter) {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        let lowercasedText = text.lowercased()
        guard lowercasedText.count == text.count else { return nil }
        if let afterPrefix = EzraSimpleCommandWords.textAfterOnePolitePrefix(lowercasedText, assistantName: assistantName) {
            let trimmedAfterPrefix = afterPrefix.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            guard !trimmedAfterPrefix.isEmpty else { return nil }
            return String(text.suffix(trimmedAfterPrefix.count))
        }
        return text.isEmpty ? nil : text
    }

    private static func tokens(of lowercasedText: String) -> [String] {
        lowercasedText.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func firstCaptureRange(_ pattern: String, in text: String) -> Range<String.Index>? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let result = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              result.numberOfRanges > 1 else { return nil }
        return Range(result.range(at: 1), in: text)
    }
}

// MARK: - When Ezra is not running

/// What a plan turn does, from whether Ezra answered its last status read (`nil`: not read yet, so
/// the add is tried and its answer decides).
nonisolated enum EzraPlannerOfflineDecision: Equatable, Sendable {
    case sendToPlanner
    /// A plan with a day or a time while Ezra is off: saved nowhere, and Ezra says so (Sam's decision
    /// of 30 Nov 2026), so it can't end up in Apple Reminders instead.
    case sayEzraIsNotRunning
    /// A plan with no day or time while Ezra is off ("remind me to call mom"): the model, as before.
    case goOnToTheModel

    static func decide(planMatch: EzraPlanIntentMatch, isEzraRunning: Bool?) -> EzraPlannerOfflineDecision {
        if isEzraRunning != false { return .sendToPlanner }
        return EzraPlanIntent.hasDateOrTimeCue(planMatch.planText.lowercased()) ? .sayEzraIsNotRunning : .goOnToTheModel
    }
}

// MARK: - Requests

nonisolated enum EzraPlannerRequests {
    /// What Clicker puts in a plan item's `source`, so Ezra Studio can say "from Clicker".
    static let sourceName = "clicker"

    /// Items dated from `startDay` for `days` days (and undated ones), with their clashes.
    static func plan(startDay: String, days: Int) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .get, path: "/api/plan", queryItems: [
            URLQueryItem(name: "start", value: startDay),
            URLQueryItem(name: "days", value: String(min(max(days, 1), 366))),
        ], jsonBody: nil)
    }

    static let clashes = EzraAgentsRequest(method: .get, path: "/api/plan/clashes", queryItems: [], jsonBody: nil)

    /// The words go as they are: Ezra's parser reads the day and time and keeps the title as given.
    static func add(planText: String) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .post, path: "/api/plan", queryItems: [],
                          jsonBody: EzraAgentsRequest.encodedJSONObject(["text": planText, "source": sourceName]))
    }

    static func setDone(itemId: String, done: Bool) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .patch, path: "/api/plan/\(EzraAgentsRequest.pathSafe(itemId))", queryItems: [],
                          jsonBody: EzraAgentsRequest.encodedJSONObject(["done": done]))
    }

    static func remove(itemId: String) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .delete, path: "/api/plan/\(EzraAgentsRequest.pathSafe(itemId))", queryItems: [], jsonBody: nil)
    }
}

// MARK: - Answers

nonisolated struct EzraPlanItem: Equatable, Sendable {
    let id: String
    let kind: String
    /// Exactly as Ezra stored it: never cleaned up, capitalised or shortened here.
    let title: String
    /// "2026-12-01", the local day.
    let day: String?
    /// "16:00:00", local wall-clock time.
    let start: String?
    let end: String?
    let isDone: Bool
    let source: String
}

nonisolated struct EzraPlanClash: Equatable, Sendable {
    let firstItemId: String
    let firstTitle: String
    let secondItemId: String
    let secondTitle: String
    let day: String
    /// The overlap window.
    let start: String
    let end: String
}

nonisolated struct EzraPlanSnapshot: Equatable, Sendable {
    let items: [EzraPlanItem]
    let clashes: [EzraPlanClash]
}

/// What Ezra said after an add: the item it saved and the clashes it makes.
nonisolated struct EzraPlanSaved: Equatable, Sendable {
    let item: EzraPlanItem
    let clashes: [EzraPlanClash]
}

nonisolated enum EzraPlannerDecoding {
    static func snapshot(from data: Data) -> EzraPlanSnapshot? {
        guard let object = jsonObject(data), let rawItems = object["items"] as? [Any] else { return nil }
        let rawClashes = object["clashes"] as? [Any] ?? []
        return EzraPlanSnapshot(items: rawItems.compactMap(item(from:)), clashes: rawClashes.compactMap(clash(from:)))
    }

    static func clashes(from data: Data) -> [EzraPlanClash]? {
        guard let rawClashes = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        return rawClashes.compactMap(clash(from:))
    }

    static func saved(from data: Data) -> EzraPlanSaved? {
        guard let object = jsonObject(data), let savedItem = item(from: object["item"] as Any) else { return nil }
        return EzraPlanSaved(item: savedItem, clashes: (object["clashes"] as? [Any] ?? []).compactMap(clash(from:)))
    }

    static func removedItem(from data: Data) -> EzraPlanItem? {
        guard let object = jsonObject(data) else { return nil }
        return item(from: object["removed"] as Any)
    }

    static func errorDetail(from data: Data) -> String? {
        guard let detail = jsonObject(data)?["detail"] as? String, !detail.isEmpty else { return nil }
        return detail
    }

    static func item(from value: Any) -> EzraPlanItem? {
        guard let object = value as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty,
              let title = object["title"] as? String else { return nil }
        return EzraPlanItem(
            id: id,
            kind: object["kind"] as? String ?? "task",
            title: title,
            day: object["date"] as? String,
            start: object["start"] as? String,
            end: object["end"] as? String,
            isDone: (object["done"] as? Bool) ?? false,
            source: object["source"] as? String ?? "you"
        )
    }

    static func clash(from value: Any) -> EzraPlanClash? {
        guard let object = value as? [String: Any],
              let first = item(from: object["first"] as Any),
              let second = item(from: object["second"] as Any),
              let day = object["date"] as? String,
              let start = object["start"] as? String,
              let end = object["end"] as? String else { return nil }
        return EzraPlanClash(firstItemId: first.id, firstTitle: first.title, secondItemId: second.id,
                             secondTitle: second.title, day: day, start: start, end: end)
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// MARK: - Words

nonisolated enum EzraPlannerWords {
    /// "16:00:00" -> "16:00"
    static func clockText(_ time: String?) -> String? {
        guard let time, time.count >= 5 else { return nil }
        return String(time.prefix(5))
    }

    /// The local day as Ezra stores it: "2026-12-01".
    static func isoDay(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "today", "tomorrow", or "tue 1 dec", from Ezra's day text.
    static func dayWords(_ day: String, today: Date, calendar: Calendar = .current) -> String {
        let todayText = isoDay(today, calendar: calendar)
        if day == todayText { return "today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), day == isoDay(tomorrow, calendar: calendar) {
            return "tomorrow"
        }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return day }
        let weekdayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let weekday = weekdayNames[(calendar.component(.weekday, from: date) - 1) % 7]
        return "\(weekday) \(parts[2]) \(monthNames[(parts[1] - 1) % 12])"
    }

    /// "tue 1 dec 16:00", "tomorrow", or nil for an item with no day.
    static func whenWords(_ item: EzraPlanItem, today: Date, calendar: Calendar = .current) -> String? {
        guard let day = item.day else { return nil }
        let dayText = dayWords(day, today: today, calendar: calendar)
        guard let startText = clockText(item.start) else { return dayText }
        return "\(dayText) \(startText)"
    }

    /// The pill and the panel after an add: "added: the dentist, tue 1 dec 16:00". The title is
    /// shown as Ezra stored it.
    static func addedNotice(_ saved: EzraPlanSaved, today: Date, calendar: Calendar = .current) -> String {
        guard let when = whenWords(saved.item, today: today, calendar: calendar) else { return "added: \(saved.item.title)" }
        return "added: \(saved.item.title), \(when)"
    }

    /// "clashes with karate, 16:30–17:00", from the side of the item just added.
    static func clashNotice(_ clash: EzraPlanClash, aboutItemId: String) -> String {
        let otherTitle = clash.firstItemId == aboutItemId ? clash.secondTitle : clash.firstTitle
        return "clashes with \(otherTitle), \(clockText(clash.start) ?? clash.start)–\(clockText(clash.end) ?? clash.end)"
    }

    /// What the voice says: short, with the clash if there is one.
    static func spokenSentence(_ saved: EzraPlanSaved) -> String {
        guard let firstClash = saved.clashes.first else { return "added to your planner." }
        let otherTitle = firstClash.firstItemId == saved.item.id ? firstClash.secondTitle : firstClash.firstTitle
        return "added to your planner. it clashes with \(otherTitle)."
    }

    static let ezraIsOffNotice = "ezra isn't running. start it to use the planner."
    /// Sam's words of 30 Nov 2026, for a plan said while Ezra is not running (pill and voice).
    static let ezraIsNotRunningSentence = "Ezra isn't running, so I didn't save that. Open Ezra Studio and try again."
    static let noAnswerNotice = "ezra didn't answer. check ezra studio before adding it again."
    static let offlineHint = "ezra offline"
    static let undoneNotice = "removed from your planner."

    /// The next thing today that is not done and has not started yet, by start time. Items without a
    /// time are left out: "next" means something at a time.
    static func nextUpToday(_ items: [EzraPlanItem], now: Date, calendar: Calendar = .current) -> EzraPlanItem? {
        let todayText = isoDay(now, calendar: calendar)
        let nowParts = calendar.dateComponents([.hour, .minute], from: now)
        let nowClock = String(format: "%02d:%02d", nowParts.hour ?? 0, nowParts.minute ?? 0)
        return items
            .filter { $0.day == todayText && !$0.isDone }
            .compactMap { item -> (String, EzraPlanItem)? in
                guard let startText = clockText(item.start), startText >= nowClock else { return nil }
                return (startText, item)
            }
            .sorted { $0.0 < $1.0 }
            .first?.1
    }

    /// The panel's line: "next · 16:00 the dentist".
    static func nextUpLine(_ item: EzraPlanItem) -> String {
        "next · \(clockText(item.start) ?? "") \(item.title)"
    }

    /// True when anything today clashes.
    static func hasClashToday(_ clashes: [EzraPlanClash], now: Date, calendar: Calendar = .current) -> Bool {
        let todayText = isoDay(now, calendar: calendar)
        return clashes.contains { $0.day == todayText }
    }
}
