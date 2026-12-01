//
//  EzraChatPanelViewModel.swift
//  leanring-buddy
//
//  Everything the chat panel's SwiftUI view shows and does, kept apart from `CompanionManager` so
//  the view can be built, previewed and rendered offscreen without the rest of the app. The
//  manager and the panel controller drive it through the closures below and through the methods
//  that start, stream and end a turn.
//

import Combine
import Foundation

/// Which of the panel's screens is showing. Six tabs: the chat tab shows `activeChat`, the chats
/// tab shows `chatList` (and `readOnlyChat` when one is opened), and memory, context, usage and
/// settings each have a screen of their own.
enum EzraChatPanelScreen: Equatable {
    /// The text field and the current chat.
    case activeChat
    /// Ezra's agents: what waits for Sam, live steps, recent tasks, and a field to give them work.
    case agents
    /// The search field and the chats grouped by project.
    case chatList
    /// An old chat opened to be read, with a button to continue it.
    case readOnlyChat(UUID)
    /// The profile facts and the notes, each with a delete.
    case memory
    /// The user's standing context (round 21b): an editor Ezra reads on every turn.
    case context
    /// Questions, speed, tokens and estimated cost from the local metrics logs.
    case usage
    /// The settings, the voice options, the shortcuts and the permissions.
    case settings

    /// False for the four tabs with nothing under the tab bar, which then need less room below it.
    var hasRowUnderTabBar: Bool {
        switch self {
        case .activeChat, .chatList, .readOnlyChat: return true
        case .agents, .memory, .context, .usage, .settings: return false
        }
    }
}

/// What the change card of the chat tab shows (round 17, file editing).
struct EzraChangeCardState: Equatable {
    enum Phase: Equatable {
        /// Waiting for return (apply) or escape (cancel), or a spoken yes or no.
        case awaitingAnswer
        /// Writing the files (a moment).
        case applying
        /// Applied; the card offers undo for 30 minutes.
        case applied
        /// Cancelled: "okay, i left it."
        case leftAlone
        case undone
        /// Something that is not an answer to the change (it expired). Shows the sentence alone.
        case notice
    }

    let setIdentifier: UUID
    let content: EzraChangeCardContent
    var phase: Phase
    /// A line under the title: why the change has not been applied yet ("save the file first, then
    /// say yes again."), or the sentence of a notice.
    var lineText: String?
    /// False once another ordinary turn has started: a spoken or typed yes or no then goes to the
    /// model (see `EzraFileChangeLedger`), so the card stops offering it. Return and the buttons stay.
    var acceptsSpokenAnswer = true
    /// One line per action of the set after it was confirmed (round 18): `ran shortcut "x".`,
    /// `that shortcut failed.`, `opened github.com/x.`
    var actionResultLines: [String] = []
}

/// One folder of the settings tab's "files" section.
struct EzraEditableFolderRow: Equatable, Identifiable {
    let path: String
    let name: String
    /// The path with the home folder written as "~".
    let shortenedPath: String

    var id: String { path }
}

@MainActor
final class EzraChatPanelViewModel: ObservableObject {
    let session: EzraChatSession

    // MARK: - What the panel shows

    @Published var screen: EzraChatPanelScreen = .activeChat {
        didSet {
            // Round 21b: leaving the context tab by any route (a tab, a typed message that brings the
            // chat tab up, a change card) writes a pending save at once and closes "clear everything?".
            if oldValue == .context && screen != .context {
                agentContextStore?.flushPendingSaveNow()
                contextClearConfirmationIsShowing = false
            }
        }
    }
    @Published var draftMessageText = ""
    @Published var searchQueryText = ""
    /// The row highlighted in the chat list by the arrow keys.
    @Published private(set) var selectedChatID: UUID?
    /// The chat whose row is asking "delete this chat?" in place. Nil when no row is.
    @Published private(set) var chatIDAwaitingDeleteConfirmation: UUID?

    /// The message being answered right now (typed or spoken) and the reply as far as it has come.
    @Published private(set) var pendingUserMessageText: String?
    @Published private(set) var pendingInputMode: EzraTurnInputMode = .typed
    @Published private(set) var streamingReplyText = ""
    /// A progress note of the model while it works with files (round 17), shown small and grey. Not
    /// the reply: it is never spoken and never saved in the chat.
    @Published private(set) var workingNoteText: String?
    /// A line saying a timer has ended (round 18), shown under the messages of the chat tab for a
    /// while. It is not part of any chat and is never saved.
    @Published private(set) var timerAlertText: String?
    private var timerAlertClearTask: Task<Void, Never>?
    /// A short text error for a typed turn that failed ("i can't reach the internet right now.").
    /// Shown below the messages until the next message is sent.
    @Published private(set) var turnErrorText: String?
    /// Identifies the turn the pending message belongs to, so that a turn that was cancelled late
    /// cannot clear the display of the turn that replaced it.
    private(set) var pendingTurnIdentifier: UUID?

    /// What Ezra is doing right now, as the status pill would say it ("thinking", "listening",
    /// "speaking", "dictating"). Nil when idle. The panel shows it inline while it is open, and
    /// the pill is hidden.
    @Published var statusContent: EzraStatusPillContent?

    /// True under a notch: the panel's top is flat and pure black there. Set by the controller.
    @Published var hangsFromNotch = true

    /// Each increase asks the focused field to take the keyboard.
    @Published private(set) var inputFocusRequestCount = 0

    /// The height the whole panel wants, reported by the view. The controller sizes the window to it.
    @Published private(set) var desiredPanelHeightInPoints: CGFloat = 120

    // MARK: - The memory, usage and settings tabs (round 15)

    /// The folders the memory and usage tabs read. The user's real ones, except in a self test
    /// (see `EzraPanelDataLocations.forRun`). Set by the manager before the panel opens.
    var panelDataLocations = EzraPanelDataLocations.real

    /// What the memory tab lists. Nil until the first read has come back.
    @Published private(set) var memoryContents: EzraMemoryPanelContents?
    /// The row (a profile fact or a note) that is asking "delete this?" in place. Nil when none is.
    @Published private(set) var memoryRowAwaitingDeleteConfirmation: String?
    /// A short line under the list when a delete could not be done.
    @Published private(set) var memoryErrorText: String?
    /// Counts every read and removal, so a slow read that was started earlier cannot put back a row
    /// that has been deleted since.
    private var memoryLoadGeneration = 0

