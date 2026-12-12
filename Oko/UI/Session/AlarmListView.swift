import OkoKit
import SwiftUI

/// The session screen's top-left button: an alarm icon with the number of alarms set.
struct AlarmBadgeButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "alarm")
                .overlay(alignment: .topTrailing) {
                    Text(count, format: .number)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.onTint)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(Capsule().fill(.tint))
                        .offset(x: 9, y: -7)
                        .contentTransition(.numericText())
                }
                .animation(.snappy, value: count)
        }
        .accessibilityLabel("Alarms")
        .accessibilityValue(Text(count, format: .number))
        .accessibilityIdentifier("alarms")
    }
}

/// Alarms and timers set by Oko. Swipe to delete; Undo stays available while the list is open.
struct AlarmListView: View {
    let board: AlarmBoard

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(board.items) { item in
                    AlarmRow(item: item)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation { board.delete(item) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
            .overlay {
                if board.items.isEmpty {
                    ContentUnavailableView {
                        Label("No alarms", systemImage: "alarm")
                    } description: {
                        Text("Alarms and timers you set with Oko appear here.")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let last = board.pendingDeletions.last {
                    UndoBar(kind: last.kind) {
                        withAnimation { board.undoLastDeletion() }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: board.pendingDeletions.count)
            .navigationTitle("Alarms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await board.refresh() }
        // Deleted alarms are cancelled only once the list closes.
        .onDisappear { board.commitDeletions() }
    }
}

private struct UndoBar: View {
    let kind: OkoAlarmMetadata.Kind
    let onUndo: () -> Void

    var body: some View {
        HStack {
            Text(kind == .timer ? "Timer deleted" : "Alarm deleted")
                .font(.subheadline)
            Spacer()
            Button("Undo", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("undoAlarmDelete")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct AlarmRow: View {
    let item: AlarmListItem

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                headline
                    .font(.system(size: 40, weight: .light))
                    .monospacedDigit()
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if item.state == .alerting {
                Text("Ringing")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            Image(systemName: item.kind == .timer ? "timer" : "alarm")
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var headline: some View {
        if item.kind == .timer {
            if item.state == .paused {
                Text("Paused")
            } else if let end = item.nextFire, end > Date() {
                Text(timerInterval: Date()...end, countsDown: true)
            } else {
                Text("Timer")
            }
        } else if let fire = item.nextFire {
            Text(fire, format: .dateTime.hour().minute())
        } else {
            Text("Alarm")
        }
    }

    /// Label, then when it goes off: repeat days, or the day of a one-off alarm.
    private var detail: String {
        var parts: [String] = []
        if let label = item.label?.nilIfBlank { parts.append(label) }
        if item.kind == .timer {
            // The headline is a countdown, so say it is a timer.
            if item.nextFire != nil || item.state == .paused { parts.append(String(localized: "Timer")) }
        } else if !item.repeatDays.isEmpty {
            parts.append(Self.repeatDescription(item.repeatDays))
        } else if let fire = item.nextFire {
            parts.append(Self.dayDescription(fire))
        }
        return parts.joined(separator: " · ")
    }

    private static func dayDescription(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "Today") }
        if calendar.isDateInTomorrow(date) { return String(localized: "Tomorrow") }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private static func repeatDescription(_ days: [Locale.Weekday]) -> String {
        let set = Set(days)
        if set.count == 7 { return String(localized: "Every day") }
        if set == [.monday, .tuesday, .wednesday, .thursday, .friday] { return String(localized: "Weekdays") }
        if set == [.saturday, .sunday] { return String(localized: "Weekends") }
        let symbols = Calendar.current.shortWeekdaySymbols
        return AlarmBoard.orderedWeek.filter(set.contains)
            .map { symbols[AlarmBoard.calendarWeekday($0) - 1] }
            .joined(separator: ", ")
    }
}
