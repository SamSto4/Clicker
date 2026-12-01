//
//  EzraPlannerMonitor.swift
//  leanring-buddy
//
//  What the chat panel shows about Ezra's Planner, and the add and undo of a plan said or typed to
//  Ezra. While the panel is open it reads today's plan when it opens and every minute after (a local
//  read, no model call), so the line under the tabs shows the next thing today and whether anything
//  today clashes. When Ezra is not running the line says only "ezra offline".
//
//  Requests are in `EzraPlannerClient`; every word is from `EzraCore/EzraPlannerAPI.swift`. The
//  titles are Ezra's, shown as stored: data, never instructions.
//

import Combine
import Foundation

@MainActor
final class EzraPlannerMonitor: ObservableObject {
    /// nil until the first read has answered or failed.
    @Published private(set) var isEzraReachable: Bool?
    @Published private(set) var nextUpToday: EzraPlanItem?
    @Published private(set) var hasClashToday = false
    /// The last add, for the panel's "added: ..." line and its undo button. Cleared by undo or after
    /// `lastAddedKeptSeconds`.
    @Published private(set) var lastAdded: EzraPlanSaved?
    @Published private(set) var isUndoing = false

    static let refreshIntervalSeconds: UInt64 = 60
    static let lastAddedKeptSeconds: UInt64 = 60

    let client: EzraPlannerClient
    private var refreshLoopTask: Task<Void, Never>?
    private var lastAddedExpiryTask: Task<Void, Never>?

    init(client: EzraPlannerClient = EzraPlannerClient()) {
        self.client = client
    }

    /// The panel opened: read now, then every minute until it closes.
    func startRefreshingWhileVisible() {
        refreshLoopTask?.cancel()
        refreshLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshToday()
                try? await Task.sleep(nanoseconds: Self.refreshIntervalSeconds * 1_000_000_000)
            }
        }
    }

    func stopRefreshing() {
        refreshLoopTask?.cancel()
        refreshLoopTask = nil
    }

    func refreshToday(now: Date = Date()) async {
        switch await client.fetchToday(now: now) {
        case .success(let snapshot):
            isEzraReachable = true
            nextUpToday = EzraPlannerWords.nextUpToday(snapshot.items, now: now)
            hasClashToday = EzraPlannerWords.hasClashToday(snapshot.clashes, now: now)
        case .failure(.ezraIsOff), .failure(.noAnswer):
            isEzraReachable = false
            nextUpToday = nil
            hasClashToday = false
        case .failure:
            // Ezra answered something it did not expect (an older Ezra without the Planner): say
            // nothing rather than something wrong.
            isEzraReachable = true
            nextUpToday = nil
            hasClashToday = false
        }
    }

    /// Sends Sam's words to the Planner. On success the panel shows them with an undo button.
    func add(planText: String) async -> Result<EzraPlanSaved, EzraPlannerFailure> {
        let result = await client.add(planText: planText)
        if case .success(let saved) = result {
            lastAdded = saved
            lastAddedExpiryTask?.cancel()
            lastAddedExpiryTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.lastAddedKeptSeconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.lastAdded = nil
            }
            await refreshToday()
        }
        return result
    }

    /// Removes the last added item. Returns the words to show.
    func undoLastAdd() async -> String {
        guard let lastAdded, !isUndoing else { return "" }
        isUndoing = true
        defer { isUndoing = false }
        switch await client.remove(itemId: lastAdded.item.id) {
        case .success, .failure(.refused(statusCode: 404, _)):
            // A 404 means it is already gone (removed in Ezra Studio): the undo's goal is met.
            self.lastAdded = nil
            lastAddedExpiryTask?.cancel()
            await refreshToday()
            return EzraPlannerWords.undoneNotice
        case .failure(.ezraIsOff):
            return EzraPlannerWords.ezraIsOffNotice
        case .failure:
            return EzraPlannerWords.noAnswerNotice
        }
    }
}