    /// What the usage tab shows. Nil until the first read has come back.
    @Published private(set) var usageSummary: EzraUsageSummary?
    private var usageLoadGeneration = 0

    /// The settings as the settings tab shows them. The manager keeps this in step with its own
    /// state (the same state the menu bar panel's switches change), in both directions.
    @Published private(set) var panelSettings = EzraPanelSettingsSnapshot.defaults
    @Published private(set) var permissionStatuses: [EzraPermissionStatus] = []

    // MARK: - What the panel can ask for (set by the controller and the manager)

    /// A typed message was sent (Return).
    var sendTypedMessageHandler: ((String) -> Void)?
    /// The panel asked to be closed (the chats screen has no close button; Escape and a click
    /// outside close it, so this is used by the controller's own keys).
    var closePanelHandler: (() -> Void)?
    /// The user picked "new chat": cancel any turn in progress and clear the conversation history.
    var newChatChosenHandler: (() -> Void)?
    /// The user picked "continue" on a chat: load its last exchanges as the conversation history.
    var chatContinuedHandler: ((EzraChat) -> Void)?
    /// The user changed a setting. The manager stores it exactly as the menu bar panel's switches do.
    var panelSettingChangedHandler: ((EzraPanelSettingChange) -> Void)?
    /// The user pressed "open settings" on a permission.
    var openPermissionSettingsHandler: ((EzraPermissionKind) -> Void)?
    /// The user pressed "open notes folder". Given the folder the memory tab reads.
    var openNotesFolderHandler: ((URL) -> Void)?

    // MARK: - File editing (round 17)

    /// The change waiting for the user's answer (or its result), shown under the messages of the chat tab.
    @Published private(set) var changeCard: EzraChangeCardState?
    /// The folders Ezra may edit, for the settings tab's "files" section. Mirrored from the app.
    @Published private(set) var editableFolderRows: [EzraEditableFolderRow] = []
    /// Why a folder was not added ("your whole home folder is too much..."). Cleared on the next try.
    @Published private(set) var editableFolderMessage: String?
    /// The folder row that is asking "remove this?" in place. Nil when none is.
    @Published private(set) var editableFolderAwaitingRemovalConfirmation: String?

    /// Return on the card, or "apply" on it: write the pending change.
    var applyPendingChangeHandler: (() -> Void)?
    /// Escape on the card, or "cancel" on it.
    var cancelPendingChangeHandler: (() -> Void)?
    var undoAppliedChangeHandler: (() -> Void)?
    /// "add folder…": the manager opens the folder picker.
    var addEditableFolderHandler: (() -> Void)?
    var removeEditableFolderHandler: ((String) -> Void)?

    private var sessionChangeObservation: AnyCancellable?

