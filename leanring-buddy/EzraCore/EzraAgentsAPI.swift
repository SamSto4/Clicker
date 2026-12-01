//
//  EzraAgentsAPI.swift
//  leanring-buddy
//
//  Foundation-only half of the link to Ezra's agents: the Python project that runs Code Joe,
//  Builder, Tester, Guardian and Learner on this Mac (`ezra ui`, http://127.0.0.1:8765). This file
//  holds what the app sends and reads, as plain values, so the offline checks can test it without
//  a network: the address rule (this Mac only), the requests, the tolerant decoding of each answer,
//  and the reader for the live event stream (Server-Sent Events).
//
//  The network half is `EzraAgentsClient` in the app target.
//
//  Everything Ezra sends back is data. It is shown and spoken, never followed as an instruction.
//

import Foundation

// MARK: - Where Ezra listens

nonisolated enum EzraAgentsAddress {
    /// Ezra's local API. 127.0.0.1 means "this Mac only": nothing here ever leaves the machine.
    static let defaultBaseURL = URL(string: "http://127.0.0.1:8765")!

    /// Ezra refuses every POST that does not carry this header, so a web page in a browser cannot
    /// start a task by posting a form to the local port. The value names the caller.
    static let clientHeaderName = "x-ezra-client"
    static let clientHeaderValue = "ezra-mac-app"

    /// The only hosts the app will talk to. A base URL with any other host is refused before a
    /// request is made, so a changed setting can never send a request off this Mac.
    static let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    static func isLocalOnly(_ baseURL: URL) -> Bool {
        guard baseURL.scheme == "http", let host = baseURL.host else { return false }
        return allowedHosts.contains(host)
    }
}

// MARK: - Requests

nonisolated enum EzraAgentsRequestMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    /// The Planner's change and remove (`EzraCore/EzraPlannerAPI.swift`).
    case patch = "PATCH"
    case delete = "DELETE"
}

