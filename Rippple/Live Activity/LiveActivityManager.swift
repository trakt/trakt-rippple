//
//  LiveActivityManager.swift
//  Rippple
//
//  Created by Kevin Cador on 28/07/2022.
//  Copyright © Trakt. All rights reserved.
//

import ActivityKit
import BackgroundTasks
import Foundation
import Receiver
import UIKit
import WidgetKit

@available(macCatalyst 27.3, *)
final class LiveActivityManager {
    private let disposeBag = DisposeBag()
    private var currentImageIdentifier: String?
    private var imageRequestIdentifier: String?
    /// The Live Activities this run of the app wrote its own content to. Any other one was started by a push and
    /// still shows what the push carried.
    @MainActor private var filledActivityIDs = Set<String>()
    /// Set only when the system refused a start, so a Live Activity the person dismissed doesn't come back.
    @MainActor private var startRefusedInBackground = false

    private init() {}

    func setup() {
        #if !targetEnvironment(macCatalyst)
        // The token Rippple's push server needs to start the Live Activity while the app is not on screen.
        Task {
            for await tokenData in Activity<RipppleLiveActivityAttributes>.pushToStartTokenUpdates {
                let token = tokenData.map { String(format: "%02x", $0) }.joined()
                guard UserDefaults.standard.string(forKey: "LiveActivityManager.pushToStartToken") != token else { continue }
                UserDefaults.standard.set(token, forKey: "LiveActivityManager.pushToStartToken")
                await MainActor.run {
                    onLiveActivityStartTokenChangedTransmitter.broadcast(())
                }
            }
        }
        #endif

        Task { [weak self] in
            for await activity in Activity<RipppleLiveActivityAttributes>.activityUpdates {
                guard let self = self else { return }
                await self.adoptIfStartedByPush(activity, refreshingWatching: true)
            }
        }

        // In case iOS did not wake the app when the push started the Live Activity.
        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard let self = self, case .didBecomeActive = applicationLifecycle else { return }
            Task {
                for activity in Activity<RipppleLiveActivityAttributes>.activities {
                    await self.adoptIfStartedByPush(activity, refreshingWatching: false)
                }
                await self.retryStartRefusedInBackground()
            }
        }.disposed(by: disposeBag)

        WatchingManager.shared.onNothingWatchedReceiver.listen { [weak self] in
            guard let self = self else { return }
            Task {
                await self.stopActivity()
            }
        }.disposed(by: disposeBag)

        WatchingManager.shared.onWatchingItemChangedReceiver.listen { [weak self] watchingItem, _ in
            guard let self = self else { return }
            if let watchingItem = watchingItem {
                self.display(watchingItem)
            } else {
                self.currentImageIdentifier = nil
                self.imageRequestIdentifier = nil
                self.clearCachedImages()
                Task {
                    await self.stopActivity()
                }
            }
        }.disposed(by: disposeBag)