    init(session: EzraChatSession) {
        self.session = session
        // The views read the session's chats through this object, so a change of the chats must
        // redraw them.
        sessionChangeObservation = session.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // MARK: - Reading

    /// The chat the transcript shows: the active chat, or the old chat being read.
    var displayedChat: EzraChat? {
        switch screen {
        case .activeChat:
            return session.collection.activeChat
        case .readOnlyChat(let chatID):
            return session.collection.chat(withID: chatID)
        case .chatList, .agents, .memory, .context, .usage, .settings:
            return nil
        }
    }

    /// The tab that is lit in the header.
    var selectedTab: EzraChatPanelTab {
        switch screen {
        case .activeChat: return .chat
        case .agents: return .agents
        case .chatList, .readOnlyChat: return .chats
        case .memory: return .memory
        case .context: return .context
        case .usage: return .usage
        case .settings: return .settings
        }
    }

    var visibleProjectGroups: [EzraChatProjectGroup] {
        session.collection.projectGroups(matching: searchQueryText)
    }

    /// The listed chats in the order they appear, for the arrow keys.
    var orderedVisibleChatIDs: [UUID] {
        visibleProjectGroups.flatMap { $0.chats.map(\.id) }
    }

    var isSearching: Bool {
        !searchQueryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isTurnInProgress: Bool {
        pendingTurnIdentifier != nil
    }

    // MARK: - Opening

    /// Called as the panel opens: back to the current chat, with a chat that has been idle for
    /// ten minutes ended (so the panel shows an empty new chat, which is what the next message
    /// would start anyway), and the text field ready to type in.
    ///
    /// `requestsKeyboardFocus` is false when the panel opens only to show a reply that is not
    /// spoken (it is shown without taking the keyboard from the app the user is in).
    func panelWillOpen(now: Date = Date(), requestsKeyboardFocus: Bool = true) {
        // Picks up chat files that appeared since the last read (in the background).
        session.reloadChatsFromDiskInBackground()
        plannerMonitor.startRefreshingWhileVisible()
        session.endActiveChatIfIdleTooLong(at: now)
        screen = .activeChat
        searchQueryText = ""
        chatIDAwaitingDeleteConfirmation = nil
        memoryRowAwaitingDeleteConfirmation = nil
        folderRemovalConfirmationDidEnd()
        contextClearConfirmationIsShowing = false
        // A change waiting for an answer takes the keyboard (return and escape act on the card),
        // so the text field must not.
        if requestsKeyboardFocus && !isChangeCardAwaitingAnswer {
            requestInputFocus()
        }
    }

    /// Called by the panel controller as the panel starts to close (Escape, a click outside, the
    /// shortcut, quitting): the context typed in the last moment is written at once, and "clear
    /// everything?" does not survive the panel.
    func panelWillClose() {
        plannerMonitor.stopRefreshing()
        agentContextStore?.flushPendingSaveNow()
        contextClearConfirmationIsShowing = false
    }

    func requestInputFocus() {
        inputFocusRequestCount += 1
    }

    // MARK: - Sending

    func sendDraftMessage() {
        let messageText = draftMessageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !messageText.isEmpty else { return }
        draftMessageText = ""
        sendTypedMessageHandler?(messageText)
    }

    // MARK: - Screens

    func showActiveChat() {
        screen = .activeChat
        leaveChatScreens()
        if !isChangeCardAwaitingAnswer {
            requestInputFocus()
        }
    }

    func showChatList() {
        screen = .chatList
        leaveChatScreens()
        selectedChatID = EzraChatListNavigation.selectedChatIDAfterListChanged(
            currentSelectedChatID: selectedChatID,
            orderedChatIDs: orderedVisibleChatIDs
        )
    }

    func toggleChatList() {
        if screen == .chatList {
            showActiveChat()
        } else {
            showChatList()
        }
    }

    /// A click on a tab of the header.
    func selectTab(_ tab: EzraChatPanelTab) {
        switch tab {
        case .chat: showActiveChat()
        case .agents: showAgents()
        case .chats: showChatList()
        case .memory: showMemory()
        case .context: showContext()
        case .usage: showUsage()
        case .settings: showSettings()
        }
    }

    func showSettings() {
        leaveChatScreens()
        screen = .settings
        // Round 20: the voice list is asked for only here (and on "refresh"), never at launch.
        refreshVoiceList()
    }

    /// What every screen of the chat tabs holds that must not survive a move to another tab.
    private func leaveChatScreens() {
        chatIDAwaitingDeleteConfirmation = nil
        memoryRowAwaitingDeleteConfirmation = nil
        folderRemovalConfirmationDidEnd()
        contextClearConfirmationIsShowing = false
    }

    func openChatToRead(chatID: UUID) {
        guard session.collection.chat(withID: chatID) != nil else { return }
        chatIDAwaitingDeleteConfirmation = nil
        screen = .readOnlyChat(chatID)
    }

    /// Makes the chat the active one, so a follow-up has its context, and goes to it.
    func continueChat(chatID: UUID) {
        guard let chatToContinue = session.continueChat(withID: chatID) else { return }
        chatContinuedHandler?(chatToContinue)
        clearPendingExchangeDisplay()
        turnErrorText = nil
        screen = .activeChat
        chatIDAwaitingDeleteConfirmation = nil
        requestInputFocus()
    }

    func startNewChat() {
        session.startNewChatByUser()
        newChatChosenHandler?()
        clearPendingExchangeDisplay()
        turnErrorText = nil
        screen = .activeChat
        chatIDAwaitingDeleteConfirmation = nil
        requestInputFocus()
    }

    // MARK: - Keep and delete

    func toggleKept(chatID: UUID) {
        session.toggleKept(chatID: chatID)
    }

    /// The first click on delete: the row asks "delete this chat?" in place. Nothing is deleted yet.
    func askToConfirmDeleting(chatID: UUID) {
        chatIDAwaitingDeleteConfirmation = chatID
    }

    func cancelDeleteConfirmation() {
        chatIDAwaitingDeleteConfirmation = nil
    }

    /// The second click, on the confirmation: the chat and its file are deleted. If it was being
    /// read, the panel goes back to the list.
    func confirmDeleting(chatID: UUID) {
        guard chatIDAwaitingDeleteConfirmation == chatID else { return }
        chatIDAwaitingDeleteConfirmation = nil
        let orderedChatIDsBeforeDeleting = orderedVisibleChatIDs
        session.delete(chatID: chatID)
        if case .readOnlyChat(let readChatID) = screen, readChatID == chatID {
            screen = .chatList
        }
        // The highlight moves to the row that took the deleted row's place.
        if selectedChatID == chatID, let deletedIndex = orderedChatIDsBeforeDeleting.firstIndex(of: chatID) {
            let remainingChatIDs = orderedVisibleChatIDs
            selectedChatID = remainingChatIDs.isEmpty ? nil : remainingChatIDs[min(deletedIndex, remainingChatIDs.count - 1)]
        }
    }

    // MARK: - Arrow keys in the list

    func moveSelection(_ direction: EzraChatListNavigation.Direction) {
        selectedChatID = EzraChatListNavigation.selectedChatID(
            afterMoving: direction,
            from: selectedChatID,
            orderedChatIDs: orderedVisibleChatIDs
        )
        chatIDAwaitingDeleteConfirmation = nil
    }

    func openSelectedChatToRead() {
        guard let selectedChatID else { return }
        openChatToRead(chatID: selectedChatID)
    }

    /// Called when the list changes under the highlight (a search was typed, a chat was deleted).
    func reconcileSelectionWithVisibleChats() {
        selectedChatID = EzraChatListNavigation.selectedChatIDAfterListChanged(
            currentSelectedChatID: selectedChatID,
            orderedChatIDs: orderedVisibleChatIDs
        )
    }

    // MARK: - A turn in progress

    /// A message was sent (typed, or spoken while the panel is open): show it at once, before the
    /// reply, in the chat the panel is showing.
    ///
    /// `replyIsOnlyShownAsText` is true for a voice turn whose reply is not spoken ("speak replies"
    /// is off): the panel is then the only place the reply appears, so it comes to the chat tab
    /// even if the user was on another one.
    func beginPendingExchange(
        turnIdentifier: UUID,
        userText: String,
        inputMode: EzraTurnInputMode,
        replyIsOnlyShownAsText: Bool = false
    ) {
        pendingTurnIdentifier = turnIdentifier
        pendingUserMessageText = userText
        pendingInputMode = inputMode
        streamingReplyText = ""
        workingNoteText = nil
        turnErrorText = nil
        // A typed message is sent from the current chat's own field, so the panel is showing that
        // chat. A spoken one can arrive while the user is browsing the list, reading an old chat
        // or in the memory, usage or settings tab; it is not allowed to pull the panel away from
        // that, and shows in the current chat when the user goes back to it.
        // A spoken one whose reply is not spoken has no other place to be read, so that one does
        // come to the chat.
        if (inputMode == .typed || replyIsOnlyShownAsText) && screen != .activeChat {
            screen = .activeChat
        }
    }

    /// The reply so far, with its tags already removed. A turn that has been replaced is ignored.
    func updateStreamingReply(_ replyTextSoFar: String, turnIdentifier: UUID) {
        guard pendingTurnIdentifier == turnIdentifier else { return }
        streamingReplyText = replyTextSoFar
        // Words of the real reply have started: the working line has done its job.
        if !replyTextSoFar.isEmpty {
            workingNoteText = nil
        }
    }

    /// The model started a tool call (round 17), so the text it wrote before it was a progress note
    /// ("i'll open your notes file and check."), not the answer. It moves from the reply to a small
    /// grey working line. With no words before the call, the line says what is going on.
    func showWorkingNote(_ progressNoteText: String, turnIdentifier: UUID) {
        guard pendingTurnIdentifier == turnIdentifier else { return }
        streamingReplyText = ""
        let trimmedNoteText = progressNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        workingNoteText = trimmedNoteText.isEmpty ? "looking at your files…" : trimmedNoteText
    }

    /// The turn finished and its exchange is now in the chat, so the pending message goes away.
    func finishPendingExchange(turnIdentifier: UUID) {
        guard pendingTurnIdentifier == turnIdentifier else { return }
        clearPendingExchangeDisplay()
    }

    /// The turn failed: the message stays visible and the error is shown under it.
    func failPendingExchange(turnIdentifier: UUID, errorText: String) {
        guard pendingTurnIdentifier == turnIdentifier else { return }
        turnErrorText = errorText
        pendingTurnIdentifier = nil
        streamingReplyText = ""
        workingNoteText = nil
    }

    /// The turn was cancelled (Escape, a newer message, the ask keys): its pending message goes.
    func cancelPendingExchange(turnIdentifier: UUID) {
        guard pendingTurnIdentifier == turnIdentifier else { return }
        clearPendingExchangeDisplay()
    }

    private func clearPendingExchangeDisplay() {
        pendingTurnIdentifier = nil
        pendingUserMessageText = nil
        streamingReplyText = ""
        workingNoteText = nil
    }

    // MARK: - Memory tab

    /// Opens the memory tab and reads the notes folder. All reading and writing happens on a
    /// background task: the notes folder is in ~/Documents, which is iCloud-backed on this Mac and
    /// has stalled for seconds before.
    func showMemory() {
        leaveChatScreens()
        screen = .memory
        memoryErrorText = nil
        refreshMemoryContentsInBackground()
    }

    /// Reads the folder again. The copy the app already keeps in memory is shown first when there
    /// is one (it never waits for the disk), then the folder is read for real and replaces it.
    func refreshMemoryContentsInBackground() {
        memoryLoadGeneration += 1
        let loadGeneration = memoryLoadGeneration
        let notesDirectoryURL = panelDataLocations.notesDirectoryURL
        let memoriesDirectoryURL = panelDataLocations.memoriesDirectoryURL
        Task.detached(priority: .utility) { [weak self] in
            if let contentsFromCache = EzraMemoryPanelLoader.contentsFromCacheWithoutReadingDisk(notesDirectoryURL: notesDirectoryURL, memoriesDirectoryURL: memoriesDirectoryURL) {
                await self?.applyLoadedMemoryContents(contentsFromCache, loadGeneration: loadGeneration)
            }
            let contentsFromDisk = EzraMemoryPanelLoader.contentsAfterRefreshingFromDisk(notesDirectoryURL: notesDirectoryURL, memoriesDirectoryURL: memoriesDirectoryURL)
            await self?.applyLoadedMemoryContents(contentsFromDisk, loadGeneration: loadGeneration)
        }
    }

    private func applyLoadedMemoryContents(_ loadedContents: EzraMemoryPanelContents, loadGeneration: Int) {
        guard loadGeneration == memoryLoadGeneration else { return }
        memoryContents = loadedContents
    }

    /// The first click on a row's delete: the row asks "delete this?" in place. Nothing is deleted yet.
    func askToConfirmDeletingMemoryRow(rowIdentifier: String) {
        memoryRowAwaitingDeleteConfirmation = rowIdentifier
        memoryErrorText = nil
    }

    func cancelMemoryDeleteConfirmation() {
        memoryRowAwaitingDeleteConfirmation = nil
    }

    /// The second click, on the confirmation: exactly this fact's line is cut out of profile.md.
    func confirmDeletingProfileFact(_ profileFactEntry: EzraProfileFactEntry) {
        guard memoryRowAwaitingDeleteConfirmation == profileFactEntry.identifier else { return }
        removeMemoryRowInBackground(rowIdentifier: profileFactEntry.identifier) { notesDirectoryURL in
            EzraMemoryPanelLoader.removeProfileFact(profileFactEntry, notesDirectoryURL: notesDirectoryURL)
        }
    }

    /// The second click, on the confirmation: exactly this note's line is cut out of its daily file.
    func confirmDeletingNote(_ noteEntry: EzraNoteEntry) {
        guard memoryRowAwaitingDeleteConfirmation == noteEntry.identifier else { return }
        removeMemoryRowInBackground(rowIdentifier: noteEntry.identifier) { notesDirectoryURL in
            EzraMemoryPanelLoader.removeNote(noteEntry, notesDirectoryURL: notesDirectoryURL)
        }
    }

    /// The second click, on the confirmation: exactly this memory (by its id) is removed from the
    /// memories file. Every other memory stays.
    func confirmDeletingMemory(_ memory: EzraMemory) {
        guard memoryRowAwaitingDeleteConfirmation == memory.rowIdentifier,
              let memoriesDirectoryURL = panelDataLocations.memoriesDirectoryURL else {
            return
        }
        removeMemoryRowInBackground(rowIdentifier: memory.rowIdentifier) { _ in
            EzraMemoryPanelLoader.removeMemory(memory, memoriesDirectoryURL: memoriesDirectoryURL)
        }
    }

    /// The row goes from the list at once, the removal and a fresh read run in the background, and
    /// what the disk says then replaces the list (so a delete that could not be done brings the row back).
    private func removeMemoryRowInBackground(
        rowIdentifier: String,
        removal: @escaping @Sendable (URL) -> EzraMemoryRemovalResult
    ) {
        memoryRowAwaitingDeleteConfirmation = nil
        memoryErrorText = nil
        if let memoryContents {
            self.memoryContents = memoryContents.removingRow(withIdentifier: rowIdentifier)
        }
        memoryLoadGeneration += 1
        let loadGeneration = memoryLoadGeneration
        let notesDirectoryURL = panelDataLocations.notesDirectoryURL
        let memoriesDirectoryURL = panelDataLocations.memoriesDirectoryURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let removalResult = removal(notesDirectoryURL)
            let contentsFromDisk = EzraMemoryPanelLoader.contentsAfterRefreshingFromDisk(notesDirectoryURL: notesDirectoryURL, memoriesDirectoryURL: memoriesDirectoryURL)
            await self?.finishMemoryRowRemoval(removalResult: removalResult, contentsFromDisk: contentsFromDisk, loadGeneration: loadGeneration)
        }
    }

    private func finishMemoryRowRemoval(
        removalResult: EzraMemoryRemovalResult,
        contentsFromDisk: EzraMemoryPanelContents,
        loadGeneration: Int
    ) {
        switch removalResult {
        case .removed:
            break
        case .noMatch, .ambiguous:
            // The file changed since the list was read (or the line is gone). Nothing was written.
            memoryErrorText = "that changed on disk, so nothing was deleted. the list is up to date now."
        case .failed:
            memoryErrorText = "couldn't delete that."
        }
        applyLoadedMemoryContents(contentsFromDisk, loadGeneration: loadGeneration)
    }

    func openNotesFolder() {
        openNotesFolderHandler?(panelDataLocations.notesDirectoryURL)
    }

    // MARK: - Usage tab

    /// Opens the usage tab and reads the two metrics logs on a background task.
    /// Ezra's agents (the merge with the Python Ezra). The monitor keeps itself current, so the tab
    /// only has to show it.
    let agentsMonitor = EzraAgentsMonitor()
    /// Ezra's Planner: the line under the tabs (the next thing today, a clash, or "ezra offline")
    /// and the undo of a plan just added. Read only while the panel is open.
    let plannerMonitor = EzraPlannerMonitor()

    func showAgents() {
        leaveChatScreens()
        screen = .agents
    }

    func showUsage() {
        leaveChatScreens()
        screen = .usage
        refreshUsageSummaryInBackground()
    }

    func refreshUsageSummaryInBackground() {
        usageLoadGeneration += 1
        let loadGeneration = usageLoadGeneration
        let metricsDirectoryURL = panelDataLocations.metricsDirectoryURL
        Task.detached(priority: .utility) { [weak self] in
            let loadedSummary = EzraUsageLogReader.loadSummary(metricsDirectoryURL: metricsDirectoryURL, now: Date())
            await self?.applyLoadedUsageSummary(loadedSummary, loadGeneration: loadGeneration)
        }
    }

    private func applyLoadedUsageSummary(_ loadedSummary: EzraUsageSummary, loadGeneration: Int) {
        guard loadGeneration == usageLoadGeneration else { return }
        usageSummary = loadedSummary
    }

    // MARK: - Context tab (round 21b)

    /// The store of the user's standing context, handed in by the manager next to `panelDataLocations`
    /// (the same store a turn reads). Nil means "no context folder": the tab says so and shows nothing
    /// else, which only a check can produce.
    var agentContextStore: EzraAgentContextStore? {
        didSet {
            let viewModelForHandler = self
            agentContextStore?.saveStateChangedHandler = { [weak viewModelForHandler] saveState in
                Task { @MainActor in
                    viewModelForHandler?.applyAgentContextSaveState(saveState)
                }
            }
            refreshAgentContextFromStore()
        }
    }

    /// The words in the editor, as the editor holds them (hidden lines and a hand-edited tail included).
    @Published private(set) var agentContextText = ""
    /// The tab's counter: `String.count` of the editor's words.
    @Published private(set) var agentContextCharacterCount = 0
    /// The lines that look like a key or a card number, named in the amber line under the editor.
    @Published private(set) var agentContextHiddenLineNumbers: [Int] = []
    /// What saving last reported. Nil when nothing happened since the tab opened, or two seconds after
    /// a write ("saved ✓" then still shows while the words equal the file).
    @Published private(set) var agentContextSaveState: EzraAgentContextSaveState?
    /// The words the file was last known to hold (after a read or a write), for "saved ✓". Nil before
    /// the first read.
    @Published private(set) var agentContextLastWrittenText: String?
    /// "the context file couldn't be read; it was kept as context.unreadable.md", or nil.
    @Published private(set) var agentContextLoadNotice: String?
    /// "clear everything?" is asked in place of the clear button.
    @Published private(set) var contextClearConfirmationIsShowing = false
    /// False until the store's first read of the file has come back, so the editor never writes over a
    /// file it has not read.
    @Published private(set) var agentContextEditorIsEditable = false

    /// Lets "clear" go through the editor's own undoable path. The editor fills it in when it is made.
    let agentContextEditorConnection = EzraAgentContextEditorConnection()
    /// Set by "clear" just before the editor empties itself, so that change is saved at once instead of
    /// 0.8 s later.
    private var nextAgentContextChangeSavesAtOnce = false
    private var agentContextSaveMarkClearTask: Task<Void, Never>?
    /// Counts every read of the file, so an older read can never replace a newer one.
    private var agentContextLoadGeneration = 0

    /// The mark next to the counter: "saving…", "saved ✓" or "couldn't save: …".
    var agentContextSaveMark: EzraAgentContextSaveMark? {
        let textEqualsLastWrittenText = agentContextLastWrittenText.map { $0 == agentContextText } ?? false
        return EzraAgentContextTabText.saveMark(for: agentContextSaveState, textEqualsLastWrittenText: textEqualsLastWrittenText)
    }

    /// The amber line that names the hidden lines, or nil.
    var agentContextHiddenLinesWarningText: String? {
        EzraAgentContextTabText.hiddenLinesWarningText(forHiddenLineNumbers: agentContextHiddenLineNumbers)
    }

    /// Opens the context tab. The words already in memory show at once; the file is read again in the
    /// background (unless typing waits to be written), so a hand edit shows the next time the tab opens.
    func showContext() {
        leaveChatScreens()
        screen = .context
        refreshAgentContextFromStore()
        reloadAgentContextFromDiskIfNoSaveIsPending()
    }

    /// Shows what the store holds now (no disk read). Also used by the manager after the launch read.
    func refreshAgentContextFromStore() {
        guard let agentContextStore else {
            agentContextEditorIsEditable = false
            return
        }
        applyAgentContextEditorText(agentContextStore.currentText)
        agentContextLastWrittenText = agentContextStore.lastWrittenText
        agentContextEditorIsEditable = agentContextStore.hasFinishedFirstLoad
    }

    private func reloadAgentContextFromDiskIfNoSaveIsPending() {
        guard let agentContextStore else { return }
        agentContextLoadGeneration += 1
        let loadGeneration = agentContextLoadGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let loadResult = agentContextStore.reloadFromDiskIfNoSaveIsPending()
            await self?.finishAgentContextReload(loadResult, loadGeneration: loadGeneration)
        }
    }