/// One request to Ezra as plain values: what the client turns into a `URLRequest`.
nonisolated struct EzraAgentsRequest: Equatable, Sendable {
    let method: EzraAgentsRequestMethod
    let path: String
    let queryItems: [URLQueryItem]
    let jsonBody: Data?

    /// Each request the app makes. Paths match `src/ezra/api.py` in the Ezra project.
    static let status = EzraAgentsRequest(method: .get, path: "/api/status", queryItems: [], jsonBody: nil)
    static let pendingApprovals = EzraAgentsRequest(method: .get, path: "/api/approvals", queryItems: [], jsonBody: nil)

    static func recentTasks(limit: Int) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .get, path: "/api/tasks", queryItems: [URLQueryItem(name: "limit", value: String(limit))], jsonBody: nil)
    }

    /// `screenshot` is sent only when Sam asked about what is on his screen (stage 7); Ezra keeps
    /// only its hash, never the picture.
    static func ask(requestText: String, screenshot: EzraAgentsScreenshot? = nil) -> EzraAgentsRequest {
        var body: [String: Any] = ["request": requestText]
        if let screenshot {
            body["image_base64"] = screenshot.imageData.base64EncodedString()
            body["image_media_type"] = screenshot.mediaType
        }
        return EzraAgentsRequest(method: .post, path: "/api/ask", queryItems: [], jsonBody: encodedJSONObject(body))
    }

    /// Ezra's lessons that fit what Sam just said (stage 6): the only learned memory now.
    static func lessonContext(queryText: String, limit: Int) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .get, path: "/api/lessons/context", queryItems: [
            URLQueryItem(name: "q", value: String(queryText.prefix(500))),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 10))),
        ], jsonBody: nil)
    }

    static func runTask(taskId: String) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .post, path: "/api/tasks/\(pathSafe(taskId))/run", queryItems: [], jsonBody: encodedJSONObject([:]))
    }

    static func answerApproval(approvalId: String, approved: Bool) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .post, path: "/api/approvals/\(pathSafe(approvalId))", queryItems: [], jsonBody: encodedJSONObject(["approved": approved]))
    }

    static func eventStream(afterEventId: Int) -> EzraAgentsRequest {
        EzraAgentsRequest(method: .get, path: "/api/events/stream", queryItems: [URLQueryItem(name: "after", value: String(afterEventId))], jsonBody: nil)
    }

    /// Builds the URL on `baseURL`, or nil when the base URL is not on this Mac.
    func url(onBaseURL baseURL: URL) -> URL? {
        guard EzraAgentsAddress.isLocalOnly(baseURL) else { return nil }
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        components.path = path
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }

    /// Ids come from Ezra's own answers, but they are still kept to the characters Ezra's ids use
    /// (letters, digits, `_` and `-`), so an odd value can never change which path is requested.
    static func pathSafe(_ identifier: String) -> String {
        let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return String(identifier.unicodeScalars.filter { allowedCharacters.contains($0) }.map(Character.init))
    }

    static func encodedJSONObject(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

// MARK: - Answers

/// One screenshot for Ezra's intake. Ezra takes JPEG or PNG up to 5 MB.
nonisolated struct EzraAgentsScreenshot: Equatable, Sendable {
    static let maximumByteCount = 5 * 1024 * 1024

    let imageData: Data
    let mediaType: String

    /// nil for an empty or too large picture: the request then goes without one.
    init?(jpegData: Data) {
        guard !jpegData.isEmpty, jpegData.count <= Self.maximumByteCount else { return nil }
        self.imageData = jpegData
        self.mediaType = "image/jpeg"
    }
}

/// `/api/status`: the numbers the notch needs to show whether the agents are busy or waiting.
nonisolated struct EzraAgentsStatus: Equatable, Sendable {
    let spentTodayUSD: Double
    let dailyLimitUSD: Double
    let taskLimitUSD: Double
    let pendingApprovalCount: Int
    let lastEventId: Int
    let runningTaskIds: [String]
}

/// One task from `/api/tasks`.
nonisolated struct EzraAgentsTaskSummary: Equatable, Sendable, Identifiable {
    let taskId: String
    let title: String
    let status: String
    let verdict: String?
    let spendUSD: Double
    let updatedAt: String?

    var id: String { taskId }
}

/// One pending approval (a HOLD) from `/api/approvals`.
nonisolated struct EzraAgentsApproval: Equatable, Sendable, Identifiable {
    let approvalId: String
    let taskId: String?
    let kind: String
    let summary: String
    let createdAt: String?

    var id: String { approvalId }
}

/// What `/api/ask` decided about a request.
nonisolated enum EzraAgentsAskRoute: String, Equatable, Sendable {
    /// Ezra answered in words: no task was made.
    case direct
    /// Ezra made a task for the agents. It still has to be started with `runTask`.
    case code
    /// Ezra can't do this; `unsupportedReason` says why.
    case unsupported
}

nonisolated struct EzraAgentsAskReply: Equatable, Sendable {
    let route: EzraAgentsAskRoute
    let answer: String?
    let unsupportedReason: String?
    let taskTitle: String?
    let createdTaskId: String?
    let costUSD: Double
}

/// A background job Ezra started (`run` or an approval answer). It ends later; the event stream
/// and `/api/status` show its progress.
nonisolated struct EzraAgentsJob: Equatable, Sendable {
    let taskId: String
    let action: String
    let state: String
}

/// One step an agent wrote, from the event stream. `stringDetails` keeps only the text and number
/// fields of the event's data, written as text, which is all the notch shows.
nonisolated struct EzraAgentsEvent: Equatable, Sendable, Identifiable {
    let eventId: Int
    let taskId: String?
    let kind: String
    let at: String?
    let stringDetails: [String: String]

    var id: Int { eventId }
}

/// Why an action (ask, run, approve) did not go through, in words the app can show or speak.
nonisolated enum EzraAgentsActionFailure: Error, Equatable, Sendable {
    /// Ezra's server is not running on this Mac (or the base URL is not on this Mac).
    case agentsAreOff
    /// Ezra answered with an error. The text is Ezra's own `detail` when it gave one.
    case ezraRefused(statusCode: Int, detail: String?)
    /// Ezra answered, but not in a shape the app could read.
    case unreadableAnswer
}

// MARK: - Tolerant decoding

/// Reads each answer with `JSONSerialization` and takes only the fields the app needs, so a new
/// field on Ezra's side never breaks the app. A missing required field gives nil.
nonisolated enum EzraAgentsDecoding {
    static func status(from data: Data) -> EzraAgentsStatus? {
        guard let object = jsonObject(data) else { return nil }
        return EzraAgentsStatus(
            spentTodayUSD: double(object["spent_today_usd"]) ?? 0,
            dailyLimitUSD: double(object["daily_limit_usd"]) ?? 0,
            taskLimitUSD: double(object["task_limit_usd"]) ?? 0,
            pendingApprovalCount: int(object["pending_approvals"]) ?? 0,
            lastEventId: int(object["last_event_id"]) ?? 0,
            runningTaskIds: (object["running"] as? [Any])?.compactMap { $0 as? String } ?? []
        )
    }

    static func tasks(from data: Data) -> [EzraAgentsTaskSummary]? {
        guard let array = jsonArray(data) else { return nil }
        return array.compactMap { element in
            guard let object = element as? [String: Any], let taskId = object["task_id"] as? String else { return nil }
            let title = nonEmptyString(object["title"]) ?? nonEmptyString(object["description"]) ?? taskId
            return EzraAgentsTaskSummary(
                taskId: taskId,
                title: title,
                status: (object["status"] as? String) ?? "unknown",
                verdict: object["verdict"] as? String,
                spendUSD: double(object["spend_usd"]) ?? 0,
                updatedAt: object["updated_at"] as? String
            )
        }
    }

    static func approvals(from data: Data) -> [EzraAgentsApproval]? {
        guard let array = jsonArray(data) else { return nil }
        return array.compactMap { element in
            guard let object = element as? [String: Any], let approvalId = object["approval_id"] as? String else { return nil }
            return EzraAgentsApproval(
                approvalId: approvalId,
                taskId: object["task_id"] as? String,
                kind: (object["kind"] as? String) ?? "approval",
                summary: (object["summary"] as? String) ?? "",
                createdAt: object["created_at"] as? String
            )
        }
    }

    static func askReply(from data: Data) -> EzraAgentsAskReply? {
        guard let object = jsonObject(data),
              let routeText = object["route"] as? String,
              let route = EzraAgentsAskRoute(rawValue: routeText) else { return nil }
        let createdTaskId = (object["task"] as? [String: Any])?["task_id"] as? String
        return EzraAgentsAskReply(
            route: route,
            answer: nonEmptyString(object["answer"]),
            unsupportedReason: nonEmptyString(object["unsupported_reason"]),
            taskTitle: nonEmptyString(object["title"]),
            createdTaskId: createdTaskId,
            costUSD: double(object["cost_usd"]) ?? 0
        )
    }

    /// The `prompt_text` of `/api/lessons/context`: one lesson per line, or nil when there are none.
    static func lessonPromptText(from data: Data) -> String? {
        nonEmptyString(jsonObject(data)?["prompt_text"])
    }

    static func job(from data: Data) -> EzraAgentsJob? {
        guard let object = jsonObject(data),
              let taskId = object["task_id"] as? String,
              let action = object["action"] as? String else { return nil }
        return EzraAgentsJob(taskId: taskId, action: action, state: (object["state"] as? String) ?? "running")
    }

    static func event(from data: Data) -> EzraAgentsEvent? {
        guard let object = jsonObject(data),
              let eventId = int(object["id"]),
              let kind = object["kind"] as? String else { return nil }
        var stringDetails: [String: String] = [:]
        if let eventData = object["data"] as? [String: Any] {
            for (key, value) in eventData {
                if let text = value as? String {
                    stringDetails[key] = text
                } else if let number = value as? NSNumber, !isJSONBoolean(number) {
                    stringDetails[key] = number.stringValue
                }
            }
        }
        return EzraAgentsEvent(
            eventId: eventId,
            taskId: object["task_id"] as? String,
            kind: kind,
            at: object["at"] as? String,
            stringDetails: stringDetails
        )
    }

    /// The `detail` of an error answer (FastAPI's `{"detail": ...}`), for the honest message the
    /// app shows. A non-text detail (such as a budget HOLD's object) gives nil.
    static func errorDetail(from data: Data) -> String? {
        nonEmptyString(jsonObject(data)?["detail"])
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func jsonArray(_ data: Data) -> [Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [Any]
    }

    /// JSON true and false arrive as NSNumber too, and `value is Bool` is also true for the
    /// numbers 0 and 1, so the Core Foundation type is what tells a real true/false apart.
    static func isJSONBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !isJSONBoolean(number) else { return nil }
        return number.doubleValue
    }

    private static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isJSONBoolean(number) else { return nil }
        return number.intValue
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedText.isEmpty ? nil : trimmedText
    }
}

// MARK: - The live event stream (Server-Sent Events)

/// Reads the event stream one line at a time. Ezra sends each event as an `id:` line, one `data:`
/// line holding the whole event as JSON, and a blank line; lines starting with `:` are keep-alives.
/// Because each event is exactly one `data:` line, an event is complete as soon as that line
/// arrives. That matters: `URLSession`'s `bytes.lines` drops blank lines, so the app never sees
/// the blank line that formally ends an event.
nonisolated enum EzraAgentsEventStreamLine {
    /// The event's JSON text for a `data:` line, nil for every other line.
    static func eventJSONText(fromLine line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        var value = String(line.dropFirst("data:".count))
        if value.hasPrefix(" ") { value.removeFirst() }
        return value.isEmpty ? nil : value
    }
}
