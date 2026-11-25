//
//  EzraAgentsMonitor.swift
//  leanring-buddy
//
//  Keeps an up-to-date picture of Ezra's agents for the notch pill and the agents tab: whether
//  Ezra is running, what is waiting for Sam, the recent tasks, and each step as it happens.
//
//  How it stays current: a cheap status read every few seconds (local, no model call). When Ezra is
//  up, it also holds the live step stream open; a new step, or a change in the status, refreshes the
//  task and approval lists. When Ezra is off, the stream closes and the pill shows nothing about the
//  agents; the tab says how to start them.
//
//  Actions (give the agents work, approve, reject) go through `EzraAgentsClient`. Every word shown
//  comes from `EzraCore/EzraAgentsActivity.swift`. Ezra's text is data: shown, never followed.
//

import Combine
import Foundation

@MainActor
final class EzraAgentsMonitor: ObservableObject {
    /// nil until the first status read has answered or failed.
    @Published private(set) var isEzraRunning: Bool?
    @Published private(set) var status: EzraAgentsStatus?
    @Published private(set) var pendingApprovals: [EzraAgentsApproval] = []
    @Published private(set) var recentTasks: [EzraAgentsTaskSummary] = []
    /// The newest steps first, as words. At most `maximumStepsKept`.
    @Published private(set) var recentSteps: [EzraAgentsShownStep] = []
    /// The latest step's words per task, for the pill.
    @Published private(set) var latestStepWordsByTaskId: [String: String] = [:]
    /// Approvals whose answer is on its way, so their buttons can't be pressed twice.
    @Published private(set) var approvalIdsBeingAnswered: Set<String> = []
    @Published private(set) var isSendingRequest = false
    /// The last thing an action said ("on it: add a word count"), shown under the ask field.
    @Published private(set) var lastActionOutcomeText: String?
    @Published var draftRequestText = ""

    /// Called for each step that ends a task (`delivered`), with its title, so later stages can
    /// speak the result and draw the result card.
    var taskFinishedHandler: ((_ taskId: String, _ taskTitle: String) -> Void)?

    static let statusPollIntervalSeconds: UInt64 = 4
    static let maximumStepsKept = 30
    static let recentTaskLimit = 8

    let client: EzraAgentsClient
    private var statusPollTask: Task<Void, Never>?
    private var eventStreamTask: Task<Void, Never>?
    private var lastSeenEventId: Int?

    init(client: EzraAgentsClient = EzraAgentsClient()) {
        self.client = client
    }

    /// The words the pill shows about the agents, or nil when there is nothing to say.
    var pillActivity: EzraStatusPillAgentsActivity? {
        guard isEzraRunning == true else { return nil }
        let runningTaskId = status?.runningTaskIds.first
        let latestStepWords = runningTaskId.flatMap { latestStepWordsByTaskId[$0] }
        return EzraStatusPillAgentsActivity.activity(status: status, latestStepWords: latestStepWords)
    }

