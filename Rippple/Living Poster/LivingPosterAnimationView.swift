//
//  LivingPosterAnimationView.swift
//  Rippple
//
//  Created by Kevin Cador on 23/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// The time every view of one title plays from, so two sizes of its living poster, or the same poster on two screens,
/// show the same frame. It stops while nothing plays, so a poster coming back on screen carries on from the frame it
/// showed. Main thread only.
final class LivingPosterTimeline {
    private static let timelines = NSMapTable<NSString, LivingPosterTimeline>.strongToWeakObjects()

    /// The timeline of the bundles in `folderURL`, shared for as long as a view holds on to it.
    static func shared(for folderURL: URL) -> LivingPosterTimeline {
        let key = folderURL.absoluteString as NSString
        if let timeline = timelines.object(forKey: key) {
            return timeline
        }
        let timeline = LivingPosterTimeline()
        timelines.setObject(timeline, forKey: key)
        return timeline
    }

    /// When every timeline stopped, while they're stopped.
    private static var suspendedAt: CFTimeInterval?

    /// Posted when every timeline stops or starts again, so what plays on Core Animation's own clock follows them.
    static let suspensionDidChange = Notification.Name("LivingPosterTimelineSuspensionDidChange")

    static var isSuspended: Bool {
        return suspendedAt != nil
    }

    /// Stops every timeline where it is, or starts them again from there. Time that passes meanwhile isn't played, so
    /// no poster comes back with frames to catch up on.
    static func setSuspended(_ isSuspended: Bool) {
        guard isSuspended == false else {
            guard suspendedAt == nil else { return }
            suspendedAt = CACurrentMediaTime()
            NotificationCenter.default.post(name: suspensionDidChange, object: nil)
            return
        }
        guard let suspendedAt = suspendedAt else { return }
        LivingPosterTimeline.suspendedAt = nil
        let gap = CACurrentMediaTime() - suspendedAt
        let playing = (timelines.objectEnumerator()?.allObjects as? [LivingPosterTimeline] ?? []).filter(\.isPlaying)
        playing.forEach { $0.startTime += gap }
        NotificationCenter.default.post(name: suspensionDidChange, object: nil)
    }

    private var startTime: CFTimeInterval = 0
    private var pausedPosition: CFTimeInterval = 0
    private var playingCount = 0

    var isPlaying: Bool {
        return playingCount > 0
    }

    /// The seconds played so far at `time`.
    func position(at time: CFTimeInterval = CACurrentMediaTime()) -> CFTimeInterval {
        let time = LivingPosterTimeline.suspendedAt.map { min($0, time) } ?? time
        return playingCount > 0 ? max(0, time - startTime) : pausedPosition
    }

    /// Each poster that plays calls this once, and `pause` once when it stops.
    func play() {
        // A poster that only moves plays no frames, so it may be the first to need to know the device is hot.
        LivingPosterClock.watchSuspension()
        if playingCount == 0 {
            startTime = (LivingPosterTimeline.suspendedAt ?? CACurrentMediaTime()) - pausedPosition
        }
        playingCount += 1
    }

    func pause() {
        guard playingCount > 0 else { return }
        if playingCount == 1 {
            pausedPosition = position()
        }
        playingCount -= 1
    }
}

/// Makes the frames of an animation, each as a bitmap the screen takes as it is. Only used on its decoder's queue.
/// A source that takes `subdivisions` makes that many frames for each one the bundle counts, with the ones in between
/// worked out from the description as the others are: at 2 the animation plays at 60 frames a second.
protocol LivingPosterFrameSource: AnyObject {
    /// The duration of each frame, none when the animation can't play.
    func open() -> [CFTimeInterval]
    func frame(at index: Int) -> CGImage?
}

/// Plays an animation by the clock: on each tick it shows the frame its timeline has reached, so it never drifts from
/// the other animations of the same poster. Frames are made ahead on a background queue and only the next few are
/// kept, whatever the size of the animation. It plays the same as a mask, outside the view hierarchy.
final class LivingPosterAnimationView: UIView {
    private enum Constant {
        /// WebP stores whole milliseconds, so a 30 fps frame says 33 ms. Durations go back to the display's grid, where
        /// a frame change always lands on a refresh.
        static let durationGrid: CFTimeInterval = 1.0 / 60
        static let gridTolerance: CFTimeInterval = 0.0011
        static let prepareAttempts = 3
        /// How many ticks a view that only follows waits for its last frame before it gives up on it.
        static let followAttempts = 30
        /// A view that only follows shows one frame in this many: nobody sees it, so it keeps near the frame the
        /// timeline is at without having every frame made.
        static let followStep = 3
    }

