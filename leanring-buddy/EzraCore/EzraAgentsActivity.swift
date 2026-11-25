//
//  EzraAgentsActivity.swift
//  leanring-buddy
//
//  Foundation-only: turns what Ezra's agents report (the steps from the event stream, the status)
//  into the short lowercase words the notch pill and the agents tab show. Plain sentences, no ids,
//  no codes, no call counts: Sam wants the agents to read like people, not like a log.
//
//  Kept out of the app target so the offline checks can test every word without a network.
//

import Foundation

nonisolated enum EzraAgentsStepWords {
    /// The words for one step, or nil for a step that is not worth showing (the end of a model
    /// call, or a kind this version does not know yet; the next known step will say more).
    static func words(for event: EzraAgentsEvent) -> String? {
        let details = event.stringDetails
        switch event.kind {
        case "intake_routed":
            return "ezra read your request"
        case "code_joe_started":
            return "code joe picked it up"
        case "model_call_started":
            return wordsForAgentAtWork(department: details["department"], operation: details["operation"])
        case "plan_ready":
            return "code joe made a plan"
        case "tester_done":
            return "tester wrote the tests"
        case "builder_done":
            return "builder finished the code"
        case "checks_ran":
            // `passed` is a true/false value, which the decoding leaves out of the text details, so
            // the exit codes of the test run and the linter say it: 0 for both means all passed.
            guard let pytestExit = details["pytest_exit"] else { return "the checks ran" }
            return pytestExit == "0" && (details["ruff_exit"] ?? "0") == "0" ? "the checks passed" : "some checks failed"
        case "packaged":
            return "the work is packaged for review"
        case "review_requested":
            return "guardian was asked to review"
        case "reviewed":
            switch details["verdict"] {
            case "PASS": return "guardian approved it"
            case "REVISE": return "guardian sent it back to fix"
            case "BLOCK": return "guardian stopped it"
            default: return "guardian reviewed it"
            }
        case "delivered":
            return "done"
        case "budget_hold":
            return "waiting for your ok to spend more"
        case "hold_answered":
            return "your answer is in"
        case "run_resumed":
            return "picked up where it left off"
        case "lessons_learned":
            return "learner took notes"
        default:
            return nil
        }
    }

    private static func wordsForAgentAtWork(department: String?, operation: String?) -> String? {
        switch department {
        case "ezra": return "ezra is reading your request"
        case "code_joe":
            return operation == "code_joe.plan" ? "code joe is planning" : "code joe is deciding"
        case "builder": return "builder is writing code"
        case "tester": return "tester is writing tests"
        case "guardian": return "guardian is reviewing"
        case "learner": return "learner is taking notes"
        default: return nil
        }
    }
}

/// What the notch pill should say about the agents when nothing else is happening.
nonisolated struct EzraStatusPillAgentsActivity: Equatable, Sendable {
    let word: String
    /// True while an agent is working: the pill shows the thinking dots. False for "waiting for
    /// you", which is a notice and has no moving picture.
    let isWorking: Bool

    /// nil when the agents are off, or idle with nothing waiting: the pill then stays hidden as
    /// before. Waiting for Sam comes first, because it is the one thing only he can move on.
    static func activity(
        status: EzraAgentsStatus?,
        latestStepWords: String?
    ) -> EzraStatusPillAgentsActivity? {
        guard let status else { return nil }
        if status.pendingApprovalCount > 0 {
            let word = status.pendingApprovalCount == 1
                ? "agents · 1 thing waiting for you"
                : "agents · \(status.pendingApprovalCount) things waiting for you"
            return EzraStatusPillAgentsActivity(word: word, isWorking: false)
        }
        if !status.runningTaskIds.isEmpty {
            let stepWords = latestStepWords?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let word = stepWords.isEmpty || stepWords == "done" ? "agents · working" : "agents · \(stepWords)"
            return EzraStatusPillAgentsActivity(word: word, isWorking: true)
        }
        return nil
    }
}

/// Plain words for a task's state in the agents tab.
nonisolated enum EzraAgentsTaskWords {
    static func statusWords(for task: EzraAgentsTaskSummary, isRunning: Bool) -> String {
        if isRunning { return "working on it" }
        switch task.status {
        case "done":
            switch task.verdict {
            case "PASS": return "done · guardian approved"
            case "REVISE": return "done · needs fixes"
            default: return "done"
            }
        case "created": return "ready to start"
        case "running": return "working on it"
        case "paused", "held": return "waiting for you"
        case "failed": return "stopped"
        default: return task.status
        }
    }

    /// "$0.075": three decimals, because one task costs a few cents.
    static func costWords(_ costUSD: Double) -> String {
        String(format: "$%.3f", costUSD)
    }

    /// What the agents tab says after Sam's request went to Ezra.
    static func askOutcomeWords(for reply: EzraAgentsAskReply, startedTask: Bool) -> String {
        switch reply.route {
        case .code:
            let title = reply.taskTitle ?? "the task"
            return startedTask ? "on it: \(title)" : "made a task, but it didn't start: \(title)"
        case .direct:
            return reply.answer ?? "ezra answered with nothing."
        case .unsupported:
            return reply.unsupportedReason.map { "ezra can't do that: \($0)" } ?? "ezra can't do that."
        }
    }

    static func failureWords(for failure: EzraAgentsActionFailure) -> String {
        switch failure {
        case .agentsAreOff:
            return EzraAgentsTabText.agentsOffText
        case .ezraRefused(_, let detail):
            return detail.map { "ezra said: \($0)" } ?? "ezra refused that."
        case .unreadableAnswer:
            return "ezra answered, but i couldn't read it."
        }
    }
}

