//
//  ToWatchCaughtUpTableViewCell.swift
//  Rippple
//
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import SwiftUI
import UIKit

struct ToWatchCaughtUpMessage {
    let emoji: String
    let cloud: [String]
    let title: String
    let subtitle: String

    private static let caughtUpEpisodes = [
        ToWatchCaughtUpMessage(emoji: "🍿",
                               cloud: ["✨", "📺", "🛋️", "🎉"],
                               title: String(localized: "All caught up!"),
                               subtitle: String(localized: "Every episode watched. Your couch is proud of you.")),
        ToWatchCaughtUpMessage(emoji: "🛋️",
                               cloud: ["💤", "📺", "🍿", "🧦"],
                               title: String(localized: "Nothing left to watch"),
                               subtitle: String(localized: "The queue is empty. Time to find your next obsession.")),
        ToWatchCaughtUpMessage(emoji: "🏆",
                               cloud: ["🎉", "✨", "📺", "🥇"],
                               title: String(localized: "You beat the backlog"),
                               subtitle: String(localized: "Not a single episode left. Bragging rights unlocked.")),
        ToWatchCaughtUpMessage(emoji: "📺",
                               cloud: ["✨", "🍃", "💤", "🌙"],
                               title: String(localized: "Fresh out of episodes"),
                               subtitle: String(localized: "Enjoy the quiet. New episodes will land right here.")),
        ToWatchCaughtUpMessage(emoji: "🍃",
                               cloud: ["☀️", "🌱", "🦋", "✨"],
                               title: String(localized: "Inbox zero, but for TV"),
                               subtitle: String(localized: "You watched it all. Go outside, or start something new.")),
        ToWatchCaughtUpMessage(emoji: "🧘",
                               cloud: ["🕊️", "✨", "🍵", "📺"],
                               title: String(localized: "Total binge zen"),
                               subtitle: String(localized: "Nothing is waiting on you. Breathe in. Breathe out.")),
        ToWatchCaughtUpMessage(emoji: "🦥",
                               cloud: ["💤", "🍿", "🛋️", "🌙"],
                               title: String(localized: "Nothing to see here"),
                               subtitle: String(localized: "You cleared the lot. Even the sloth is impressed.")),
        ToWatchCaughtUpMessage(emoji: "🚀",
                               cloud: ["⭐️", "🌙", "🪐", "✨"],
                               title: String(localized: "Queue: cleared"),
                               subtitle: String(localized: "That was fast. Go find a new world to get lost in."))
    ]

    private static let caughtUpMovies = [
        ToWatchCaughtUpMessage(emoji: "🍿",
                               cloud: ["✨", "🎬", "🎟️", "🥤"],
                               title: String(localized: "All caught up!"),
                               subtitle: String(localized: "No movies waiting. The popcorn can rest.")),
        ToWatchCaughtUpMessage(emoji: "🎬",
                               cloud: ["✨", "🍿", "🎞️", "🎥"],
                               title: String(localized: "That's a wrap"),
                               subtitle: String(localized: "Every movie watched. Line up a few for the next movie night.")),
        ToWatchCaughtUpMessage(emoji: "🎟️",
                               cloud: ["🍿", "✨", "🎬", "🥤"],
                               title: String(localized: "No tickets left"),
                               subtitle: String(localized: "Your movie queue is empty. What's next on the big screen?")),
        ToWatchCaughtUpMessage(emoji: "🏆",
                               cloud: ["🎉", "🎬", "✨", "🥇"],
                               title: String(localized: "Credits rolled"),
                               subtitle: String(localized: "You watched them all. Time to queue up a new one.")),
        ToWatchCaughtUpMessage(emoji: "🌙",
                               cloud: ["⭐️", "🍿", "🎞️", "✨"],
                               title: String(localized: "Movie night is open"),
                               subtitle: String(localized: "Nothing is queued up. Pick something on a whim.")),
        ToWatchCaughtUpMessage(emoji: "🎥",
                               cloud: ["🎞️", "✨", "🍿", "🎟️"],
                               title: String(localized: "The reel is empty"),
                               subtitle: String(localized: "No movies left to watch. The projector is taking five.")),
        ToWatchCaughtUpMessage(emoji: "🥤",
                               cloud: ["🍿", "🎬", "✨", "🍫"],
                               title: String(localized: "Snacks, but no movie"),
                               subtitle: String(localized: "Your list is done. Add a movie before the popcorn goes cold."))
    ]

