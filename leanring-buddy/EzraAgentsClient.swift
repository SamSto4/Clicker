//
//  EzraAgentsClient.swift
//  leanring-buddy
//
//  The network half of the link to Ezra's agents (`ezra ui` on http://127.0.0.1:8765). The
//  requests and the decoding are in `EzraCore/EzraAgentsAPI.swift`; this file only sends them.
//
//  It replaces `ClickerMemoryClient`, which called the old K.I.T memory server on the same port.
//  Ezra's Learner is now the only learned memory.
//
//  Every call fails soft. When Ezra is not running, a call returns nil (or an "agents are off"
//  failure for actions), and the rest of the app works exactly as before.
//

import Foundation

/// Not tied to the main actor: the requests and the decoding need nothing of it.
nonisolated final class EzraAgentsClient: Sendable {
    /// Reads are on the path of a panel refresh, so they get a short limit. `ask` includes a
    /// Claude call on Ezra's side (the intake), so it gets a longer one.
    static let readTimeoutSeconds: TimeInterval = 3
    static let askTimeoutSeconds: TimeInterval = 90
    static let actionTimeoutSeconds: TimeInterval = 15
    static let lessonTimeoutSeconds: TimeInterval = 1.5

    private let baseURL: URL
    private let session: URLSession

    /// `sessionConfiguration` is only for the offline checks, which answer requests in-process.
    init(baseURL: URL = EzraAgentsAddress.defaultBaseURL, sessionConfiguration: URLSessionConfiguration? = nil) {
        self.baseURL = baseURL
        let configuration = sessionConfiguration ?? URLSessionConfiguration.ephemeral
        // A stream of agent steps can stay open for a long time; each request sets its own limit.
        configuration.timeoutIntervalForResource = 60 * 60
        self.session = URLSession(configuration: configuration)
    }

    // MARK: Reads (nil when Ezra is off)

    func fetchStatus() async -> EzraAgentsStatus? {
        guard let data = await dataOfSuccessfulRead(.status) else { return nil }
        return EzraAgentsDecoding.status(from: data)
    }

    func fetchRecentTasks(limit: Int = 20) async -> [EzraAgentsTaskSummary]? {
        guard let data = await dataOfSuccessfulRead(.recentTasks(limit: limit)) else { return nil }
        return EzraAgentsDecoding.tasks(from: data)
    }

    func fetchPendingApprovals() async -> [EzraAgentsApproval]? {
        guard let data = await dataOfSuccessfulRead(.pendingApprovals) else { return nil }
        return EzraAgentsDecoding.approvals(from: data)
    }

    /// Ezra's lessons for this question, as prompt lines, or nil (Ezra off, or nothing relevant).
    /// It is on the path of a spoken answer, so it gets a short limit of its own.
    func fetchLessonPromptText(forQuestion questionText: String) async -> String? {
        guard let request = urlRequest(for: .lessonContext(queryText: questionText, limit: 5), timeoutSeconds: Self.lessonTimeoutSeconds),
              let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return EzraAgentsDecoding.lessonPromptText(from: data)
    }

    // MARK: Actions

    /// Hands a request to Ezra's intake, which answers it directly, makes a task, or says it
    /// can't help. A made task is not started yet: call `runTask` with its id.
    func ask(requestText: String, screenshot: EzraAgentsScreenshot? = nil) async -> Result<EzraAgentsAskReply, EzraAgentsActionFailure> {
        await performAction(.ask(requestText: requestText, screenshot: screenshot), timeoutSeconds: Self.askTimeoutSeconds, decode: EzraAgentsDecoding.askReply)
    }

    /// Starts a created task. Ezra runs it in the background; the event stream shows each step.
    func runTask(taskId: String) async -> Result<EzraAgentsJob, EzraAgentsActionFailure> {
        await performAction(.runTask(taskId: taskId), timeoutSeconds: Self.actionTimeoutSeconds, decode: EzraAgentsDecoding.job)
    }

    /// Approves or rejects a HOLD. Ezra resumes (or stops) the task in the background.
    func answerApproval(approvalId: String, approved: Bool) async -> Result<EzraAgentsJob, EzraAgentsActionFailure> {
        await performAction(.answerApproval(approvalId: approvalId, approved: approved), timeoutSeconds: Self.actionTimeoutSeconds, decode: EzraAgentsDecoding.job)
    }

    // MARK: Live steps

    /// The agents' steps as they are written, starting after `afterEventId`. The stream ends when
    /// Ezra closes it or stops; the caller reconnects with the last id it saw.
    func agentEvents(afterEventId: Int) -> AsyncStream<EzraAgentsEvent> {
        let request = urlRequest(for: .eventStream(afterEventId: afterEventId), timeoutSeconds: 60 * 60)
        let session = self.session
        return AsyncStream { continuation in
            let streamTask = Task {
                defer { continuation.finish() }
                guard let request else { return }
                guard let (bytes, response) = try? await session.bytes(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { return }
                do {
                    for try await line in bytes.lines {
                        guard let jsonText = EzraAgentsEventStreamLine.eventJSONText(fromLine: line),
                              let event = EzraAgentsDecoding.event(from: Data(jsonText.utf8)) else { continue }
                        continuation.yield(event)
                    }
                } catch {
                    // The connection dropped (Ezra stopped, or the Mac slept): end the stream.
                }
            }
            continuation.onTermination = { _ in streamTask.cancel() }
        }
    }

    // MARK: Plumbing

    private func urlRequest(for ezraRequest: EzraAgentsRequest, timeoutSeconds: TimeInterval) -> URLRequest? {
        guard let url = ezraRequest.url(onBaseURL: baseURL) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = ezraRequest.method.rawValue
        request.setValue(EzraAgentsAddress.clientHeaderValue, forHTTPHeaderField: EzraAgentsAddress.clientHeaderName)
        if let jsonBody = ezraRequest.jsonBody {
            request.httpBody = jsonBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func dataOfSuccessfulRead(_ ezraRequest: EzraAgentsRequest) async -> Data? {
        guard let request = urlRequest(for: ezraRequest, timeoutSeconds: Self.readTimeoutSeconds),
              let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    private func performAction<Answer>(
        _ ezraRequest: EzraAgentsRequest,
        timeoutSeconds: TimeInterval,
        decode: (Data) -> Answer?
    ) async -> Result<Answer, EzraAgentsActionFailure> {
        guard let request = urlRequest(for: ezraRequest, timeoutSeconds: timeoutSeconds),
              let (data, response) = try? await session.data(for: request),
              let httpResponse = response as? HTTPURLResponse else {
            return .failure(.agentsAreOff)
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            return .failure(.ezraRefused(statusCode: httpResponse.statusCode, detail: EzraAgentsDecoding.errorDetail(from: data)))
        }
        guard let answer = decode(data) else { return .failure(.unreadableAnswer) }
        return .success(answer)
    }
}