nonisolated enum EzraAgentsTabText {
    static let agentsOffText = "ezra's agents are off. start them with `ezra ui` in the ezra folder."
    static let askPlaceholderText = "give the agents something to build or fix…"
    static let waitingSectionTitle = "waiting for you"
    static let stepsSectionTitle = "live steps"
    static let tasksSectionTitle = "recent tasks"
    static let nothingWaitingText = "nothing is waiting for you."
    static let noStepsYetText = "no steps yet. when an agent starts, each step shows here."
    static let openInBrowserText = "open in browser"
}

// MARK: - Stage 4: the spoken route to the agents

/// Decides whether spoken (or typed) words are work for Ezra's agents. Sam's decision (22 Nov
/// 2026): only words that start with Ezra's name and then a work verb ("ezra, build ...", "hey
/// ezra, fix ...") go to the agents. Everything else stays in today's fast loop, so questions about
/// the screen are never slowed down or turned into tasks by accident.
nonisolated enum EzraAgentsVoiceRoute {
    static let workVerbs: Set<String> = [
        "build", "fix", "add", "make", "create", "write", "implement", "refactor", "change", "update",
    ]
    /// Words allowed between the name and the verb ("ezra, please build ...", "ezra can you fix ...").
    static let politeFillerWords: Set<String> = ["please", "can", "could", "would", "you"]

    /// The request to hand to Ezra (the words after the name, as spoken), or nil when this is not
    /// work for the agents.
    static func workRequest(fromTranscript transcript: String, assistantName: String = EzraPersona.defaultAssistantName) -> String? {
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedTranscript = trimmedTranscript.lowercased()
        let cleanedAssistantName = assistantName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedAssistantName.isEmpty else { return nil }

        var nameLength: Int?
        for namePrefix in ["hey " + cleanedAssistantName, cleanedAssistantName] where lowercasedTranscript.hasPrefix(namePrefix) {
            let characterAfterName = lowercasedTranscript.dropFirst(namePrefix.count).first
            if characterAfterName == nil || characterAfterName == " " || characterAfterName == "," {
                nameLength = namePrefix.count
                break
            }
        }
        guard let nameLength else { return nil }

        let requestText = String(trimmedTranscript.dropFirst(nameLength))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.").union(.whitespacesAndNewlines))
        let requestWords = requestText.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        guard let firstWorkWord = requestWords.first(where: { !politeFillerWords.contains($0) }),
              workVerbs.contains(firstWorkWord) else { return nil }
        // "ezra, fix" alone says nothing about what to fix: that is a question for the fast loop.
        guard requestWords.count >= 3 else { return nil }
        return requestText
    }

    /// Stage 7 (Sam's decision of 22 Nov 2026): the agents see a screenshot only when Sam asks about
    /// what he is looking at. These words in the request are that ask.
    static let screenReferencePhrases = [
        "on my screen", "on the screen", "on screen", "this screen", "what i'm looking at",
        "what im looking at", "what i am looking at", "you can see", "look at this", "this page",
        "this window", "this error", "this design", "like this", "this one here",
    ]

    static func requestMentionsTheScreen(_ requestText: String) -> Bool {
        let lowercasedRequest = requestText.lowercased().replacingOccurrences(of: "’", with: "'")
        return screenReferencePhrases.contains { lowercasedRequest.contains($0) }
    }

    /// What Ezra says right away, before the agents have done anything.
    static let acknowledgementSentence = "on it. i'll tell you when the agents are done."
}

// MARK: - Stage 5: the result card

/// The card drawn on screen when a task finishes, written as the drawing tags the overlay already
/// understands, so it goes through the same parser and pen as every other card.
nonisolated enum EzraAgentsResultCard {
    static func drawTagText(taskTitle: String, statusWords: String, costUSD: Double) -> String {
        let title = "agents finished: " + tagSafe(taskTitle, maximumLength: 60)
        let detailRow = tagSafe(statusWords + " · cost " + EzraAgentsTaskWords.costWords(costUSD), maximumLength: 80)
        return "[CARD:\(title)] [ROW:text:\(detailRow)] [ROW:flow:code joe > builder + tester > guardian]"
    }

    /// What Ezra says when a task finishes.
    static func spokenSentence(taskTitle: String, statusWords: String) -> String {
        "the agents finished \(taskTitle.lowercased()). \(statusWords)."
    }

    /// Ezra's titles are data: brackets would end the tag early and colons would start a new field,
    /// so both are replaced before the text goes into a tag. Long titles are shortened.
    static func tagSafe(_ text: String, maximumLength: Int) -> String {
        var safeText = text
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: ":", with: " -")
            .replacingOccurrences(of: "|", with: "/")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if safeText.count > maximumLength {
            safeText = String(safeText.prefix(maximumLength - 1)) + "…"
        }
        return safeText
    }
}