    private static let loadingEpisodes = [
        ToWatchCaughtUpMessage(emoji: "👀",
                               cloud: ["📺", "🔎", "✨", "📡"],
                               title: String(localized: "Checking for new episodes…"),
                               subtitle: String(localized: "Looking through your shows. One moment.")),
        ToWatchCaughtUpMessage(emoji: "🔎",
                               cloud: ["📺", "👀", "✨", "🗂️"],
                               title: String(localized: "On the hunt…"),
                               subtitle: String(localized: "Searching your shows for something to watch.")),
        ToWatchCaughtUpMessage(emoji: "📡",
                               cloud: ["📺", "✨", "🛰️", "👀"],
                               title: String(localized: "Tuning in…"),
                               subtitle: String(localized: "Scanning the airwaves for new episodes.")),
        ToWatchCaughtUpMessage(emoji: "🧐",
                               cloud: ["📺", "🔎", "📋", "✨"],
                               title: String(localized: "Let's see what's new…"),
                               subtitle: String(localized: "Going through your shows, one by one."))
    ]

    private static let loadingMovies = [
        ToWatchCaughtUpMessage(emoji: "👀",
                               cloud: ["🎬", "🔎", "✨", "🎞️"],
                               title: String(localized: "Checking for new movies…"),
                               subtitle: String(localized: "Looking through your lists. One moment.")),
        ToWatchCaughtUpMessage(emoji: "🔎",
                               cloud: ["🎬", "👀", "✨", "🎟️"],
                               title: String(localized: "On the hunt…"),
                               subtitle: String(localized: "Searching your lists for something to watch.")),
        ToWatchCaughtUpMessage(emoji: "🎞️",
                               cloud: ["🎬", "✨", "🎥", "👀"],
                               title: String(localized: "Rolling the reels…"),
                               subtitle: String(localized: "Finding movies that are ready for you.")),
        ToWatchCaughtUpMessage(emoji: "🧐",
                               cloud: ["🎬", "🔎", "📋", "✨"],
                               title: String(localized: "Let's see what's on…"),
                               subtitle: String(localized: "Going through your lists, one by one."))
    ]

    private static let firstLoadEpisodes = [
        ToWatchCaughtUpMessage(emoji: "🚚",
                               cloud: ["📦", "📺", "✨", "🗂️"],
                               title: String(localized: "Moving your shows in…"),
                               subtitle: String(localized: "First time here, so we're fetching your whole watch history. This can take a minute.")),
        ToWatchCaughtUpMessage(emoji: "🏗️",
                               cloud: ["🧱", "📺", "🔧", "✨"],
                               title: String(localized: "Building your To Watch…"),
                               subtitle: String(localized: "We're going through everything you've watched. It only takes this long once.")),
        ToWatchCaughtUpMessage(emoji: "🧙",
                               cloud: ["✨", "📺", "🔮", "🪄"],
                               title: String(localized: "Summoning your shows…"),
                               subtitle: String(localized: "Loading your history for the first time. It gets much faster after this.")),
        ToWatchCaughtUpMessage(emoji: "🚀",
                               cloud: ["✨", "🪐", "📺", "🌙"],
                               title: String(localized: "Warming up the engines…"),
                               subtitle: String(localized: "Fetching your history for the first time. Your episodes are on the way."))
    ]

    private static let firstLoadMovies = [
        ToWatchCaughtUpMessage(emoji: "🚚",
                               cloud: ["📦", "🎬", "✨", "🎞️"],
                               title: String(localized: "Moving your movies in…"),
                               subtitle: String(localized: "First time here, so we're fetching your lists and history. This can take a minute.")),
        ToWatchCaughtUpMessage(emoji: "🏗️",
                               cloud: ["🧱", "🎬", "🔧", "✨"],
                               title: String(localized: "Building your To Watch…"),
                               subtitle: String(localized: "We're going through your lists and what you've watched. It only takes this long once.")),
        ToWatchCaughtUpMessage(emoji: "🧙",
                               cloud: ["✨", "🎬", "🔮", "🪄"],
                               title: String(localized: "Summoning your movies…"),
                               subtitle: String(localized: "Loading everything for the first time. It gets much faster after this.")),
        ToWatchCaughtUpMessage(emoji: "🚀",
                               cloud: ["✨", "🪐", "🎬", "🌙"],
                               title: String(localized: "Warming up the projector…"),
                               subtitle: String(localized: "Fetching your movies for the first time. They're on the way."))
    ]