    /// How many frames a smooth animation shows for each one the bundle counts.
    static let smoothSubdivisions = 2

    /// It plays at 60 frames a second, on a clock that ticks as often while it does.
    let isSmooth: Bool

    private let decoder: LivingPosterFrameDecoder
    private let timeline: LivingPosterTimeline
    /// When each frame ends, from the start of the loop. Empty until `prepare` has read the file.
    private var frameEndTimes = [CFTimeInterval]()
    private var shownIndex: Int?
    private var shownImage: CGImage?
    private var ticksSinceStopped = 0

    /// It's out of sight, following the timeline another view of its title plays.
    var isFollowing = false

    /// Views given the same `key` share the frames `source` makes. A smooth view's source makes
    /// `smoothSubdivisions` frames for each one the bundle counts, which it shares with smooth views only.
    init(key: String, timeline: LivingPosterTimeline, isSmooth: Bool = false, source: () -> LivingPosterFrameSource) {
        decoder = LivingPosterFrameDecoder.shared(for: isSmooth ? "\(key)@smooth" : key, source: source)
        self.timeline = timeline
        self.isSmooth = isSmooth
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        LivingPosterClock.shared.remove(self)
    }

    /// Reads the file and shows the frame the timeline is at, then calls back on the main thread: false when the file
    /// can't be played. Until then the view is empty.
    func prepare(completion: @escaping (Bool) -> Void) {
        decoder.open { [weak self] durations in
            guard let self = self else { return }
            let subdivisions = self.isSmooth ? LivingPosterAnimationView.smoothSubdivisions : 1
            guard durations.isEmpty == false, durations.count <= LivingPosterManifest.Particles.maximumFrameCount * subdivisions else {
                completion(false)
                return
            }
            var end: CFTimeInterval = 0
            self.frameEndTimes = durations.map { duration in
                let snapped = (duration / Constant.durationGrid).rounded() * Constant.durationGrid
                end += snapped > 0 && abs(snapped - duration) < Constant.gridTolerance ? snapped : duration
                return end
            }
            self.showCurrentFrame(attempts: Constant.prepareAttempts, completion: completion)
        }
    }

    /// Shows the frame the timeline is at now, for a prepared view that waited while the timeline played on.
    func catchUp(completion: @escaping () -> Void) {
        guard frameEndTimes.isEmpty == false else {
            completion()
            return
        }
        showCurrentFrame(attempts: Constant.prepareAttempts) { _ in
            completion()
        }
    }

    /// Getting to a frame far into the loop takes a moment, and the timeline may have moved on by then, so it goes
    /// again, a few times at most, until the frame it shows is the current one.
    private func showCurrentFrame(attempts: Int, completion: @escaping (Bool) -> Void) {
        let index = frameIndex(at: timeline.position())
        decoder.decode(index) { [weak self] image in
            guard let self = self else { return }
            guard let image = image else {
                completion(false)
                return
            }
            let current = self.frameIndex(at: self.timeline.position())
            guard attempts <= 1 || current == index || current == (index + 1) % self.frameEndTimes.count else {
                self.showCurrentFrame(attempts: attempts - 1, completion: completion)
                return
            }
            self.layer.contents = image
            self.shownImage = image
            self.shownIndex = index
            completion(true)
        }
    }

    func play() {
        guard frameEndTimes.isEmpty == false else { return }
        LivingPosterClock.shared.add(self)
    }

    func pause() {
        LivingPosterClock.shared.remove(self)
    }

    fileprivate func showFrame(at time: CFTimeInterval) {
        let index = frameIndex(at: timeline.position(at: time))
        let step = isFollowing ? Constant.followStep : 1
        // A frame that isn't decoded yet leaves the last one up: the animation skips rather than falls behind.
        if let frame = decoder.frame(at: index, step: step), frame.index != shownIndex {
            // A swap between its tears and a light while it's dark hand over the same image frame after frame.
            if frame.image !== shownImage {
                layer.contents = frame.image
                shownImage = frame.image
            }
            shownIndex = frame.index
        }
        guard timeline.isPlaying == false else {
            ticksSinceStopped = 0
            return
        }
        // A view that only followed the timeline has the frame it stopped on, and nothing left to follow. A frame
        // that won't decode isn't asked for forever.
        ticksSinceStopped += 1
        if shownIndex == index || shownIndex == index - index % step || ticksSinceStopped >= Constant.followAttempts {
            ticksSinceStopped = 0
            LivingPosterClock.shared.remove(self)
        }
    }

