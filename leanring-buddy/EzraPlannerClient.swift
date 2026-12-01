//
//  EzraPlannerClient.swift
//  leanring-buddy
//
//  The network half of the link to Ezra's Planner (`/api/plan` on http://127.0.0.1:8765, the same
//  local server as the agents). Requests, decoding and words are in `EzraCore/EzraPlannerAPI.swift`;
//  this file only sends them, with the `x-ezra-client` header Ezra requires.
//
//  Every call fails soft and says which way it failed, because the difference matters after an add:
//  - Ezra is not running (the connection was refused): nothing was saved.
//  - Ezra refused the words (HTTP 4xx, e.g. no title in them): nothing was saved.
//  - The request went out but no answer came back: it may have been saved, so the caller must not
//    add it again some other way.
//

import Foundation

nonisolated enum EzraPlannerFailure: Error, Equatable, Sendable {
    /// No connection: Ezra is not running. Nothing was saved.
    case ezraIsOff
    /// Ezra answered with an error and saved nothing (its detail, e.g. "Couldn't find what this is about").
    case refused(statusCode: Int, detail: String?)
    /// Sent, but no answer: it may or may not have been saved.
    case noAnswer
    case unreadableAnswer
}

nonisolated final class EzraPlannerClient: Sendable {
    /// Reads are on the path of the panel opening, and a plan add is on the path of a spoken turn:
    /// Ezra answers both from its local database, so short limits are plenty.
    static let readTimeoutSeconds: TimeInterval = 2
    static let writeTimeoutSeconds: TimeInterval = 4

    private let baseURL: URL
    private let session: URLSession

    /// `sessionConfiguration` is only for the offline checks, which answer requests in-process.
    init(baseURL: URL = EzraAgentsAddress.defaultBaseURL, sessionConfiguration: URLSessionConfiguration? = nil) {
        self.baseURL = baseURL
        self.session = URLSession(configuration: sessionConfiguration ?? URLSessionConfiguration.ephemeral)
    }

    /// Today's items and clashes.
    func fetchToday(now: Date = Date()) async -> Result<EzraPlanSnapshot, EzraPlannerFailure> {
        await perform(EzraPlannerRequests.plan(startDay: EzraPlannerWords.isoDay(now), days: 1),
                      timeoutSeconds: Self.readTimeoutSeconds, decode: EzraPlannerDecoding.snapshot)
    }

    func fetchClashes() async -> Result<[EzraPlanClash], EzraPlannerFailure> {
        await perform(EzraPlannerRequests.clashes, timeoutSeconds: Self.readTimeoutSeconds, decode: EzraPlannerDecoding.clashes)
    }

    /// Sends Sam's words to Ezra's parser. They are saved exactly as Ezra reads them.
    func add(planText: String) async -> Result<EzraPlanSaved, EzraPlannerFailure> {
        await perform(EzraPlannerRequests.add(planText: planText), timeoutSeconds: Self.writeTimeoutSeconds, decode: EzraPlannerDecoding.saved)
    }

    func setDone(itemId: String, done: Bool) async -> Result<EzraPlanSaved, EzraPlannerFailure> {
        await perform(EzraPlannerRequests.setDone(itemId: itemId, done: done), timeoutSeconds: Self.writeTimeoutSeconds, decode: EzraPlannerDecoding.saved)
    }

    /// The undo after an add.
    func remove(itemId: String) async -> Result<EzraPlanItem, EzraPlannerFailure> {
        await perform(EzraPlannerRequests.remove(itemId: itemId), timeoutSeconds: Self.writeTimeoutSeconds, decode: EzraPlannerDecoding.removedItem)
    }

    // MARK: Plumbing

    private func perform<Answer>(
        _ ezraRequest: EzraAgentsRequest,
        timeoutSeconds: TimeInterval,
        decode: (Data) -> Answer?
    ) async -> Result<Answer, EzraPlannerFailure> {
        // A base URL that is not on this Mac is refused before anything is sent.
        guard let url = ezraRequest.url(onBaseURL: baseURL) else { return .failure(.ezraIsOff) }
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.httpMethod = ezraRequest.method.rawValue
        request.setValue(EzraAgentsAddress.clientHeaderValue, forHTTPHeaderField: EzraAgentsAddress.clientHeaderName)
        if let jsonBody = ezraRequest.jsonBody {
            request.httpBody = jsonBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            return .failure(Self.failure(for: error))
        } catch {
            return .failure(.noAnswer)
        }
        guard let httpResponse = response as? HTTPURLResponse else { return .failure(.unreadableAnswer) }
        guard (200..<300).contains(httpResponse.statusCode) else {
            return .failure(.refused(statusCode: httpResponse.statusCode, detail: EzraPlannerDecoding.errorDetail(from: data)))
        }
        guard let answer = decode(data) else { return .failure(.unreadableAnswer) }
        return .success(answer)
    }

    /// A refused or impossible connection means nothing reached Ezra. Anything else (a timeout, a
    /// dropped connection) may have reached it.
    static func failure(for error: URLError) -> EzraPlannerFailure {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed, .unsupportedURL, .badURL:
            return .ezraIsOff
        default:
            return .noAnswer
        }
    }
}