    private func finishAgentContextReload(_ loadResult: EzraAgentContextLoadResult?, loadGeneration: Int) {
        guard loadGeneration == agentContextLoadGeneration, agentContextStore != nil else { return }
        switch loadResult {
        case .unreadableFileMovedAside(let keptAsFileName):
            agentContextLoadNotice = EzraAgentContextTabText.unreadableFileNoticeText(keptAsFileName: keptAsFileName)
        case .failed(let reason):
            agentContextLoadNotice = EzraAgentContextTabText.readFailedNoticeText(reason: reason)
        case .loaded, .empty:
            agentContextLoadNotice = nil
        case nil:
            // Skipped: typing waits to be written, and what is on screen is newer than the file.
            break
        }
        refreshAgentContextFromStore()
        // A skipped read means the user typed, which they could only do in an editor that was editable.
        if loadResult == nil {
            agentContextEditorIsEditable = true
        }
    }

    /// Every committed change of the editor's words. They go to the store (what the next turn reads) and
    /// are saved 0.8 s after the last keystroke, or at once after "clear".
    func agentContextEditorTextDidChange(_ editorText: String) {
        applyAgentContextEditorText(editorText)
        guard let agentContextStore else { return }
        agentContextStore.setCurrentText(editorText)
        if nextAgentContextChangeSavesAtOnce {
            nextAgentContextChangeSavesAtOnce = false
            agentContextStore.saveNow()
        } else {
            agentContextStore.scheduleSave()
        }
    }

