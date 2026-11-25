//
//  EzraChatPanelAgentsView.swift
//  leanring-buddy
//
//  The "agents" tab of the chat panel (the merge with the Python Ezra, stages 2 and 3). Top to
//  bottom, in the order Sam needs them:
//  1. a field to give the agents work ("add a word count to textkit"), and what Ezra said back;
//  2. what waits for Sam (a HOLD), each with approve and reject;
//  3. the live steps, newest first, in plain words;
//  4. the recent tasks, each with its state and cost; a click opens the task in the Ezra window.
//  When Ezra is off, only one line shows: how to start it.
//
//  Every colour and size is a `DS` token; the buttons use the panel's own text button style (hover
//  and the pointing hand).
//

import SwiftUI

struct EzraChatPanelAgentsContentView: View {
    @ObservedObject var agentsMonitor: EzraAgentsMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: DS.ChatPanel.contextSectionSpacingInPoints) {
            if agentsMonitor.isEzraRunning == false {
                hintLine(EzraAgentsTabText.agentsOffText)
            } else {
                askRow
                if let lastActionOutcomeText = agentsMonitor.lastActionOutcomeText {
                    hintLine(lastActionOutcomeText)
                }
                waitingSection
                stepsSection
                tasksSection
            }
        }
    }

    // MARK: - Give the agents work

    private var askRow: some View {
        HStack(spacing: DS.ChatPanel.headerSpacingInPoints) {
            TextField(EzraAgentsTabText.askPlaceholderText, text: $agentsMonitor.draftRequestText)
                .textFieldStyle(.plain)
                .font(.system(size: DS.ChatPanel.inputFontSizeInPoints))
                .foregroundColor(DS.Colors.chatPanelPrimaryText)
                .onSubmit { agentsMonitor.sendDraftRequest() }
                .disabled(agentsMonitor.isSendingRequest)
                .padding(.horizontal, DS.ChatPanel.inputHorizontalPaddingInPoints)
                .padding(.vertical, DS.ChatPanel.inputVerticalPaddingInPoints)
                .background(
                    RoundedRectangle(cornerRadius: DS.ChatPanel.inputCornerRadiusInPoints, style: .continuous)
                        .fill(DS.Colors.chatPanelInputBackground)
                )
            Button(action: { agentsMonitor.sendDraftRequest() }) {
                Label("send", systemImage: "arrow.up.circle")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(EzraChatTextButtonStyle(isProminent: true))
            .disabled(agentsMonitor.isSendingRequest || agentsMonitor.draftRequestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("send this to ezra's agents")
        }
    }

    // MARK: - Waiting for Sam

    private var waitingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(EzraAgentsTabText.waitingSectionTitle.uppercased() + " · \(agentsMonitor.pendingApprovals.count)")
            if agentsMonitor.pendingApprovals.isEmpty {
                hintLine(EzraAgentsTabText.nothingWaitingText)
            } else {
                ForEach(agentsMonitor.pendingApprovals) { approval in
                    approvalRow(approval)
                }
            }
        }
    }

    private func approvalRow(_ approval: EzraAgentsApproval) -> some View {
        let isBeingAnswered = agentsMonitor.approvalIdsBeingAnswered.contains(approval.approvalId)
        let taskTitle = approval.taskId.flatMap { taskId in agentsMonitor.recentTasks.first { $0.taskId == taskId }?.title }
        return VStack(alignment: .leading, spacing: 4) {
            if let taskTitle {
                Text(taskTitle)
                    .font(.system(size: DS.ChatPanel.messageFontSizeInPoints, weight: .medium))
                    .foregroundColor(DS.Colors.chatPanelPrimaryText)
            }
            Text(approval.summary)
                .font(.system(size: DS.ChatPanel.messageFontSizeInPoints))
                .foregroundColor(DS.Colors.chatPanelSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                Button(action: { agentsMonitor.answer(approval, approved: true) }) {
                    Label("approve", systemImage: "checkmark")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(EzraChatTextButtonStyle(isProminent: true))
                .accessibilityLabel("approve: \(approval.summary)")
                Button(action: { agentsMonitor.answer(approval, approved: false) }) {
                    Label("reject", systemImage: "xmark")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(EzraChatTextButtonStyle(isDestructive: true))
                .accessibilityLabel("reject: \(approval.summary)")
            }
            .disabled(isBeingAnswered)
        }
        .padding(.horizontal, DS.ChatPanel.memoryRowHorizontalPaddingInPoints)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: DS.ChatPanel.inputCornerRadiusInPoints, style: .continuous)
                .fill(DS.Colors.chatPanelInputBackground)
        )
    }

    // MARK: - Live steps

    private var stepsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(EzraAgentsTabText.stepsSectionTitle.uppercased())
            if agentsMonitor.recentSteps.isEmpty {
                hintLine(EzraAgentsTabText.noStepsYetText)
            } else {
                ForEach(agentsMonitor.recentSteps.prefix(8)) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Circle()
                            .fill(DS.Colors.chatPanelAskingAccent)
                            .frame(width: 5, height: 5)
                        Text(step.words)
                            .foregroundColor(DS.Colors.chatPanelPrimaryText)
                        if let taskTitle = step.taskTitle {
                            Text("· " + taskTitle)
                                .foregroundColor(DS.Colors.chatPanelTertiaryText)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: DS.ChatPanel.messageFontSizeInPoints))
                    .padding(.horizontal, DS.ChatPanel.memoryRowHorizontalPaddingInPoints)
                }
            }
        }
    }

    // MARK: - Recent tasks

    /// One quiet way into the Ezra window: the "open ezra" link by the title, or a click on a task,
    /// which opens that task's page. No other buttons, so the tab stays uncluttered.
    private var tasksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                sectionTitle(EzraAgentsTabText.tasksSectionTitle.uppercased())
                Spacer(minLength: 0)
                Button(action: { EzraWebWindowController.shared.open(route: "home") }) {
                    Label(EzraAgentsTabText.openEzraWindowText, systemImage: "macwindow")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(EzraChatTextButtonStyle())
                .accessibilityLabel("open the ezra window")
            }
            ForEach(agentsMonitor.recentTasks) { task in
                EzraAgentsTaskRow(
                    task: task,
                    detailText: EzraAgentsTaskWords.statusWords(for: task, isRunning: agentsMonitor.isTaskRunning(task.taskId))
                        + " · " + EzraAgentsTaskWords.costWords(task.spendUSD)
                )
            }
        }
    }

    // MARK: - Pieces

    private func sectionTitle(_ titleText: String) -> some View {
        Text(titleText)
            .font(.system(size: DS.ChatPanel.sectionTitleFontSizeInPoints, weight: .semibold))
            .tracking(0.6)
            .foregroundColor(DS.Colors.chatPanelTertiaryText)
            .padding(.horizontal, DS.ChatPanel.memoryRowHorizontalPaddingInPoints)
    }

    private func hintLine(_ hintText: String) -> some View {
        Text(hintText)
            .font(.system(size: DS.ChatPanel.messageFontSizeInPoints))
            .foregroundColor(DS.Colors.chatPanelSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.ChatPanel.memoryRowHorizontalPaddingInPoints)
    }
}

/// A task in the agents tab. The whole row opens the task's page in the Ezra window; it lights up on
/// hover and shows the pointing hand, so it reads as clickable without an extra button.
private struct EzraAgentsTaskRow: View {
    let task: EzraAgentsTaskSummary
    let detailText: String

    @State private var isHovered = false

    var body: some View {
        Button(action: { EzraWebWindowController.shared.open(route: "task/\(task.taskId)") }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title)
                    .font(.system(size: DS.ChatPanel.messageFontSizeInPoints, weight: .medium))
                    .foregroundColor(DS.Colors.chatPanelPrimaryText)
                    .lineLimit(1)
                Text(detailText)
                    .font(.system(size: DS.ChatPanel.footnoteFontSizeInPoints))
                    .foregroundColor(DS.Colors.chatPanelSecondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.ChatPanel.memoryRowHorizontalPaddingInPoints)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.ChatPanel.inputCornerRadiusInPoints, style: .continuous)
                    .fill(isHovered ? DS.Colors.chatPanelRowHoverBackground : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .accessibilityLabel("open \(task.title) in the ezra window")
    }
}