    private static let failedEpisodes = [
        ToWatchCaughtUpMessage(emoji: "🔌",
                               cloud: ["📺", "⚡️", "❓", "🌧️"],
                               title: String(localized: "Couldn't load your shows"),
                               subtitle: String(localized: "Rippple couldn't reach Trakt to check what's next. Try again in a moment.")),
        ToWatchCaughtUpMessage(emoji: "📡",
                               cloud: ["📺", "🌧️", "❓", "⚡️"],
                               title: String(localized: "Lost the signal"),
                               subtitle: String(localized: "Your shows didn't load, so we can't tell what's left to watch. Try again in a moment."))
    ]

    private static let failedMovies = [
        ToWatchCaughtUpMessage(emoji: "🔌",
                               cloud: ["🎬", "⚡️", "❓", "🌧️"],
                               title: String(localized: "Couldn't load your movies"),
                               subtitle: String(localized: "Rippple couldn't reach Trakt to check your lists. Try again in a moment.")),
        ToWatchCaughtUpMessage(emoji: "🎞️",
                               cloud: ["🎬", "🌧️", "❓", "⚡️"],
                               title: String(localized: "The film snapped"),
                               subtitle: String(localized: "Your lists didn't load, so we can't tell what's left to watch. Try again in a moment."))
    ]

    enum State: CaseIterable {
        case caughtUp
        case loading
        case firstLoad
        case failed
    }

    private static var lastIndexes = [String: Int]()

    /// Picks at random, never the same message twice in a row. Main thread only.
    static func random(for mode: ToWatchFooterTableViewCell.Mode, state: State) -> ToWatchCaughtUpMessage {
        let messages = ToWatchCaughtUpMessage.messages(for: mode, state: state)
        let key = "\(mode).\(state)"
        var index = Int.random(in: 0..<messages.count)
        if index == lastIndexes[key] {
            index = (index + 1) % messages.count
        }
        lastIndexes[key] = index
        return messages[index]
    }

    static func messages(for mode: ToWatchFooterTableViewCell.Mode, state: State) -> [ToWatchCaughtUpMessage] {
        switch (mode, state) {
        case (.episodes, .caughtUp): return caughtUpEpisodes
        case (.episodes, .loading): return loadingEpisodes
        case (.episodes, .firstLoad): return firstLoadEpisodes
        case (.episodes, .failed): return failedEpisodes
        case (.movies, .caughtUp): return caughtUpMovies
        case (.movies, .loading): return loadingMovies
        case (.movies, .firstLoad): return firstLoadMovies
        case (.movies, .failed): return failedMovies
        }
    }
}

final class ToWatchCaughtUpTableViewCell: TintedCanvasTableViewCell {
    private let disposeBag = DisposeBag()
    private var state = ToWatchCaughtUpMessage.State.caughtUp
    private var message: ToWatchCaughtUpMessage?