    private func frameIndex(at position: CFTimeInterval) -> Int {
        guard let total = frameEndTimes.last, total > 0 else { return 0 }
        let time = position.truncatingRemainder(dividingBy: total)
        var low = 0
        var high = frameEndTimes.count - 1
        while low < high {
            let middle = (low + high) / 2
            if frameEndTimes[middle] > time {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}

/// One display link for every playing animation, at the 30 frames a second living posters are made at, or at 60 while
/// a smooth animation plays. It stops, and time with it, while the app is in the background and while the device is
/// hot: posters keep the frame they show and carry on from it.
private final class LivingPosterClock: NSObject {
    static let shared = LivingPosterClock()

    private static let framesPerSecond: Float = 30
    private static let smoothFramesPerSecond: Float = 60

    private let views = NSHashTable<LivingPosterAnimationView>.weakObjects()
    private var link: CADisplayLink?
    private var rate = LivingPosterClock.framesPerSecond
    private var isInBackground = UIApplication.shared.applicationState == .background
    private var isSuspended = false

    /// Starts watching what stops every timeline, before any frame plays.
    static func watchSuspension() {
        _ = shared
    }

    override private init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.isInBackground = true
            self.updateSuspension()
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.isInBackground = false
            self.updateSuspension()
        }
        // The thermal state change can come from any thread.
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.updateSuspension()
        }
        updateSuspension()
    }

    private func updateSuspension() {
        let thermalState = ProcessInfo.processInfo.thermalState
        isSuspended = isInBackground || thermalState == .serious || thermalState == .critical
        LivingPosterTimeline.setSuspended(isSuspended)
        link?.isPaused = isSuspended
    }

    func add(_ view: LivingPosterAnimationView) {
        views.add(view)
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        rate = view.isSmooth ? LivingPosterClock.smoothFramesPerSecond : LivingPosterClock.framesPerSecond
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.isPaused = isSuspended
        // The common modes keep posters moving while a list scrolls.
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func remove(_ view: LivingPosterAnimationView) {
        views.remove(view)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let views = views.allObjects
        guard views.isEmpty == false else {
            link.invalidate()
            self.link = nil
            return
        }
        views.forEach { $0.showFrame(at: link.targetTimestamp) }
        // The views come and go a few at a time, so the rate follows them here, where they're all at hand.
        let isSmooth = views.contains { $0.isSmooth && $0.isFollowing == false }
        let rate = isSmooth ? LivingPosterClock.smoothFramesPerSecond : LivingPosterClock.framesPerSecond
        guard rate != self.rate else { return }
        self.rate = rate
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    }
}

/// Stays a few frames ahead of the one last asked for, on a lane it shares with other decoders, and keeps only those.
private final class LivingPosterFrameDecoder: @unchecked Sendable {
    private static let lookAhead = 3
    /// How long the step a view asked for stands after it last asked.
    private static let stepLifetime: CFTimeInterval = 0.25
    /// A screen of posters has dozens of decoders, and ImageIO lets one thread in at a time: with a thread each they
    /// mostly wait on each other. They take turns on these instead.
    private static let lanes = (0..<2).map { DispatchQueue(label: "tv.trakt.rippple.LivingPosterFrameDecoder.lane\($0)", qos: .utility) }
    /// Only used on the main thread.
    private static var nextLane = 0

    /// Only used on the queue.
    private let source: LivingPosterFrameSource
    /// One of the lanes. Playing frames wait behind whatever the main thread is doing, scrolling first of all.
    private let queue: DispatchQueue
    /// Only used on the main thread.
    private var durations: [CFTimeInterval]?
    private var openCompletions = [([CFTimeInterval]) -> Void]()

    private let lock = NSLock()
    private var frames = [Int: CGImage]()
    /// The frame made last, kept wherever the animation has got to since.
    private var latestFrame: (index: Int, image: CGImage)?
    private var frameCount = 0
    private var wantedIndex = 0
    private var isDecoding = false
    /// Every frame is made at 1, one in three at 3. A view on screen and one that only follows can share the decoder:
    /// the smallest step any of them asks for stands, so the one on screen gets every frame it shows.
    private var step = 1
    private var stepAskedAt: CFTimeInterval = 0

    private static let decoders = NSMapTable<NSString, LivingPosterFrameDecoder>.strongToWeakObjects()

    /// One decoder for each animation on screen: the views of a title are all at the same frame, so a title shown
    /// twice is decoded once, and the second view has its frame right away. Main thread only.
    static func shared(for key: String, source: () -> LivingPosterFrameSource) -> LivingPosterFrameDecoder {
        if let decoder = decoders.object(forKey: key as NSString) {
            return decoder
        }
        let decoder = LivingPosterFrameDecoder(source: source())
        decoders.setObject(decoder, forKey: key as NSString)
        return decoder
    }