    func start() {
        guard statusPollTask == nil else { return }
        statusPollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(nanoseconds: Self.statusPollIntervalSeconds * 1_000_000_000)
            }
        }
    }

    func stop() {
        statusPollTask?.cancel()
        statusPollTask = nil
        eventStreamTask?.cancel()
        eventStreamTask = nil
    }

    // MARK: - Actions

    /// Hands the draft to Ezra. A request that becomes a task is started at once, because typing
    /// it here is the ask: "build this". A direct answer or a "can't do that" is shown in place.
    func sendDraftRequest() {
        let requestText = draftRequestText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestText.isEmpty, !isSendingRequest else { return }
        isSendingRequest = true
        lastActionOutcomeText = "sending to ezra…"
        Task {
            let outcomeText = await askAndStart(requestText: requestText)
            isSendingRequest = false
            lastActionOutcomeText = outcomeText
            if !outcomeText.hasPrefix("ezra's agents are off") {
                draftRequestText = ""
            }
            await refreshListsNow()
        }
    }

    /// Asks Ezra and starts the task it makes. Returns the words to show or speak. Also used by the
    /// voice route (stage 4).
    func askAndStart(requestText: String, screenshot: EzraAgentsScreenshot? = nil) async -> String {
        switch await client.ask(requestText: requestText, screenshot: screenshot) {
        case .failure(let failure):
            return EzraAgentsTaskWords.failureWords(for: failure)
        case .success(let reply):
            guard reply.route == .code, let createdTaskId = reply.createdTaskId else {
                return EzraAgentsTaskWords.askOutcomeWords(for: reply, startedTask: false)
            }
            let runResult = await client.runTask(taskId: createdTaskId)
            if case .failure(let failure) = runResult {
                return EzraAgentsTaskWords.askOutcomeWords(for: reply, startedTask: false) + " (" + EzraAgentsTaskWords.failureWords(for: failure) + ")"
            }
            return EzraAgentsTaskWords.askOutcomeWords(for: reply, startedTask: true)
        }
    }

    func answer(_ approval: EzraAgentsApproval, approved: Bool) {
        guard !approvalIdsBeingAnswered.contains(approval.approvalId) else { return }
        approvalIdsBeingAnswered.insert(approval.approvalId)
        Task {
            let result = await client.answerApproval(approvalId: approval.approvalId, approved: approved)
            approvalIdsBeingAnswered.remove(approval.approvalId)
            switch result {
            case .success:
                lastActionOutcomeText = approved ? "approved. the agents carry on." : "rejected. the agents stop there."
            case .failure(let failure):
                lastActionOutcomeText = EzraAgentsTaskWords.failureWords(for: failure)
            }
            await refreshListsNow()
        }
    }

    func isTaskRunning(_ taskId: String) -> Bool {
        status?.runningTaskIds.contains(taskId) ?? false
    }

    /// The web UI's page for a task, for "open in browser".
    func browserURL(forTaskId taskId: String) -> URL? {
        URL(string: "\(EzraAgentsAddress.defaultBaseURL.absoluteString)/#/task/\(taskId)")
    }

    // MARK: - Keeping current

    private func refreshStatus() async {
        let newStatus = await client.fetchStatus()
        guard let newStatus else {
            if isEzraRunning != false { isEzraRunning = false }
            status = nil
            eventStreamTask?.cancel()
            eventStreamTask = nil
            return
        }
        let statusChanged = newStatus != status
        isEzraRunning = true
        status = newStatus
        if eventStreamTask == nil {
            startEventStream(afterEventId: lastSeenEventId ?? newStatus.lastEventId)
        }
        if statusChanged {
            await refreshListsNow()
        }
    }

    private func refreshListsNow() async {
        async let approvals = client.fetchPendingApprovals()
        async let tasks = client.fetchRecentTasks(limit: Self.recentTaskLimit)
        if let approvals = await approvals { pendingApprovals = approvals }
        if let tasks = await tasks { recentTasks = tasks }
    }

    private func startEventStream(afterEventId: Int) {
        lastSeenEventId = afterEventId
        let client = self.client
        eventStreamTask = Task { [weak self] in
            for await event in client.agentEvents(afterEventId: afterEventId) {
                guard let self else { return }
                self.handle(event)
            }
            // The stream ended (Ezra stopped or restarted): the next status read opens a new one
            // from the last step seen, so no step is missed or shown twice.
            self?.eventStreamTask = nil
        }
    }

    private func handle(_ event: EzraAgentsEvent) {
        lastSeenEventId = max(lastSeenEventId ?? 0, event.eventId)
        guard let stepWords = EzraAgentsStepWords.words(for: event) else { return }
        let taskTitle = event.taskId.flatMap { taskId in recentTasks.first { $0.taskId == taskId }?.title }
        recentSteps.insert(EzraAgentsShownStep(eventId: event.eventId, taskId: event.taskId, taskTitle: taskTitle, words: stepWords), at: 0)
        if recentSteps.count > Self.maximumStepsKept {
            recentSteps.removeLast(recentSteps.count - Self.maximumStepsKept)
        }
        if let taskId = event.taskId {
            latestStepWordsByTaskId[taskId] = stepWords
            if event.kind == "delivered" {
                taskFinishedHandler?(taskId, taskTitle ?? "the task")
            }
        }
        Task { await refreshStatus() }
    }
}

/// One step as the agents tab shows it.
struct EzraAgentsShownStep: Equatable, Identifiable {
    let eventId: Int
    let taskId: String?
    let taskTitle: String?
    let words: String

    var id: Int { eventId }
}