    /// The counter and the hidden lines follow the words at once. The hidden lines come from the store's
    /// cache, so only the line being typed is checked again (a full check of 45 lines takes about 13 ms).
    private func applyAgentContextEditorText(_ editorText: String) {
        if agentContextText != editorText {
            agentContextText = editorText
        }
        agentContextCharacterCount = EzraAgentContextText.characterCount(of: editorText)
        let hiddenLineNumbers = agentContextStore?.hiddenLineNumbers(forEditorText: editorText) ?? EzraAgentContextText.hiddenLineNumbers(in: editorText)
        if agentContextHiddenLineNumbers != hiddenLineNumbers {
            agentContextHiddenLineNumbers = hiddenLineNumbers
        }
    }

    private func applyAgentContextSaveState(_ saveState: EzraAgentContextSaveState) {
        agentContextSaveMarkClearTask?.cancel()
        agentContextSaveState = saveState
        agentContextLastWrittenText = agentContextStore?.lastWrittenText
        guard case .saved = saveState else { return }
        // The fresh "saved ✓" of a write lasts two seconds; after that the mark shows "saved ✓" only
        // while the words equal the file (which, after a write, they normally do).
        agentContextSaveMarkClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(EzraAgentContextLimits.savedMarkSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.agentContextSaveState = nil
        }
    }

