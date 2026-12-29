//
//  NotificationRebuildLogView.swift
//  Rippple
//
//  Created by Kevin Cador on 07/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Combine
import Receiver
import SwiftUI

struct NotificationRebuildLogView: View {
    @StateObject private var store = NotificationRebuildLogStore()
    @State private var search = ""

    var body: some View {
        RipppleForm {
            Section {
                let query = search.trimmingCharacters(in: .whitespaces)
                if store.runs.isEmpty {
                    Text("No rebuild recorded yet.").foregroundStyle(.secondary)
                } else if query.isEmpty {
                    ForEach(store.runs) { run in
                        NotificationRebuildRunCellView(run: run)
                    }
                } else {
                    let matches = matches(for: query)
                    if matches.isEmpty {
                        Text("No rebuild matches.").foregroundStyle(.secondary)
                    }
                    ForEach(matches, id: \.run.id) { match in
                        NotificationRebuildRunMatchCellView(run: match.run, lines: match.lines)
                    }
                }
            } footer: {
                Text("What each rebuild of the local notifications added, skipped and removed on this device over the last \(NotificationRebuildLog.maximumAgeDays) days, newest first. A rebuild looks \(LocalNotificationSchedule.lookaheadDays) days ahead and keeps the \(LocalNotificationSchedule.maximumCount) soonest of each kind.")
            }
        }
        .contentMargins(.top, 6, for: .scrollContent)
        .searchable(text: $search, prompt: "Find a show or movie")
    }

    private func matches(for query: String) -> [(run: NotificationRebuildRun, lines: [NotificationRebuildRun.Line])] {
        store.runs.compactMap { run in
            let lines = run.sortedLines.filter { $0.title.localizedCaseInsensitiveContains(query) }
            return lines.isEmpty ? nil : (run, lines)
        }
    }
}

private final class NotificationRebuildLogStore: ObservableObject {
    @Published private(set) var runs = [NotificationRebuildRun]()

    private let disposeBag = DisposeBag()

    init() {
        onNotificationRebuildLogChangedReceiver.listen { [weak self] runs in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.runs = runs.reversed()
            }
        }.disposed(by: disposeBag)
    }
}

private struct NotificationRebuildRunCellView: View {
    let run: NotificationRebuildRun

    var body: some View {
        if run.lines.isEmpty {
            NotificationRebuildRunHeaderView(run: run, summary: run.summary)
        } else {
            DisclosureGroup {
                ForEach(Array(run.sortedLines.enumerated()), id: \.offset) { _, line in
                    NotificationRebuildLineView(line: line)
                }
            } label: {
                NotificationRebuildRunHeaderView(run: run, summary: run.summary)
            }
        }
    }
}

private struct NotificationRebuildRunMatchCellView: View {
    let run: NotificationRebuildRun
    let lines: [NotificationRebuildRun.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotificationRebuildRunHeaderView(run: run, summary: nil)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                NotificationRebuildLineView(line: line)
            }
        }
    }
}

private struct NotificationRebuildRunHeaderView: View {
    let run: NotificationRebuildRun
    let summary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(run.scheduler)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
            if let summary = summary {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(nil)
            }
            Text(dateDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(nil)
        }
    }

    private var dateDescription: String {
        var description = "\(LocalNotificationSchedule.dateFormatter.string(from: run.lastDate)) · \(label(for: run.origin))"
        if run.repeatCount > 1 {
            let originCounts = NotificationRebuildRun.Origin.allCases.compactMap { origin -> String? in
                guard let count = run.originCounts[origin.rawValue] else { return nil }
                return "\(count) \(label(for: origin))"
            }
            description += " · same result \(run.repeatCount) times since \(LocalNotificationSchedule.dateFormatter.string(from: run.date)): \(originCounts.joined(separator: ", "))"
        }
        return description
    }

    private func label(for origin: NotificationRebuildRun.Origin) -> String {
        switch origin {
        case .foreground:
            return "foreground"
        case .background:
            return "background"
        case .backgroundRefresh:
            return String(localized: "background refresh")
        }
    }
}

private struct NotificationRebuildLineView: View {
    let line: NotificationRebuildRun.Line

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line.action.rawValue.capitalized)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
            Text(line.title)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(nil)
            if line.detail.isEmpty == false {
                Text(NSLocalizedString(line.detail, comment: ""))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
            }
        }
    }

    private var tint: Color {
        switch line.action {
        case .added:
            return .green
        case .skipped:
            return .secondary
        case .removed, .failed:
            return .red
        case .kept:
            return .orange
        }
    }
}

private extension NotificationRebuildRun {
    static let actionOrder: [NotificationRebuildRun.Action] = [.removed, .kept, .failed, .added, .skipped]

    var sortedLines: [NotificationRebuildRun.Line] {
        NotificationRebuildRun.actionOrder.flatMap { action in
            lines.filter { $0.action == action }
        }
    }

    var summary: String {
        var parts = [String]()
        if let note = note {
            parts.append(note)
        }
        for action in NotificationRebuildRun.actionOrder {
            let count = lines.count { $0.action == action }
            if count > 0 {
                parts.append("\(count) \(action.rawValue)")
            }
        }
        if let pendingCount = pendingCount {
            parts.append(String(format: NSLocalizedString("%@ pending in all", comment: ""), "\(pendingCount)"))
        }
        return parts.joined(separator: " · ")
    }
}
