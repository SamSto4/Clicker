//
//  EzraPlannerStripView.swift
//  leanring-buddy
//
//  One quiet line under the chat panel's tabs about Ezra's Planner:
//  - right after a plan was added: "added: the dentist, tomorrow 16:00", any clash, and an undo button;
//  - otherwise the next thing today ("next · 16:00 the dentist") with a mark when today has a clash;
//  - "ezra offline" when Ezra is not running;
//  - nothing when there is nothing to say.
//  Titles are Ezra's, shown as text exactly as stored.
//

import SwiftUI

struct EzraPlannerStripView: View {
    @ObservedObject var monitor: EzraPlannerMonitor
    /// The words an undo returned, shown for a moment in place of the line.
    @State private var undoResultText: String?

    var body: some View {
        if let content = lineContent {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.system(size: DS.ChatPanel.statusWordFontSizeInPoints, weight: .medium))
                    .foregroundColor(DS.Colors.chatPanelTertiaryText)
                    .accessibilityHidden(true)
                Text(content.text)
                    .font(.system(size: DS.ChatPanel.statusWordFontSizeInPoints, weight: .medium))
                    .foregroundColor(content.isQuiet ? DS.Colors.chatPanelTertiaryText : DS.Colors.chatPanelSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let clashText = content.clashText {
                    Text("⚠ " + clashText)
                        .font(.system(size: DS.ChatPanel.statusWordFontSizeInPoints, weight: .medium))
                        .foregroundColor(DS.Colors.chatPanelKeptMark)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 0)
                if content.offersUndo {
                    Button("undo") {
                        Task {
                            let words = await monitor.undoLastAdd()
                            undoResultText = words.isEmpty ? nil : words
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            undoResultText = nil
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: DS.ChatPanel.statusWordFontSizeInPoints, weight: .semibold))
                    .foregroundColor(DS.Colors.chatPanelAskingAccent)
                    .disabled(monitor.isUndoing)
                    .accessibilityLabel("undo: remove it from your planner")
                }
            }
            .padding(.horizontal, DS.ChatPanel.horizontalPaddingInPoints)
            .frame(height: DS.ChatPanel.statusRowHeightInPoints)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        }
    }

    private struct LineContent {
        let text: String
        var clashText: String?
        var offersUndo = false
        var isQuiet = false
    }

    private var lineContent: LineContent? {
        let now = Date()
        if let undoResultText {
            return LineContent(text: undoResultText)
        }
        if let lastAdded = monitor.lastAdded {
            let clashText = lastAdded.clashes.first.map { EzraPlannerWords.clashNotice($0, aboutItemId: lastAdded.item.id) }
            return LineContent(text: EzraPlannerWords.addedNotice(lastAdded, today: now), clashText: clashText, offersUndo: true)
        }
        if monitor.isEzraReachable == false {
            return LineContent(text: EzraPlannerWords.offlineHint, isQuiet: true)
        }
        if let nextUp = monitor.nextUpToday {
            return LineContent(text: EzraPlannerWords.nextUpLine(nextUp), clashText: monitor.hasClashToday ? "clash today" : nil)
        }
        if monitor.hasClashToday {
            return LineContent(text: "today", clashText: "clash today")
        }
        return nil
    }
}