        WatchingManager.shared.onProgressChangedReceiver.hotOnly().listen { [weak self] progress in
            guard let self = self else { return }
            Task {
                if progress >= 1.0 {
                    await self.stopActivity()
                }
            }
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.currentImageIdentifier = nil
            self.imageRequestIdentifier = nil
            self.clearCachedImages()
            Task {
                await self.stopActivity()
            }
        }.disposed(by: disposeBag)
    }

    private func display(_ watchingItem: WatchingItem) {
        let imageMedia: MediaModel
        let widgetModel: WidgetModel
        if let movie = watchingItem.movie {
            imageMedia = movie.mediaModel
            widgetModel = WidgetModel(label: String(localized: "Now Watching"),
                                      title: movie.title,
                                      subtitle: movie.releaseYear.map(String.init) ?? "",
                                      behind: nil,
                                      redacted: false,
                                      deeplink: imageMedia.deeplink,
                                      progress: WatchingManager.shared.progress,
                                      runtime: Int(watchingItem.expireDate.timeIntervalSinceReferenceDate - watchingItem.startDate.timeIntervalSinceReferenceDate),
                                      endDate: watchingItem.expireDate)
        } else if let show = watchingItem.show {
            imageMedia = show.mediaModel
            widgetModel = WidgetModel(label: String(localized: "Now Watching"),
                                      title: show.title,
                                      subtitle: watchingItem.episode?.localizedEpisodeNumber,
                                      behind: nil,
                                      redacted: false,
                                      deeplink: watchingItem.episode?.mediaModel(given: show).deeplink,
                                      progress: WatchingManager.shared.progress,
                                      runtime: Int(watchingItem.expireDate.timeIntervalSinceReferenceDate - watchingItem.startDate.timeIntervalSinceReferenceDate),
                                      endDate: watchingItem.expireDate,
                                      isFinale: watchingItem.episode?.isBingeableFinale)
        } else {
            return
        }
        Task {
            await ensureActivity(model: widgetModel)
        }
        requestImageIfNeeded(for: imageMedia, widgetModel: widgetModel)
    }

    private func requestImageIfNeeded(for media: MediaModel, widgetModel: WidgetModel) {
        guard let identifier = media.deeplink?.absoluteString else { return }
        currentImageIdentifier = identifier

        let defaults = UserDefaults(suiteName: "group.tv.trakt.rippple")!
        let hasCachedImage = defaults.data(forKey: "LiveActivityManager.poster") != nil &&
            defaults.data(forKey: "LiveActivityManager.thumb") != nil &&
            defaults.string(forKey: "LiveActivityManager.imageIdentifier") == identifier
        if hasCachedImage {
            // A show keeps its poster from one episode to the next, while the Live Activity only shows a poster
            // stored for the entry it displays.
            defaults.setValue(widgetModel.deeplink?.absoluteString, forKey: "LiveActivityManager.imageDeeplink")
        }
        guard hasCachedImage == false, imageRequestIdentifier != identifier else { return }

        clearCachedImages()
        imageRequestIdentifier = identifier
        media.posterURL(targetSize: CGSize(width: 200, height: 300)) { [weak self] url in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard self.imageRequestIdentifier == identifier else { return }
                guard let url = url else {
                    self.imageRequestIdentifier = nil
                    return
                }
                self.fetchImageAndUpdateActivity(widgetModel: widgetModel,
                                                 url: url,
                                                 identifier: identifier)
            }
        }
    }

    private func fetchImageAndUpdateActivity(widgetModel: WidgetModel, url: URL, identifier: String) {
        let scale = AppManager.shared.scale

        DispatchQueue.global(qos: .background).async { [weak self] in
            guard let self = self else { return }
            let image = (try? Data(contentsOf: url)).flatMap(UIImage.init(data:))
            let poster = image.map {
                self.downscaleImage(image: $0,
                                    toSize: CGSize(width: 60, height: 60 * 1.5),
                                    scale: scale)
            }
            let thumb = image.map {
                self.downscaleImage(image: $0,
                                    toSize: CGSize(width: 28, height: 28 * 1.5),
                                    scale: scale)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard self.imageRequestIdentifier == identifier else { return }
                self.imageRequestIdentifier = nil
                guard self.currentImageIdentifier == identifier else { return }
                guard let poster = poster, let thumb = thumb else { return }

                let defaults = UserDefaults(suiteName: "group.tv.trakt.rippple")!
                defaults.setValue(poster.jpegData(compressionQuality: 1.0), forKey: "LiveActivityManager.poster")
                defaults.setValue(thumb.jpegData(compressionQuality: 1.0), forKey: "LiveActivityManager.thumb")
                defaults.setValue(identifier, forKey: "LiveActivityManager.imageIdentifier")
                defaults.setValue(widgetModel.deeplink?.absoluteString, forKey: "LiveActivityManager.imageDeeplink")
                Task {
                    await self.refreshActivity(model: widgetModel)
                }
            }
        }
    }

    private func clearCachedImages() {
        let defaults = UserDefaults(suiteName: "group.tv.trakt.rippple")!
        defaults.removeObject(forKey: "LiveActivityManager.poster")
        defaults.removeObject(forKey: "LiveActivityManager.thumb")
        defaults.removeObject(forKey: "LiveActivityManager.imageIdentifier")
        defaults.removeObject(forKey: "LiveActivityManager.imageDeeplink")
    }

    private func downscaleImage(image: UIImage, toSize targetSize: CGSize, scale: CGFloat = 1.0) -> UIImage {
        let actualScaleFactor = scale
        let size = image.size
        let imageScaleFactor = image.scale
        let imagePixelSize = CGSize(width: size.width * imageScaleFactor, height: size.height * imageScaleFactor)

        let requiredMinPixelSize = CGSize(width: targetSize.width * actualScaleFactor, height: targetSize.height * actualScaleFactor)
        let canBeDownscaled = (requiredMinPixelSize.width < imagePixelSize.width) && (requiredMinPixelSize.height < imagePixelSize.height)

        if !canBeDownscaled {
            return image
        }

        let widthRatio = targetSize.width / size.width
        let heightRatio = targetSize.height / size.height

        // This part is based on https://gist.github.com/hcatlin/180e81cd961573e3c54d
        // but it fixes the bug with wrong ratio used
        let downscaledImageSize: CGSize
        if widthRatio > heightRatio {
            downscaledImageSize = CGSize(width: size.width * widthRatio, height: size.height * widthRatio)
        } else {
            downscaledImageSize = CGSize(width: size.width * heightRatio, height: size.height * heightRatio)
        }

        let imageRect: CGRect
        if CGSizeEqualToSize(downscaledImageSize, targetSize) {
            imageRect = CGRect(x: 0, y: 0, width: targetSize.width, height: targetSize.height)
        } else {
            let xDiff = (downscaledImageSize.width > targetSize.width) ? 0.5 * (downscaledImageSize.width - targetSize.width) : 0.0
            let yDiff = (downscaledImageSize.height > targetSize.height) ? 0.5 * (downscaledImageSize.height - targetSize.height) : 0.0
            imageRect = CGRect(x: -xDiff, y: -yDiff, width: downscaledImageSize.width, height: downscaledImageSize.height)
        }

        UIGraphicsBeginImageContextWithOptions(targetSize, false, scale)
        image.draw(in: imageRect)
        let newImage = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()

        return newImage!
    }

    static let shared = LiveActivityManager()

    /// A Live Activity started by a push shows what the push carried, with no poster. This replaces it with what the
    /// app shows for a check-in it started itself, and keeps a single Live Activity.
    @MainActor
    private func adoptIfStartedByPush(_ activity: Activity<RipppleLiveActivityAttributes>, refreshingWatching: Bool) async {
        guard filledActivityIDs.contains(activity.id) == false,
              activity.activityState != .ended, activity.activityState != .dismissed else { return }

        // Even for what is already displayed: after a pause, the same title comes back with new times.
        if refreshingWatching {
            WatchingManager.shared.refreshWatching()
        }

        let otherActivities = Activity<RipppleLiveActivityAttributes>.activities.filter { $0.id != activity.id }
        if otherActivities.contains(where: { filledActivityIDs.contains($0.id) }) {
            await activity.end(nil, dismissalPolicy: .immediate)
            return
        }

        for otherActivity in otherActivities {
            await otherActivity.end(nil, dismissalPolicy: .immediate)
        }

        if let watchingItem = WatchingManager.shared.watchingItem {
            display(watchingItem)
        }
    }

    @MainActor
    private func retryStartRefusedInBackground() {
        guard startRefusedInBackground else { return }
        startRefusedInBackground = false
        guard let watchingItem = WatchingManager.shared.watchingItem, watchingItem.expireDate > .now else { return }
        display(watchingItem)
    }

    @MainActor
    private func ensureActivity(model: WidgetModel) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("Live Activities are disabled")
            return
        }

        if Activity<RipppleLiveActivityAttributes>.activities.isEmpty == false {
            await refreshActivity(model: model, skippingUnchanged: true)
            return
        }

        do {
            let pizzaDeliveryAttributes = RipppleLiveActivityAttributes()

            let initialContentState = RipppleLiveActivityAttributes.LiveActivityStatus(entry: model)
            let content = ActivityContent(state: initialContentState, staleDate: model.endDate)

            let activity = try Activity.request(attributes: pizzaDeliveryAttributes,
                                                content: content)
            filledActivityIDs.insert(activity.id)
            startRefusedInBackground = false

            AppManager.shared.scheduleNewBackgroundRefresh()
            print("Live Activity started...")
        } catch ActivityAuthorizationError.visibility {
            startRefusedInBackground = true
        } catch {
            print("Error requesting Live Activity: \(error)")
        }
    }

    private func updateActivity(progress: Double) async {
        for activity in Activity<RipppleLiveActivityAttributes>.activities {
            var model = activity.content.state.entry
            model.progress = progress

            let updatedDeliveryStatus = RipppleLiveActivityAttributes.LiveActivityStatus(entry: model)
            let content = ActivityContent(state: updatedDeliveryStatus, staleDate: model.endDate)

            await activity.update(content)
        }
    }

    @MainActor
    private func refreshActivity(model: WidgetModel, skippingUnchanged: Bool = false) async {
        let state = RipppleLiveActivityAttributes.LiveActivityStatus(entry: model)
        let content = ActivityContent(state: state, staleDate: model.endDate)
        for activity in Activity<RipppleLiveActivityAttributes>.activities {
            filledActivityIDs.insert(activity.id)
            // A poster that just loaded needs the update even though the entry is the same.
            if skippingUnchanged, activity.content.state.entry == model { continue }
            await activity.update(content)
        }
    }

    private func stopActivity() async {
        for activity in Activity<RipppleLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    #if targetEnvironment(macCatalyst)
    /// Once Rippple has quit, nothing can end the Live Activity: macOS would keep it in the menu bar for hours after
    /// the movie or episode is over. Blocks so the request leaves before the app does.
    func stopActivityBeforeQuitting() {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached { [weak self] in
            await self?.stopActivity()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2)
    }
    #endif

    func stopActivityIfNeeded() async {
        for activity in Activity<RipppleLiveActivityAttributes>.activities {
            if let endDate = activity.content.state.entry.endDate, endDate <= .now {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