    var mode: ToWatchFooterTableViewCell.Mode? {
        didSet {
            guard let mode = mode, mode != oldValue else { return }
            selectionStyle = .none
            backgroundColor = .ripppleViewBackground
            contentView.backgroundColor = .clear
            update(isLoading: false)

            switch mode {
            case .episodes:
                onEpisodeToWatchStatusChangedReceiver.listen { [weak self] status in
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        self.update(isLoading: status == .loading)
                    }
                }.disposed(by: disposeBag)
            case .movies:
                onMovieToWatchStatusChangedReceiver.listen { [weak self] status in
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        self.update(isLoading: status == .loading)
                    }
                }.disposed(by: disposeBag)
            }
        }
    }

    private func update(isLoading: Bool) {
        guard let mode = mode else { return }
        let isFirstLoad = mode == .episodes ? EpisodeToWatchManager.shared.isFirstLoad : MovieToWatchManager.shared.isFirstLoad
        let lastRefreshFailed = mode == .episodes ? EpisodeToWatchManager.shared.lastRefreshFailed : MovieToWatchManager.shared.lastRefreshFailed
        let state: ToWatchCaughtUpMessage.State
        if isFirstLoad {
            state = .firstLoad
        } else if isLoading {
            state = .loading
        } else if lastRefreshFailed {
            state = .failed
        } else {
            state = .caughtUp
        }
        if let message = message, state == self.state {
            show(message)
            return
        }
        self.state = state
        let message = ToWatchCaughtUpMessage.random(for: mode, state: state)
        self.message = message
        show(message)
    }

    private func show(_ message: ToWatchCaughtUpMessage) {
        guard let mode = mode else { return }
        let retry: (() -> Void)?
        if state == .failed {
            retry = {
                switch mode {
                case .episodes: EpisodeToWatchManager.shared.forcedUserRefresh()
                case .movies: MovieToWatchManager.shared.forcedUserRefresh()
                }
            }
        } else {
            retry = nil
        }
        UIView.performWithoutAnimation {
            contentConfiguration = ToWatchCaughtUpTableViewCell.configuration(for: ToWatchCaughtUpView(message: message, retry: retry))
        }
    }

    private static func configuration(for view: some View) -> some UIContentConfiguration {
        UIHostingConfiguration {
            view
        }.margins(.horizontal, 12)
    }

    private static var fittingHeights = [String: CGFloat]()

    /// The height of the tallest message the row can show, so a message never clips at large text sizes. Main thread only.
    static func fittingHeight(for mode: ToWatchFooterTableViewCell.Mode, width: CGFloat, traitCollection: UITraitCollection) -> CGFloat {
        let key = "\(mode).\(width).\(traitCollection.preferredContentSizeCategory.rawValue)"
        if let height = fittingHeights[key] { return height }
        let dynamicTypeSize = DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large
        let height = ToWatchCaughtUpMessage.State.allCases.flatMap { state in
            ToWatchCaughtUpMessage.messages(for: mode, state: state).map { message in
                let view = ToWatchCaughtUpView(message: message, retry: state == .failed ? {} : nil)
                    .environment(\.dynamicTypeSize, dynamicTypeSize)
                return ToWatchCaughtUpTableViewCell.configuration(for: view).makeContentView()
                    .systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                             withHorizontalFittingPriority: .required,
                                             verticalFittingPriority: .fittingSizeLevel).height
            }
        }.max() ?? 0
        fittingHeights[key] = height
        return height
    }
}

/// Text sizes mirror EmptyTableViewCell.
private struct ToWatchCaughtUpView: View {
    let message: ToWatchCaughtUpMessage
    let retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            ToWatchEmojiCloudView(emoji: message.emoji, cloud: message.cloud)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(message.title)
                    .font(.headline)

                Text(message.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
            .contentTransition(.identity)
            .transaction { transaction in
                transaction.animation = nil
            }

            if let retry = retry {
                Button("Try Again", action: retry)
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
            }
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

private struct ToWatchEmojiCloudView: View {
    let emoji: String
    let cloud: [String]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    private struct Particle {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let opacity: Double
        let speed: Double
    }

    private static let particles = [
        Particle(x: -78, y: -34, size: 26, opacity: 1, speed: 1.0),
        Particle(x: 84, y: -12, size: 30, opacity: 1, speed: 1.3),
        Particle(x: -56, y: 44, size: 22, opacity: 0.9, speed: 0.8),
        Particle(x: 58, y: 50, size: 20, opacity: 0.85, speed: 1.1)
    ]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            ZStack {
                if cloud.isEmpty == false {
                    ForEach(Array(ToWatchEmojiCloudView.particles.enumerated()), id: \.offset) { index, particle in
                        let phase = time * particle.speed + Double(index) * 1.7
                        Text(cloud[index % cloud.count])
                            .font(.system(size: particle.size))
                            .rotationEffect(.degrees(sin(phase) * 12))
                            .offset(x: particle.x + cos(phase * 0.6) * 7,
                                    y: particle.y + sin(phase) * 8)
                            .opacity(hasAppeared ? particle.opacity : 0)
                            .scaleEffect(hasAppeared ? 1 : 0.3)
                            .animation(.spring(duration: 0.6, bounce: 0.45).delay(0.1 + Double(index) * 0.05), value: hasAppeared)
                    }
                }

                Text(emoji)
                    .font(.system(size: 58))
                    .offset(y: sin(time * 1.8) * 4)
                    .scaleEffect(hasAppeared ? 1 : 0.3)
                    .animation(.spring(duration: 0.5, bounce: 0.5), value: hasAppeared)
            }
            .frame(width: 240, height: 150)
        }
        .onAppear {
            hasAppeared = true
        }
    }
}