    /// The first click on "clear": the row asks "clear everything?" in place. Nothing is cleared yet.
    func askToConfirmClearingContext() {
        contextClearConfirmationIsShowing = true
    }

    func cancelClearingContext() {
        contextClearConfirmationIsShowing = false
    }

    /// The second click: the editor empties itself through its own undoable path (Command + Z brings
    /// the words back) and the empty file is written at once. The file is emptied, never deleted.
    func confirmClearingContext() {
        guard contextClearConfirmationIsShowing else { return }
        contextClearConfirmationIsShowing = false
        guard let agentContextStore else { return }
        nextAgentContextChangeSavesAtOnce = true
        if agentContextText.isEmpty || !agentContextEditorConnection.clearAllTextUndoably() {
            // Nothing on screen to empty (or no editor): the store is emptied directly.
            nextAgentContextChangeSavesAtOnce = false
            applyAgentContextEditorText("")
            agentContextStore.setCurrentText("")
            agentContextStore.saveNow()
        }
    }

    /// Writes a pending save now (the manager calls it when the app quits).
    func flushAgentContextNow() {
        agentContextStore?.flushPendingSaveNow()
    }

    // MARK: - Settings tab

    /// A setting was changed in the settings tab. The tab shows the new value at once, and the
    /// manager (through the handler) stores it and applies it, exactly as the menu bar panel does.
    func applyPanelSettingChange(_ change: EzraPanelSettingChange) {
        panelSettings = panelSettings.applying(change)
        panelSettingChangedHandler?(change)
    }

    /// The manager's own state, mirrored in. Called when it changes anywhere, including in the menu
    /// bar panel, so both places always show the same thing.
    func mirrorPanelSettings(_ settingsOfTheApp: EzraPanelSettingsSnapshot) {
        guard panelSettings != settingsOfTheApp else { return }
        panelSettings = settingsOfTheApp
    }

    func mirrorPermissionStatuses(_ statusesOfTheApp: [EzraPermissionStatus]) {
        guard permissionStatuses != statusesOfTheApp else { return }
        permissionStatuses = statusesOfTheApp
    }

    func isPermissionGranted(_ permissionKind: EzraPermissionKind) -> Bool {
        permissionStatuses.first { $0.kind == permissionKind }?.isGranted ?? false
    }

    func openPermissionSettings(for permissionKind: EzraPermissionKind) {
        openPermissionSettingsHandler?(permissionKind)
    }

    // MARK: - The LOOK section (round 20, the cursor studio)

    /// "use #RRGGBB", shown for two seconds under "colour" after something that is not a colour was
    /// entered in the hex field. Nil otherwise.
    @Published private(set) var cursorColourEntryHintText: String?
    private var cursorColourEntryHintClearTask: Task<Void, Never>?

    static let cursorColourEntryHint = "use #RRGGBB"

    /// What was entered in the hex field (on Return, or when the field loses the keyboard). A colour
    /// ("#abc", "3380ff", ...) is applied; anything else changes nothing, the field shows the stored
    /// colour again, and the hint says how to write one.
    func submitCursorColourText(_ enteredText: String) {
        guard EzraCursorColour.parse(enteredText) != nil else {
            showCursorColourEntryHint()
            return
        }
        cursorColourEntryHintClearTask?.cancel()
        cursorColourEntryHintText = nil
        applyPanelSettingChange(.cursorColourHex(enteredText))
    }

    private func showCursorColourEntryHint() {
        cursorColourEntryHintClearTask?.cancel()
        cursorColourEntryHintText = Self.cursorColourEntryHint
        cursorColourEntryHintClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(DS.ChatPanel.cursorColourHexHintSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.cursorColourEntryHintText = nil
        }
    }