    private init(source: LivingPosterFrameSource) {
        self.source = source
        queue = LivingPosterFrameDecoder.lanes[LivingPosterFrameDecoder.nextLane % LivingPosterFrameDecoder.lanes.count]
        LivingPosterFrameDecoder.nextLane += 1
    }

    /// Calls back on the main thread with the duration of each frame, none when the file can't be read.
    func open(completion: @escaping ([CFTimeInterval]) -> Void) {
        if let durations = durations {
            completion(durations)
            return
        }
        openCompletions.append(completion)
        guard openCompletions.count == 1 else { return }
        queue.async(qos: .userInitiated, flags: .enforceQoS) { [weak self] in
            guard let self = self else { return }
            let durations = self.source.open()
            self.lock.lock()
            self.frameCount = durations.count
            self.lock.unlock()
            DispatchQueue.main.async {
                self.durations = durations
                let completions = self.openCompletions
                self.openCompletions = []
                completions.forEach { $0(durations) }
            }
        }
    }

    /// Calls back on the main thread with the frame at `index`, however far it is. The poster waits for this one to
    /// show, so it doesn't wait behind the rest.
    func decode(_ index: Int, completion: @escaping (CGImage?) -> Void) {
        queue.async(qos: .userInitiated, flags: .enforceQoS) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            var image = self.frames[index]
            self.lock.unlock()
            if image == nil {
                image = self.source.frame(at: index)
            }
            self.lock.lock()
            self.frames[index] = image
            self.wantedIndex = index
            self.lock.unlock()
            DispatchQueue.main.async {
                completion(image)
            }
        }
    }

    /// The frame at `index` when it's decoded, and the frames after it start decoding. With a `step` above 1 it's the
    /// last frame the step lands on, and only those are made. When frames take longer to make than to play, none is
    /// ever ready on time: the one made last, a little behind, stands in, and the animation plays at the rate the
    /// device manages instead of standing still.
    func frame(at index: Int, step: Int) -> (index: Int, image: CGImage)? {
        lock.lock()
        defer { lock.unlock() }
        let now = CACurrentMediaTime()
        if step <= self.step || now - stepAskedAt > LivingPosterFrameDecoder.stepLifetime {
            self.step = max(step, 1)
            stepAskedAt = now
        }
        let index = index - index % self.step
        wantedIndex = index
        if isDecoding == false, nextMissingIndex() != nil {
            isDecoding = true
            queue.async { [weak self] in
                guard let self = self else { return }
                self.decodeAhead()
            }
        }
        if let image = frames[index] {
            return (index, image)
        }
        guard let latestFrame = latestFrame, frameCount > 0,
              (index - latestFrame.index + frameCount) % frameCount <= frameCount / 2 else { return nil }
        return latestFrame
    }

    /// Decodes a few of the frames it lacks, then goes to the back of its lane when it lacks more: an animation that
    /// is slow to decode takes turns with the others instead of keeping them waiting.
    private func decodeAhead() {
        for _ in 0...LivingPosterFrameDecoder.lookAhead {
            lock.lock()
            let ahead = Set((0...LivingPosterFrameDecoder.lookAhead).map { index(ahead: $0) })
            frames = frames.filter { ahead.contains($0.key) }
            guard let index = nextMissingIndex() else {
                isDecoding = false
                lock.unlock()
                return
            }
            lock.unlock()

            let image = source.frame(at: index)
            lock.lock()
            guard let image = image else {
                isDecoding = false
                lock.unlock()
                return
            }
            frames[index] = image
            latestFrame = (index, image)
            lock.unlock()
        }
        lock.lock()
        guard nextMissingIndex() != nil else {
            isDecoding = false
            lock.unlock()
            return
        }
        lock.unlock()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.decodeAhead()
        }
    }

    /// Called with the lock held.
    private func nextMissingIndex() -> Int? {
        guard frameCount > 0 else { return nil }
        for offset in 0...LivingPosterFrameDecoder.lookAhead where frames[index(ahead: offset)] == nil {
            return index(ahead: offset)
        }
        return nil
    }

    /// The frame shown `offset` frames after the wanted one, going by the step and back to the first frame at the end
    /// of the loop. Called with the lock held.
    private func index(ahead offset: Int) -> Int {
        let shownCount = max((frameCount + step - 1) / step, 1)
        return (wantedIndex / step + offset) % shownCount * step
    }
}
