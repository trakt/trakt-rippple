//
//  LiveActivity.swift
//  Rippple
//
//  Created by Kevin Cador on 28/07/2022.
//  Copyright © Trakt. All rights reserved.
//

import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 18.0, macCatalyst 27.3, *)
struct RipppleLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RipppleLiveActivityAttributes.self) { context in
            ActivityWidgetEntryView(progress: context.state.entry, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    let progress = context.state.entry
                    HStack(alignment: .bottom) {
                        if let uiImage = context.state.entry.storedImage(forKey: "LiveActivityManager.poster") {
                            if let deeplink = context.state.entry.deeplink, deeplink.path().localizedStandardContains("episodes") == true {
                                Link(destination: deeplink.showDeeplink) {
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .frame(width: 60)
                                }
                            } else {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .frame(width: 60)
                            }
                        }
                        VStack(alignment: .leading, spacing: 1.0) {
                            if let label = progress.label {
                                Text(context.isStale ? String(localized: "Last Watched") : label)
                                    .font(.caption.uppercaseSmallCaps())
                            }
                            if let title = progress.title {
                                Text(title)
                                    .font(.headline)
                                    .lineLimit(2)
                            }
                            if let subtitle = progress.subtitle {
                                Text(subtitle, flaggingFinale: progress.isFinale)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if context.isStale == false, let watchingInterval = progress.watchingInterval {
                            ProgressView(timerInterval: watchingInterval,
                                         countsDown: false,
                                         label: { EmptyView() },
                                         currentValueLabel: { EmptyView() })
                                .progressViewStyle(.circular)
                                .frame(width: 30, height: 30)
                                .tint(WidgetTint.color)
                        }

                    }.padding([.leading, .trailing, .bottom], 5)
                }
            } compactLeading: {
                if let uiImage = context.state.entry.storedImage(forKey: "LiveActivityManager.thumb") {
                    Image(uiImage: uiImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        #if targetEnvironment(macCatalyst)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .padding(.leading, 2)
                        .padding(.trailing, 4)
                        #else
                        .frame(width: 26, height: 26)
                        .clipShape(Circle())
                        #endif
                }
            } compactTrailing: {
                if context.isStale == false, let watchingInterval = context.state.entry.watchingInterval {
                    ProgressView(timerInterval: watchingInterval,
                                 countsDown: false,
                                 label: { EmptyView() },
                                 currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        #if targetEnvironment(macCatalyst)
                        .frame(width: 18, height: 18)
                        .padding(.leading, 4)
                        .padding(.trailing, 2)
                        .tint(.primary)
                        #else
                        .frame(width: 24, height: 24)
                        .tint(WidgetTint.color)
                        #endif
                }
            } minimal: {
                if context.isStale {
                    Image(systemName: "checkmark")
                        .accessibilityLabel("Last Watched")
                } else if let watchingInterval = context.state.entry.watchingInterval {
                    ProgressView(timerInterval: watchingInterval,
                                 countsDown: false,
                                 label: { EmptyView() },
                                 currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        .frame(width: 22, height: 22)
                        .tint(WidgetTint.color)
                } else {
                    Image(systemName: "play.fill")
                        .accessibilityLabel("Now Watching")
                }
            }.widgetURL(context.state.entry.deeplink)
        }.supplementalActivityFamilies([.small])
    }
}

@available(iOS 18.0, macCatalyst 27.3, *)
struct ActivityWidgetEntryView: View {
    @Environment(\.activityFamily) var activityFamily

    var progress: WidgetModel
    var isStale: Bool

    var body: some View {
        switch activityFamily {
        case .small:
            SmallLiveActivityView(progress: progress, isStale: isStale)
        case .medium:
            MediumLiveActivityView(progress: progress, isStale: isStale)
        @unknown default:
            MediumLiveActivityView(progress: progress, isStale: isStale)
        }
    }
}

struct MediumLiveActivityView: View {
    var progress: WidgetModel
    var isStale: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(alignment: .bottom) {
                if let uiImage = progress.storedImage(forKey: "LiveActivityManager.poster") {
                    if let deeplink = progress.deeplink, deeplink.path().localizedStandardContains("episodes") == true {
                        Link(destination: deeplink.showDeeplink) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .frame(width: 60)
                        }
                    } else {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .frame(width: 60)
                    }
                }
                VStack(alignment: .leading) {
                    if let label = progress.label {
                        Text(isStale ? String(localized: "Last Watched") : label)
                            .font(.caption.uppercaseSmallCaps())
                    }
                    if let title = progress.title {
                        Text(title)
                            .font(.headline)
                            .lineLimit(2)
                    }
                    if let subtitle = progress.subtitle {
                        Text(subtitle, flaggingFinale: progress.isFinale)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if isStale == false, let watchingInterval = progress.watchingInterval {
                    ProgressView(timerInterval: watchingInterval,
                                 countsDown: false,
                                 label: { EmptyView() },
                                 currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        .frame(width: 30, height: 30)
                        .tint(.primary)
                }
            }.padding()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(progress.deeplink)
    }
}

struct SmallLiveActivityView: View {
    var progress: WidgetModel
    var isStale: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(alignment: .bottom, spacing: 6.0) {
                if let uiImage = progress.storedImage(forKey: "LiveActivityManager.poster") {
                    if let deeplink = progress.deeplink, deeplink.path().localizedStandardContains("episodes") == true {
                        Link(destination: deeplink.showDeeplink) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                        }
                    } else {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    if let label = progress.label {
                        Text(isStale ? String(localized: "Last Watched") : label)
                            .font(.caption.uppercaseSmallCaps())
                    }
                    if let title = progress.title {
                        Text(title)
                            .font(.body)
                            .fontWeight(.semibold)
                    }
                    HStack {
                        if let subtitle = progress.subtitle {
                            Text(subtitle, flaggingFinale: progress.isFinale)
                                .foregroundColor(.secondary)
                                .font(.body)
                                .fontWeight(.light)
                        }
                        Spacer(minLength: 0)
                        if isStale == false, let watchingInterval = progress.watchingInterval {
                            ProgressView(timerInterval: watchingInterval,
                                         countsDown: false,
                                         label: { EmptyView() },
                                         currentValueLabel: { EmptyView() })
                                .progressViewStyle(.circular)
                                .tint(WidgetTint.color)
                                .frame(width: 18, height: 18)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(progress.deeplink)
            .padding(7)
    }
}

struct ActivityWidgetEntryViewLegacy: View {
    var progress: WidgetModel

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(alignment: .bottom) {
                if let uiImage = progress.storedImage(forKey: "LiveActivityManager.poster") {
                    if let deeplink = progress.deeplink, deeplink.path().localizedStandardContains("episodes") == true {
                        Link(destination: deeplink.showDeeplink) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .frame(width: 60)
                        }
                    } else {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .frame(width: 60)
                    }
                }
                VStack(alignment: .leading, spacing: 2.0) {
                    if let label = progress.label {
                        Text(label)
                            .font(.caption.uppercaseSmallCaps())
                    }
                    if let title = progress.title {
                        Text(title)
                            .font(.headline)
                            .lineLimit(2)
                    }
                    if let subtitle = progress.subtitle {
                        Text(subtitle, flaggingFinale: progress.isFinale)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                if let watchingInterval = progress.watchingInterval {
                    ProgressView(timerInterval: watchingInterval,
                                 countsDown: false,
                                 label: { EmptyView() },
                                 currentValueLabel: { EmptyView() })
                        .progressViewStyle(.circular)
                        .frame(width: 30, height: 30)
                        .tint(.primary)
                }
            }.padding()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .widgetURL(progress.deeplink)
    }
}

@available(macCatalyst 27.3, *)
extension RipppleLiveActivityAttributes.ContentState {
    static var theRoom: RipppleLiveActivityAttributes.ContentState {
        .init(entry: WidgetModel(label: String(localized: "Now Watching"),
                                 title: "The Room",
                                 subtitle: "S04E08",
                                 image: nil,
                                 behind: "2 behind",
                                 redacted: true,
                                 deeplink: URL(string: "http://"),
                                 progress: 0.5,
                                 runtime: 4000,
                                 endDate: Date.now.advanced(by: 3600)))
    }
}

#if !targetEnvironment(macCatalyst)
@available(iOS 18.0, *)
#Preview("Content",
         as: .content,
         using: RipppleLiveActivityAttributes()) {
    return RipppleLiveActivityWidget()
} contentStates: {
    RipppleLiveActivityAttributes.ContentState.theRoom
}
#endif

/// A Live Activity started by a push shows what the push carried, before the app has run: fields can be missing,
/// and the poster in shared storage can belong to something watched earlier.
private extension WidgetModel {
    var watchingInterval: ClosedRange<Date>? {
        guard let endDate = endDate, let runtime = runtime, runtime > 0 else { return nil }
        return endDate.addingTimeInterval(Double(-runtime))...endDate
    }

    func storedImage(forKey key: String) -> UIImage? {
        guard let defaults = UserDefaults(suiteName: "group.tv.trakt.rippple"),
              let deeplink = deeplink?.absoluteString,
              defaults.string(forKey: "LiveActivityManager.imageDeeplink") == deeplink,
              let data = defaults.data(forKey: key) else { return nil }
        return UIImage(data: data)
    }
}

private extension URL {
    var showDeeplink: URL {
        guard pathComponents.count > 1, let url = URL(string: "ripl://shows/\(pathComponents[1])") else { return self }
        return url
    }
}