    /// "reset look": today's blue triangle, medium, soft glow, through the same four changes the
    /// controls make.
    func resetCursorLook() {
        let defaultStyle = EzraCursorStyle.default
        applyPanelSettingChange(.cursorColourHex(defaultStyle.colourHex))
        applyPanelSettingChange(.cursorShape(defaultStyle.shape))
        applyPanelSettingChange(.cursorSize(defaultStyle.size))
        applyPanelSettingChange(.cursorGlow(defaultStyle.glow))
        cursorColourEntryHintClearTask?.cancel()
        cursorColourEntryHintText = nil
    }

    // MARK: - The voice picker (round 20)

    /// The account's voices: the kept copy first (read from disk when the tab opens), then the
    /// Worker's answer, which always wins. Nil until one of them has arrived.
    @Published private(set) var voiceList: EzraVoiceList?
    /// How far the request to the Worker has come this run.
    @Published private(set) var voiceListFetchState: EzraVoiceListFetchState = .notStarted
    /// "that voice is no longer in the account, so i'm using the default." and the like, shown in the
    /// VOICE section until the next pick. Set by the manager.
    @Published private(set) var voicePickerNoticeText: String?
    /// Which row's sample is loading or playing. Mirrored from the manager's sample player.
    @Published private(set) var voiceSamplePlaybackState: EzraVoiceSamplePlaybackState = .idle

    /// The tab opened or "refresh" was pressed: the manager asks the Worker for the list (never in
    /// the panel self test, which promises no network).
    var voiceListRefreshHandler: (() -> Void)?
    /// A row's sample button was pressed: the manager plays or stops that row's sample.
    var voiceSampleHandler: ((EzraVoicePickerRow) -> Void)?

    /// Counts the reads of the kept list, so an older read cannot replace a newer list.
    private var voiceListCacheLoadGeneration = 0

    /// The picker's rows, worked out from the list and the chosen voice (see `EzraVoicePickerRows`).
    var voiceListRows: [EzraVoicePickerRow] {
        EzraVoicePickerRows.rows(voiceList: voiceList, chosenVoiceID: panelSettings.chosenVoiceID)
    }

    /// The hint under "voice": the chosen voice's name, or "the worker's default".
    var voicePickerHintText: String {
        EzraVoicePickerRows.hintText(chosenVoiceID: panelSettings.chosenVoiceID, chosenVoiceName: panelSettings.chosenVoiceName)
    }

    /// Why no new list was loaded: nothing to show at all, or an older list is shown. Nil otherwise.
    var voiceListLoadNoticeText: String? {
        guard voiceListFetchState == .failed else { return nil }
        return voiceList == nil ? EzraVoicePickerNotices.couldNotLoadTheVoices : EzraVoicePickerNotices.couldNotRefreshTheVoices
    }

    func samplePlaybackState(forVoiceRowIdentifier rowIdentifier: String) -> EzraVoiceSampleRowState {
        EzraVoiceSampleRowState.state(forRowIdentifier: rowIdentifier, in: voiceSamplePlaybackState)
    }

    /// Shows the kept list at once when there is no list yet (read off the main thread), then asks
    /// the manager to fetch a fresh one.
    func refreshVoiceList() {
        if voiceList == nil, let voicesDirectoryURL = panelDataLocations.voicesDirectoryURL {
            voiceListCacheLoadGeneration += 1
            let loadGeneration = voiceListCacheLoadGeneration
            Task.detached(priority: .utility) { [weak self] in
                let keptVoiceList = EzraVoiceListCache.loadVoiceList(fromVoicesDirectory: voicesDirectoryURL)
                await self?.applyKeptVoiceList(keptVoiceList, loadGeneration: loadGeneration)
            }
        }
        voiceListRefreshHandler?()
    }

    private func applyKeptVoiceList(_ keptVoiceList: EzraVoiceList?, loadGeneration: Int) {
        // A list the Worker sent (or one shown already) wins over the kept one, whenever they arrive.
        guard let keptVoiceList, voiceList == nil, loadGeneration == voiceListCacheLoadGeneration else { return }
        voiceList = keptVoiceList
    }

    /// A row was clicked: its voice is chosen (the Worker's default voice stores nothing). A pick
    /// clears the notice.
    func chooseVoice(_ voicePickerRow: EzraVoicePickerRow) {
        voicePickerNoticeText = nil
        applyPanelSettingChange(.chosenVoice(id: voicePickerRow.voiceIDToChoose, name: voicePickerRow.voiceNameToChoose))
    }

    func toggleVoiceSample(for voicePickerRow: EzraVoicePickerRow) {
        voiceSampleHandler?(voicePickerRow)
    }

    // What the manager tells the tab.

    func voiceListFetchDidStart() {
        voiceListFetchState = .loading
    }

    func applyFetchedVoiceList(_ fetchedVoiceList: EzraVoiceList) {
        voiceListCacheLoadGeneration += 1
        voiceList = fetchedVoiceList
        voiceListFetchState = .loaded
    }

    func voiceListFetchDidFail() {
        voiceListFetchState = .failed
    }

    func showVoicePickerNotice(_ noticeText: String?) {
        voicePickerNoticeText = noticeText
    }

    func mirrorVoiceSamplePlaybackState(_ playbackState: EzraVoiceSamplePlaybackState) {
        guard voiceSamplePlaybackState != playbackState else { return }
        voiceSamplePlaybackState = playbackState
    }

    // MARK: - The timer alert line (round 18)

    /// "your pasta timer is done.", under the messages, for 30 seconds or until the next alert.
    func showTimerAlertLine(_ alertText: String) {
        timerAlertClearTask?.cancel()
        timerAlertText = alertText
        timerAlertClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.timerAlertText = nil
        }
    }

    // MARK: - The change card (round 17)

    var isChangeCardAwaitingAnswer: Bool {
        changeCard?.phase == .awaitingAnswer
    }

    /// When the card last started waiting for an answer, in seconds of system uptime (the clock of
    /// `NSEvent.timestamp`).
    private(set) var changeCardAwaitingSinceUptimeSeconds: TimeInterval = 0
    /// A Return this soon after the card appeared is ignored. The card takes the keyboard from the
    /// app the user was in, so a Return they were already typing there must not apply a change
    /// they have not seen.
    static let returnKeyIgnoredAfterCardAppearsSeconds: TimeInterval = 0.7

    /// A turn queued changes: the card shows the diff and waits for return, escape, a yes or a no.
    func showPendingChangeCard(setIdentifier: UUID, content: EzraChangeCardContent) {
        changeCardAwaitingSinceUptimeSeconds = ProcessInfo.processInfo.systemUptime
        changeCard = EzraChangeCardState(setIdentifier: setIdentifier, content: content, phase: .awaitingAnswer, lineText: nil)
        // The card takes the keyboard from the text field; see `EzraChatPanelController`.
        screen = .activeChat
    }

    func showChangeCardApplying() {
        guard var card = changeCard else { return }
        card.phase = .applying
        card.lineText = nil
        changeCard = card
    }

    /// The change was refused for now but stays pending (unsaved edits): the card says why.
    func showChangeCardStillWaiting(lineText: String) {
        guard var card = changeCard else { return }
        card.phase = .awaitingAnswer
        card.lineText = lineText
        changeCard = card
    }

    func showChangeCardApplied(actionResultLines: [String] = []) {
        guard var card = changeCard else { return }
        card.phase = .applied
        card.lineText = EzraChangeSpokenSentences.applied
        card.actionResultLines = actionResultLines
        changeCard = card
    }

    /// The waiting set lost part of itself (a folder was removed, or actions were switched off) but
    /// still waits: the card shows what is left. The phase and the time it appeared stay as they are.
    func refreshPendingChangeCard(content: EzraChangeCardContent) {
        guard var card = changeCard, card.phase == .awaitingAnswer else { return }
        card = EzraChangeCardState(
            setIdentifier: card.setIdentifier,
            content: content,
            phase: card.phase,
            lineText: card.lineText,
            acceptsSpokenAnswer: card.acceptsSpokenAnswer,
            actionResultLines: []
        )
        changeCard = card
    }

    func showChangeCardLeftAlone() {
        guard var card = changeCard else { return }
        card.phase = .leftAlone
        card.lineText = EzraChangeSpokenSentences.discarded
        changeCard = card
    }

    func showChangeCardUndone() {
        guard var card = changeCard else { return }
        card.phase = .undone
        card.lineText = EzraChangeSpokenSentences.undone
        changeCard = card
    }

    /// An answer that is only words (the change expired, the file changed): the card shrinks to the sentence.
    func showChangeCardNotice(_ noticeText: String) {
        guard var card = changeCard else { return }
        card.phase = .notice
        card.lineText = noticeText
        changeCard = card
    }

    /// Another ordinary turn started while the card waits: it stops offering "or say yes or no".
    func showChangeCardNoLongerAcceptsSpokenAnswer() {
        guard var card = changeCard, card.phase == .awaitingAnswer, card.acceptsSpokenAnswer else { return }
        card.acceptsSpokenAnswer = false
        changeCard = card
    }

    /// The card goes away (a newer change replaced it, or the chat was left).
    func dismissChangeCard() {
        changeCard = nil
    }

    func requestApplyPendingChange() {
        guard isChangeCardAwaitingAnswer else { return }
        applyPendingChangeHandler?()
    }

    /// Return (or keypad Enter) on the card: applies the change unless the key came within
    /// `returnKeyIgnoredAfterCardAppearsSeconds` of the card appearing.
    func requestApplyPendingChangeFromReturnKey(keyPressedAtUptimeSeconds: TimeInterval) {
        let secondsSinceCardAppeared = keyPressedAtUptimeSeconds - changeCardAwaitingSinceUptimeSeconds
        guard secondsSinceCardAppeared >= Self.returnKeyIgnoredAfterCardAppearsSeconds else {
            print("⏎ Ezra: Return ignored, the change card appeared \(Int(secondsSinceCardAppeared * 1000)) ms ago")
            return
        }
        requestApplyPendingChange()
    }

    func requestCancelPendingChange() {
        guard isChangeCardAwaitingAnswer else { return }
        cancelPendingChangeHandler?()
    }

    func requestUndoAppliedChange() {
        guard changeCard?.phase == .applied else { return }
        undoAppliedChangeHandler?()
    }

    // MARK: - The folders Ezra may edit (round 17)

    /// The app's list of folders, mirrored in (it is stored in `UserDefaults` by the manager).
    func mirrorEditableFolderPaths(_ folderPaths: [String], homeDirectoryPath: String) {
        let rows = folderPaths.map { folderPath in
            EzraEditableFolderRow(
                path: folderPath,
                name: EzraEditableFolders.displayName(forFolderPath: folderPath),
                shortenedPath: EzraEditableFolders.shortenedPath(folderPath, homeDirectoryPath: homeDirectoryPath)
            )
        }
        guard rows != editableFolderRows else { return }
        editableFolderRows = rows
        if let editableFolderAwaitingRemovalConfirmation, !rows.contains(where: { $0.path == editableFolderAwaitingRemovalConfirmation }) {
            self.editableFolderAwaitingRemovalConfirmation = nil
        }
    }

    func requestAddingEditableFolder() {
        editableFolderMessage = nil
        addEditableFolderHandler?()
    }

    func showEditableFolderMessage(_ messageText: String?) {
        editableFolderMessage = messageText
    }

    /// The first click on a folder's remove: the row asks "remove this?" in place. Nothing is removed yet.
    func askToConfirmRemovingEditableFolder(path: String) {
        editableFolderAwaitingRemovalConfirmation = path
        editableFolderMessage = nil
    }

    func cancelEditableFolderRemovalConfirmation() {
        editableFolderAwaitingRemovalConfirmation = nil
    }

    /// The second click, on the confirmation.
    func confirmRemovingEditableFolder(path: String) {
        guard editableFolderAwaitingRemovalConfirmation == path else { return }
        editableFolderAwaitingRemovalConfirmation = nil
        removeEditableFolderHandler?(path)
    }

    private func folderRemovalConfirmationDidEnd() {
        editableFolderAwaitingRemovalConfirmation = nil
    }

    // MARK: - Size

    /// When the content last asked for a new height, in seconds of system uptime. The panel self test
    /// waits until no new request has come for a moment before it takes a picture (round 21b).
    private(set) var lastDesiredPanelHeightChangeUptimeSeconds: TimeInterval = 0

    func updateDesiredPanelHeight(_ desiredHeightInPoints: CGFloat) {
        guard desiredHeightInPoints.isFinite, abs(desiredHeightInPoints - desiredPanelHeightInPoints) >= 0.5 else { return }
        desiredPanelHeightInPoints = desiredHeightInPoints
        lastDesiredPanelHeightChangeUptimeSeconds = ProcessInfo.processInfo.systemUptime
    }
}
