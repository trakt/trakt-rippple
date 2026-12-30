//
//  ImagesManager.swift
//  Rippple
//
//  Created by Kevin Cador on 31/12/2018.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@preconcurrency import Kingfisher
import LRUCache
import Moya
import Receiver
import TinyStorage
import UIKit
import Vision

public extension CGImage {
    func faceCrop(margin: CGFloat = 200, completion: @escaping (FaceCropResult) -> Void) {
        let req = VNDetectFaceRectanglesRequest { request, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            guard let results = request.results, !results.isEmpty else {
                completion(.notFound)
                return
            }

            var faces: [VNFaceObservation] = []
            for result in results {
                guard let face = result as? VNFaceObservation else { continue }
                faces.append(face)
            }

            let croppingRect = self.getCroppingRect(for: faces, margin: margin)
            let faceImage = self.cropping(to: croppingRect)

            guard let result = faceImage else {
                completion(.notFound)
                return
            }
            completion(.success(result))
        }

        do {
            try VNImageRequestHandler(cgImage: self, options: [:]).perform([req])
        } catch {
            completion(.failure(error))
        }
    }

    private func getCroppingRect(for faces: [VNFaceObservation], margin: CGFloat) -> CGRect {
        var totalX = CGFloat(0)
        var totalY = CGFloat(0)
        var totalW = CGFloat(0)
        var totalH = CGFloat(0)
        var minX = CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        let numFaces = CGFloat(faces.count)

        for face in faces {
            let w = face.boundingBox.width * CGFloat(width)
            let h = face.boundingBox.height * CGFloat(height)
            let x = face.boundingBox.origin.x * CGFloat(width)
            let y = (1 - face.boundingBox.origin.y) * CGFloat(height) - h
            totalX += x
            totalY += y
            totalW += w
            totalH += h
            minX = .minimum(minX, x)
            minY = .minimum(minY, y)
        }

        let avgX = totalX / numFaces
        let avgY = totalY / numFaces
        let avgW = totalW / numFaces
        let avgH = totalH / numFaces

        let offset = margin + avgX - minX

        return CGRect(x: avgX - offset, y: avgY - offset, width: avgW + (offset * 2), height: avgH + (offset * 2))
    }
}

public enum FaceCropResult {
    case success(CGImage)
    case notFound
    case failure(Error)
}

struct FaceFilter: ImageProcessor {
    var size: CGFloat

    var identifier: String {
        "com.rippple.FaceFilter.\(size)"
    }

    func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> Image? {
        switch item {
        case .image(let image):
            guard let cgImage = image.cgImage else { return image }
            let semaphore = DispatchSemaphore(value: 1)
            var newImage = image
            cgImage.faceCrop(margin: size) { result in
                switch result {
                case .success(let cgImage):
                    newImage = UIImage(cgImage: cgImage)
                case .notFound, .failure:
                    break
                }
                semaphore.signal()
            }
            semaphore.wait()
            return newImage
        case .data(let data):
            guard let image = KingfisherWrapper.image(data: data, options: ImageCreatingOptions()) else { return nil }
            guard let cgImage = image.cgImage else { return image }
            let semaphore = DispatchSemaphore(value: 1)
            var newImage = image
            cgImage.faceCrop(margin: size) { result in
                switch result {
                case .success(let cgImage):
                    newImage = UIImage(cgImage: cgImage)
                case .notFound, .failure:
                    break
                }
                semaphore.signal()
            }
            semaphore.wait()
            return newImage
        }
    }
}

struct SepiaFilter: CIImageProcessor {
    let identifier = "com.rippple.SepiaFilter"

    let filter = Filter { input in
        guard let filter = CIFilter(name: "CIPhotoEffectMono") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        return filter.outputImage
    }
}

final class ImagesManager {
    private let disposeBag = DisposeBag()

    struct CacheStats {
        let memoryExpirationDescription: String
        let diskExpirationDescription: String
        let diskSizeLimit: UInt
        let diskSize: UInt
    }

    /// The file TMDb named for each image in this run. An image is loaded from its file only once TMDb has named it,
    /// so an image that got another file shows the new one.
    private let pathsNamedThisRun = NSCache<NSString, NSString>()

    /// The plain posters in memory, by title. An entry lasts as long as a view or Kingfisher's memory cache holds its
    /// image. Main thread only.
    private let postersInMemory = NSMapTable<NSString, UIImage>.strongToWeakObjects()

    /// A file TMDb named for an image, with the language of the text on it, nil when it has none.
    private struct ImageFile: Codable, Equatable {
        let path: String
        let language: String?
    }

    /// The TMDb file each image's cached sizes were made from, kept between launches. Every size of an image is
    /// cached under it, so they all show the same picture.
    private let imagePaths = LRUCache<String, ImageFile>(countLimit: 10000)
    private static let imagePathsStorage = TinyStorage(insideDirectory: URL.cachesDirectory, name: "rippple-tmdb-image-paths")
    private static let imagePathsStorageKey = "ImagesManager.imagePaths"
    private var isSavingImagePathsSoon = false
    /// The TMDb image each view shows. A view loads its image again when TMDb names another file for it. Main thread
    /// only.
    private let imageViews = NSMapTable<UIView, NSString>.weakToStrongObjects()

    enum CacheMode: String, CaseIterable, Hashable {
        case balanced
        case offlineFirst
        case alwaysFresh

        var name: String {
            switch self {
            case .balanced: return String(localized: "Balanced")
            case .offlineFirst: return String(localized: "Offline")
            case .alwaysFresh: return String(localized: "Freshest")
            }
        }

        var description: String {
            switch self {
            case .balanced: return String(localized: "Balances caching and freshness.")
            case .offlineFirst: return String(localized: "Prioritizes cached images.")
            case .alwaysFresh: return String(localized: "Prioritizes fresh (online) images.")
            }
        }
    }

    enum ImageType {
        case poster
        case backdrop
        case profile
        case logo
    }

    /// Trakt artwork slots on `media.trakt.tv`.
    enum TraktImageKind: String {
        case poster
        case fanart
        case logo
        case screenshot
        case headshot

        /// Width of the `medium` variant; `full` is the next size up.
        fileprivate var mediumWidth: CGFloat {
            switch self {
            case .poster, .headshot: return 600
            case .fanart, .screenshot: return 1280
            case .logo: return 400
            }
        }
    }

    /// Media whose Trakt artwork can stand in for a missing TMDb image.
    enum TraktImageTarget {
        case movie(Movie)
        case show(Show)
        case season(Season)
        case episode(Episode)
        case person(Person)

        /// The `media.trakt.tv` folder of the media. Nil without a Trakt id.
        fileprivate var path: String? {
            switch self {
            case .movie(let movie): return movie.identifiers.trakt.map { "movies/\($0)" }
            case .show(let show): return show.identifiers.trakt.map { "shows/\($0)" }
            case .season(let season): return season.identifiers.trakt.map { "seasons/\($0)" }
            case .episode(let episode): return episode.identifiers.trakt.map { "episodes/\($0)" }
            case .person(let person): return person.ids.trakt.map { "people/\($0)" }
            }
        }
    }

    private let configurationLock = NSLock()
    private var baseURL: URL = .init(string: "https://image.tmdb.org/t/p/")!

    private var posterSizes: [String] = ["w92", "w154", "w185", "w342", "w500", "w780", "original"]
    private var backdropSizes: [String] = ["w300", "w780", "w1280", "original"]
    private var profileSizes: [String] = ["w45", "w185", "h632", "original"]
    private var logoSizes: [String] = ["w45", "w92", "w154", "w185", "w300", "w500", "original"]

    private static let expirationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 1
        formatter.unitsStyle = .full
        formatter.zeroFormattingBehavior = .dropAll
        return formatter
    }()

    /// Kingfisher writes a resized JPEG to disk at full quality, several times the size of the file it came from and
    /// as much slower to read back.
    private static let cacheSerializer: DefaultCacheSerializer = {
        var serializer = DefaultCacheSerializer()
        serializer.compressionQuality = 0.8
        return serializer
    }()

    private static let cacheModeKey = "GeneralSettings.imageCacheMode"
    private let diskExpirationQueue = DispatchQueue(label: "tv.trakt.rippple.images.disk-expiration", qos: .utility)

    private(set) var cacheMode: CacheMode = UserDefaults.standard.string(forKey: ImagesManager.cacheModeKey)
        .flatMap(CacheMode.init(rawValue:)) ?? .balanced

    private init() {
        applyCacheMode()
        for (name, file) in ImagesManager.imagePathsStorage.retrieve(type: [String: ImageFile].self, forKey: ImagesManager.imagePathsStorageKey) ?? [:] {
            imagePaths.setValue(file, forKey: name)
        }
    }

    static let shared = ImagesManager()

    /// Switches to `mode` and keeps the images on disk that are still fresh enough for it. `completion` runs once
    /// the ones that aren't are removed.
    func updateCacheMode(_ mode: CacheMode, completion: @escaping () -> Void) {
        guard mode != cacheMode else {
            completion()
            return
        }
        cacheMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: ImagesManager.cacheModeKey)
        applyCacheMode()
        ImageCache.default.clearMemoryCache()
        applyDiskExpirationToStoredImages(completion: completion)
    }

    /// Removes every cached image, in memory and on disk.
    func clearCache(completion: @escaping () -> Void) {
        ImageCache.default.clearMemoryCache()
        ImageCache.default.clearDiskCache {
            DispatchQueue.main.async {
                completion()
            }
        }
    }

    /// Kingfisher stamps an image's expiration on its file when it's written, so a new expiration only reaches new
    /// images. This dates each stored image again from when it was last shown, then lets Kingfisher remove the ones
    /// past it and the oldest ones over the size limit.
    private func applyDiskExpirationToStoredImages(completion: @escaping () -> Void) {
        let cache = ImageCache.default
        let directoryURL = cache.diskStorage.directoryURL

        // One pass at a time, each with the mode current when it runs, so quick switches end on the last mode.
        diskExpirationQueue.async {
            let expiration = cache.diskStorage.config.expiration
            // Living poster stills never expire: their expiration is far past what any mode keeps.
            let neverExpiringAfter = Date().addingTimeInterval(365 * 24 * 60 * 60)
            let fileManager = FileManager.default
            let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
            let files = (try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: Array(keys))) ?? []
            for file in files {
                // Kingfisher keeps the last access in the creation date and the expiration in the modification date.
                guard let values = try? file.resourceValues(forKeys: keys),
                      let lastAccessDate = values.creationDate,
                      let currentExpirationDate = values.contentModificationDate,
                      currentExpirationDate < neverExpiringAfter else { continue }
                let expirationDate: Date
                switch expiration {
                case .never:
                    expirationDate = .distantFuture
                case .seconds(let seconds):
                    expirationDate = lastAccessDate.addingTimeInterval(seconds)
                case .days(let days):
                    expirationDate = lastAccessDate.addingTimeInterval(TimeInterval(days) * 24 * 60 * 60)
                case .date(let date):
                    expirationDate = date
                case .expired:
                    expirationDate = .distantPast
                }
                try? fileManager.setAttributes([.modificationDate: expirationDate], ofItemAtPath: file.path)
            }
            // Called directly: `cleanExpiredDiskCache` never calls back when a file can't be removed.
            _ = try? cache.diskStorage.removeExpiredValues()
            _ = try? cache.diskStorage.removeSizeExceededValues()
            DispatchQueue.main.async {
                completion()
            }
        }
    }

    private func applyCacheMode() {
        let cache = ImageCache.default

        switch cacheMode {
        case .balanced:
            cache.memoryStorage.config.expiration = .seconds(12 * 60 * 60) // 12 hours
            cache.diskStorage.config.expiration = .days(30)
            cache.diskStorage.config.sizeLimit = 512 * 1024 * 1024 // 512 MB

        case .offlineFirst:
            cache.memoryStorage.config.expiration = .days(7)
            cache.diskStorage.config.expiration = .days(90)
            cache.diskStorage.config.sizeLimit = 1024 * 1024 * 1024 // 1 GB

        case .alwaysFresh:
            cache.memoryStorage.config.expiration = .seconds(10 * 60) // 10 minutes
            cache.diskStorage.config.expiration = .days(2)
            cache.diskStorage.config.sizeLimit = 256 * 1024 * 1024 // 256 MB
        }
    }

    private func expirationDescription(_ expiration: StorageExpiration) -> String {
        switch expiration {
        case .never:
            return String(localized: "Never")
        case .expired:
            return String(localized: "Expired")
        case .seconds(let seconds):
            let interval = TimeInterval(seconds)
            return ImagesManager.expirationFormatter.string(from: interval) ?? String(format: NSLocalizedString("%@ seconds", comment: ""), "\(Int(seconds))")
        case .days(let days):
            if days == 1 {
                return String(localized: "1 day")
            }
            return String(format: NSLocalizedString("%@ days", comment: ""), "\(days)")
        default:
            return ""
        }
    }

    func loadCacheStats(completion: @escaping (CacheStats) -> Void) {
        let cache = ImageCache.default

        let memoryExpirationDescription = expirationDescription(cache.memoryStorage.config.expiration)
        let diskExpirationDescription = expirationDescription(cache.diskStorage.config.expiration)
        let diskSizeLimit = cache.diskStorage.config.sizeLimit

        cache.calculateDiskStorageSize { result in
            let diskSize: UInt
            switch result {
            case .success(let size):
                diskSize = size
            case .failure:
                diskSize = 0
            }

            let stats = CacheStats(memoryExpirationDescription: memoryExpirationDescription,
                                   diskExpirationDescription: diskExpirationDescription,
                                   diskSizeLimit: diskSizeLimit,
                                   diskSize: diskSize)
            completion(stats)
        }
    }

    func options(adding extra: KingfisherOptionsInfo = []) -> KingfisherOptionsInfo {
        // TMDb images are cached under their id, not their file, so an image kept alive by every view would never pick
        // up new artwork: each one expires a fixed time after it's downloaded.
        var base: KingfisherOptionsInfo = [.diskCacheAccessExtendingExpiration(.none),
                                           .cacheSerializer(ImagesManager.cacheSerializer)]

        switch cacheMode {
        case .balanced, .offlineFirst:
            // An image is drawn at more than one size. With the file kept, another size is made from it instead of
            // downloaded again.
            base.append(.cacheOriginalImage)
        case .alwaysFresh:
            base.append(.fromMemoryCacheOrRefresh)
        }

        base.append(contentsOf: extra)
        return base
    }

    /// Options for the avatar at `avatarURL`. An avatar is drawn at many sizes and Trakt has it in one, so the file is
    /// kept and every size is made from it.
    func avatarOptions(for avatarURL: URL, adding extra: KingfisherOptionsInfo = []) -> KingfisherOptionsInfo {
        var base: KingfisherOptionsInfo = [.cacheOriginalImage, .backgroundDecode]

        // Trakt gives an avatar another address when it changes, so the one kept is never out of date. A Gravatar
        // keeps its address when its image changes, so it expires like any other image.
        let isVersioned = URLComponents(url: avatarURL, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "v" } ?? false
        if isVersioned, avatarURL == UserManager.shared.currentUser?.images?.avatar.full {
            base.append(contentsOf: [.diskCacheExpiration(.never), .memoryCacheExpiration(.never)])
        }

        base.append(contentsOf: extra)
        return base
    }

    func imageURL(for providerLogoURL: String) -> URL? {
        let baseURL = withConfigurationLock { self.baseURL }
        return URL(string: "\(baseURL)original/\(providerLogoURL)")
    }

    func imageURL(with filePath: String, with size: CGSize, for type: ImageType) -> URL? {
        let baseURL = withConfigurationLock { self.baseURL }
        return URL(string: "\(baseURL)\(sizeName(for: size, type: type))/\(filePath)")
    }

    /// The TMDb size folder, such as `w342`, that fits `size`.
    private func sizeName(for size: CGSize, type: ImageType) -> String {
        let (posterSizes, backdropSizes, profileSizes) = withConfigurationLock {
            (self.posterSizes, self.backdropSizes, self.profileSizes)
        }

        switch type {
        case .poster:
            for posterSize in posterSizes where posterSize.hasPrefix("w") {
                if let posterWidth = Float(posterSize.dropFirst()) {
                    if posterWidth > Float(size.width) {
                        return posterSize
                    }
                }
            }
            return "original"
        case .backdrop:
            for posterSize in backdropSizes where posterSize.hasPrefix("w") {
                if let posterWidth = Float(posterSize.dropFirst()) {
                    if posterWidth > Float(size.width) {
                        return posterSize
                    }
                }
            }
            return "original"
        case .profile:
            for posterSize in profileSizes {
                if posterSize.hasPrefix("w") {
                    if let posterWidth = Float(posterSize.dropFirst()) {
                        if posterWidth > Float(size.width) {
                            return posterSize
                        }
                    }
                }
                if posterSize.hasPrefix("h") {
                    if let posterHeight = Float(posterSize.dropFirst()) {
                        if posterHeight > Float(size.height) {
                            return posterSize
                        }
                    }
                }
            }
            return "original"
        case .logo:
            for logoSize in logoSizes where logoSize.hasPrefix("w") {
                if let logoWidth = Float(logoSize.dropFirst()) {
                    if logoWidth > Float(size.width) {
                        return logoSize
                    }
                }
            }
            return "w500"
        }
    }

    private func withConfigurationLock<T>(_ work: () -> T) -> T {
        configurationLock.lock()
        defer { configurationLock.unlock() }
        return work()
    }

    // MARK: - Posters in memory

    private func posterInMemoryKey(for media: MediaModel) -> NSString? {
        switch media {
        case .movie(let movie):
            return movie.identifiers.trakt.map { "movie-\($0)" as NSString }
        case .show(let show), .episode(_, let show), .showProgress(let show, _):
            return show.identifiers.trakt.map { "show-\($0)" as NSString }
        case .season, .list:
            return nil
        }
    }

    /// A poster of `media` that is in memory already, at whatever size it was last drawn. It is there on the first
    /// frame, behind the poster a screen loads at its own size.
    func posterInMemory(of media: MediaModel) -> UIImage? {
        guard let key = posterInMemoryKey(for: media) else { return nil }
        return postersInMemory.object(forKey: key)
    }

    /// Keeps the largest poster drawn for a title.
    func notePosterInMemory(_ image: UIImage, of media: MediaModel) {
        guard let key = posterInMemoryKey(for: media) else { return }
        if let known = postersInMemory.object(forKey: key), known.size.width * known.scale > image.size.width * image.scale {
            return
        }
        postersInMemory.setObject(image, forKey: key)
    }

    // MARK: - Trakt fallback

    /// Trakt-hosted image for `target`, for use when TMDb has none. Built from the Trakt id, so it answers 404 when Trakt has none either.
    func traktImageURL(for target: TraktImageTarget, kind: TraktImageKind, size: CGSize) -> URL? {
        guard let path = target.path else { return nil }
        let variant = size.width > kind.mediumWidth ? "full" : "medium"
        return URL(string: "https://media.trakt.tv/\(path)/\(variant)/\(kind.rawValue).webp")
    }

    // MARK: - TMDb reachability

    /// Calls `completion` on the main thread with the TMDb hosts that sent no answer at all, which on some networks
    /// means they are blocked. Any HTTP answer, even an error, counts as reachable.
    func checkTmdbReachability(completion: @escaping ([String]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var unreachableHosts = [String]()
        let addUnreachable: (URL?) -> Void = { url in
            guard let host = url?.host else { return }
            lock.lock()
            unreachableHosts.append(host)
            lock.unlock()
        }

        let apiURL = URL(string: TmdbAPIConfiguration.baseURL)
        group.enter()
        TmdbAPIProvider.noCacheProvider.request(TmdbAPIService.configuration, callbackQueue: DispatchQueue.global(qos: .utility)) { result in
            if case .failure(let error) = result, error.response == nil {
                addUnreachable(apiURL)
            }
            group.leave()
        }

        // Any path does: a 404 still shows the host answers.
        if let imageURL = imageURL(with: "8cdWjvZQUExUUTzyp4t6EDMubfO.jpg", with: .zero, for: .poster) {
            group.enter()
            ImageDownloader.default.downloadImage(with: imageURL, options: [.forceRefresh]) { result in
                if case .failure(let error) = result,
                   case .responseError(reason: .URLSessionError) = error {
                    addUnreachable(imageURL)
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            completion(unreachableHosts.sorted())
        }
    }

    // MARK: - TMDb images

    /// A TMDb image a view shows for a title, person, season or episode. A season or an episode goes by its show's
    /// TMDb id.
    enum TmdbImage {
        case moviePoster(Int64)
        case showPoster(Int64)
        case seasonPoster(Int64, season: Int)
        case movieBackdrop(Int64)
        case showBackdrop(Int64)
        case episodeStill(Int64, season: Int, number: Int)
        case movieLogo(Int64)
        case showLogo(Int64)
        case personProfile(Int64)
    }

    /// Where `image` is at `size`, once TMDb has named its file in this run. A living poster's plain poster needs no
    /// answer from TMDb: it comes from the living poster index.
    fileprivate func imageURL(for image: TmdbImage, size: CGSize) -> URL? {
        if let livingPosterPath = image.livingPosterPath {
            return imageURL(with: livingPosterPath, with: size, for: .poster)
        }
        guard let path = pathsNamedThisRun.object(forKey: image.name as NSString) else { return nil }
        return imageURL(with: path as String, with: size, for: image.type)
    }

    /// The key `image` is cached under: its TMDb id and the file it was made from, not its URL. An image seen before
    /// shows without asking TMDb for its file, on a network that can't reach TMDb's API, and every size of it comes
    /// from the same file. Nil until TMDb has named that file, and for a living poster's plain poster, which keeps
    /// its URL key.
    fileprivate func cacheKey(for image: TmdbImage, size: CGSize) -> String? {
        guard image.livingPosterPath == nil, let path = imagePaths.value(forKey: image.name)?.path else { return nil }
        let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return "tmdb-\(image.name)-\(file)-\(sizeName(for: size, type: image.type))"
    }

    /// Calls `completion` with where `image` is at `size`, after asking TMDb for its file when needed, or with
    /// Trakt's own image when TMDb has none.
    fileprivate func imageURL(for image: TmdbImage?,
                              orTrakt target: TraktImageTarget,
                              kind: TraktImageKind,
                              size: CGSize,
                              completion: @escaping (URL?) -> Void) {
        let traktURL = traktImageURL(for: target, kind: kind, size: size)
        guard let image = image else {
            completion(traktURL)
            return
        }
        if let tmdbURL = imageURL(for: image, size: size) {
            completion(tmdbURL)
            return
        }
        requestPath(of: image) { [weak self] in
            guard let self = self else { return }
            completion(self.imageURL(for: image, size: size) ?? traktURL)
        }
    }

    /// Asks TMDb which file `image` is and keeps it. `completion` runs on the main thread, whatever TMDb answers.
    /// `view` is the one asking, if any.
    fileprivate func requestPath(of image: TmdbImage, for view: UIView? = nil, completion: @escaping () -> Void) {
        TmdbAPIProvider.provider.request(image.service, callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self, weak view] result in
            let file: TMDbImage?
            do {
                file = try image.file(in: result.get().filterSuccessfulStatusCodes())
            } catch {
                print("TMDb \(image.name) Error: \(error)")
                file = nil
            }

            DispatchQueue.main.async { [weak self, weak view] in
                guard let self = self else { return }
                if let file = file {
                    self.keepFile(ImageFile(path: file.filePath, language: file.language), of: image, requestedBy: view)
                }
                completion()
            }
        }
    }

    /// Keeps the file TMDb names for `image`. When it is another one than before, the views showing the image made
    /// it from the old file, so they load it again, except `requester`, which is about to. Main thread only.
    private func keepFile(_ file: ImageFile, of image: TmdbImage, requestedBy requester: UIView?) {
        pathsNamedThisRun.setObject(file.path as NSString, forKey: image.name as NSString)
        let knownFile = imagePaths.value(forKey: image.name)
        guard knownFile != file else { return }
        imagePaths.setValue(file, forKey: image.name)
        saveImagePathsSoon()

        guard knownFile?.path != file.path else { return }
        postersInMemory.removeAllObjects()
        for case let view as UIView in imageViews.keyEnumerator().allObjects
            where view !== requester && imageViews.object(forKey: view) == image.name as NSString {
            (view as? TmdbImageView)?.reload()
        }
    }

    /// Opening a screen names the files of many images at once, and each save writes the whole store.
    private func saveImagePathsSoon() {
        guard isSavingImagePathsSoon == false else { return }
        isSavingImagePathsSoon = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self else { return }
            self.isSavingImagePathsSoon = false
            var paths = [String: ImageFile]()
            for name in self.imagePaths.keys {
                paths[name] = self.imagePaths.value(forKey: name)
            }
            DispatchQueue.global(qos: .utility).async {
                ImagesManager.imagePathsStorage.store(paths, forKey: ImagesManager.imagePathsStorageKey)
            }
        }
    }

    /// The language of the text on the TMDb image `view` shows, nil when it has none or isn't known yet. Main thread
    /// only.
    fileprivate func language(ofImageIn view: UIView) -> String? {
        guard let name = imageViews.object(forKey: view) else { return nil }
        return imagePaths.value(forKey: name as String)?.language
    }

    /// Notes the TMDb image `view` shows, or that it shows none. Main thread only.
    fileprivate func note(_ image: TmdbImage?, in view: UIView) {
        if let image = image {
            imageViews.setObject(image.name as NSString, forKey: view)
        } else {
            imageViews.removeObject(forKey: view)
        }
    }

    func setup() {
        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.pathsNamedThisRun.removeAllObjects()
            ImageCache.default.clearMemoryCache()
        }.disposed(by: disposeBag)

        TmdbAPIProvider.provider.request(TmdbAPIService.configuration, callbackQueue: DispatchQueue.global(qos: .utility)) { [weak self] result in
            guard let self = self else { return }

            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    let configuration = try response.map(Configuration.self, using: TmdbAPIProvider.decoder)

                    self.withConfigurationLock {
                        if let baseURL = URL(string: configuration.images.baseURL) {
                            self.baseURL = baseURL
                        }

                        self.posterSizes = configuration.images.posterSizes
                        self.backdropSizes = configuration.images.backdropSizes
                        self.profileSizes = configuration.images.profileSizes
                    }

                } catch {
                    print("TmdbAPIService.configuration Error: \(error)")
                }
            case .failure(let error):
                print("TmdbAPIService.configuration Failure: \(error)")
            }
        }
    }
}

private extension ImagesManager.TmdbImage {
    /// Names the image in its cache keys and among the kept files.
    var name: String {
        switch self {
        case .moviePoster(let tmdbId): return "movie-poster-\(tmdbId)"
        case .showPoster(let tmdbId): return "show-poster-\(tmdbId)"
        case .seasonPoster(let tmdbId, let season): return "season-poster-\(tmdbId)-\(season)"
        case .movieBackdrop(let tmdbId): return "movie-backdrop-\(tmdbId)"
        case .showBackdrop(let tmdbId): return "show-backdrop-\(tmdbId)"
        case .episodeStill(let tmdbId, let season, let number): return "episode-still-\(tmdbId)-\(season)-\(number)"
        case .movieLogo(let tmdbId): return "movie-logo-\(tmdbId)"
        case .showLogo(let tmdbId): return "show-logo-\(tmdbId)"
        case .personProfile(let tmdbId): return "person-profile-\(tmdbId)"
        }
    }

    var type: ImagesManager.ImageType {
        switch self {
        case .moviePoster, .showPoster, .seasonPoster: return .poster
        case .movieBackdrop, .showBackdrop, .episodeStill: return .backdrop
        case .movieLogo, .showLogo: return .logo
        case .personProfile: return .profile
        }
    }

    var livingPosterPath: String? {
        switch self {
        case .moviePoster(let tmdbId): return LivingPosterManager.shared.posterPath(for: .movie, tmdbId: tmdbId)
        case .showPoster(let tmdbId): return LivingPosterManager.shared.posterPath(for: .show, tmdbId: tmdbId)
        default: return nil
        }
    }

    var service: TmdbAPIService {
        switch self {
        case .moviePoster(let tmdbId), .movieBackdrop(let tmdbId), .movieLogo(let tmdbId): return .movieImages(tmdbId)
        case .showPoster(let tmdbId), .showBackdrop(let tmdbId), .showLogo(let tmdbId): return .tvImages(tmdbId)
        case .seasonPoster(let tmdbId, let season): return .season(tmdbId, season)
        case .episodeStill(let tmdbId, let season, let number): return .episode(tmdbId, season, number)
        case .personProfile(let tmdbId): return .people(tmdbId)
        }
    }

    /// The file TMDb's answer to `service` names for the image. Nil when it has none that fits.
    func file(in response: Moya.Response) throws -> TMDbImage? {
        let decoder = TmdbAPIProvider.decoder
        switch self {
        case .moviePoster, .showPoster:
            let posters = try response.map(PostersImages.self, using: decoder).posters
            return posters.first { $0.language == "en" } ?? posters.first
        case .seasonPoster:
            let posters = try response.map(PostersOnlyImages.self, using: decoder).posters
            return posters.first { $0.language == "en" } ?? posters.first
        case .movieBackdrop, .showBackdrop:
            // A backdrop with a language has the title written on it: English reads for most users, and a title
            // with only other ones, often a foreign film, still gets its best.
            let backdrops = try response.map(PostersImages.self, using: decoder).backdrops
            return backdrops.first { $0.language == nil }
                ?? ImagesManager.TmdbImage.best(of: backdrops.filter { $0.language == "en" })
                ?? ImagesManager.TmdbImage.best(of: backdrops)
        case .episodeStill:
            return try response.map(StillsImages.self, using: decoder).stills.first
        case .movieLogo, .showLogo:
            // A logo in another language says nothing to most users, so there is none rather than that one.
            let logos = try response.map(PostersImages.self, using: decoder).logos.filter { $0.filePath.hasSuffix(".png") }
            return logos.first { $0.language == "en" } ?? logos.first { $0.language == nil }
        case .personProfile:
            return try ImagesManager.TmdbImage.best(of: response.map(ProfilesImages.self, using: decoder).profiles)
        }
    }

    /// The highest rated of `images`, the first of them on a tie.
    private static func best(of images: [TMDbImage]) -> TMDbImage? {
        return images.max { $0.voteAverage ?? 0 < $1.voteAverage ?? 0 }
    }
}

// MARK: - TMDb images cached by id

/// Stands for an image cached under a TMDb id key. It has no data of its own, so Kingfisher finds it in the cache or
/// fails.
private struct CachedTmdbImageProvider: ImageDataProvider {
    let cacheKey: String

    func data() async throws -> Data {
        throw KingfisherError.cacheError(reason: .imageNotExisting(key: cacheKey))
    }
}

// MARK: - Views showing a TMDb image

@preconcurrency @MainActor private protocol TmdbImageView: UIView {
    var filter: ImageProcessor! { get }
    var size: CGSize! { get }
    var imageOptions: KingfisherOptionsInfo { get }

    func setImage(with source: Source?, completion: @escaping @MainActor @Sendable (Result<RetrieveImageResult, KingfisherError>) -> Void)
    /// A load ended, and no other one replaced it.
    func imageDidLoad(_ isLoaded: Bool)
    /// Loads the image again, for when TMDb named another file for it.
    func reload()
}

@MainActor private extension TmdbImageView where Self: UIImageView {
    func setImage(with source: Source?, completion: @escaping @MainActor @Sendable (Result<RetrieveImageResult, KingfisherError>) -> Void) {
        kf.setImage(with: source, placeholder: nil, options: imageOptions, completionHandler: completion)
    }
}

@MainActor private extension TmdbImageView {
    var imageOptions: KingfisherOptionsInfo {
        ImagesManager.shared.options(adding: [.processor(filter), .backgroundDecode])
    }

    func imageDidLoad(_ isLoaded: Bool) {}

    /// Shows `image`: from its file when TMDb named it in this run, else from the cache, else by asking TMDb for the
    /// file. Trakt's own image stands in when TMDb has none.
    func loadImage(_ image: ImagesManager.TmdbImage?,
                   orTrakt target: ImagesManager.TraktImageTarget,
                   kind: ImagesManager.TraktImageKind,
                   ifCurrent isCurrent: @escaping () -> Bool) {
        ImagesManager.shared.note(image, in: self)
        guard let image = image else {
            show(traktSource(for: target, kind: kind), ifCurrent: isCurrent)
            return
        }
        if let source = source(of: image) {
            show(source, ifCurrent: isCurrent)
            return
        }

        let askTmdb = { [weak self] in
            guard let self = self else { return }
            ImagesManager.shared.requestPath(of: image, for: self) { [weak self] in
                guard let self = self, isCurrent() else { return }
                self.show(self.source(of: image) ?? self.traktSource(for: target, kind: kind), ifCurrent: isCurrent)
            }
        }
        // An image TMDb hasn't named the file of has no key, so nothing is cached for it. The lookup runs all the
        // same: it takes the place of the load still running for the image shown before, which would land here.
        let cacheKey = ImagesManager.shared.cacheKey(for: image, size: size) ?? "tmdb-\(image.name)-unnamed"
        show(.provider(CachedTmdbImageProvider(cacheKey: cacheKey)), ifCurrent: isCurrent, onFailure: askTmdb)
    }

    /// Shows the image of `source`, or none without a source. `onFailure` takes over a load that failed.
    private func show(_ source: Source?, ifCurrent isCurrent: @escaping () -> Bool, onFailure: (() -> Void)? = nil) {
        setImage(with: source) { [weak self] result in
            guard let self = self, isCurrent() else { return }

            switch result {
            case .success:
                self.imageDidLoad(true)
            case .failure(let error):
                if error.isTaskCancelled || error.isNotCurrentTask { return }
                if let onFailure = onFailure {
                    onFailure()
                } else {
                    self.imageDidLoad(false)
                }
            }
        }
    }

    private func source(of image: ImagesManager.TmdbImage) -> Source? {
        guard let imageURL = ImagesManager.shared.imageURL(for: image, size: size) else { return nil }
        return .network(KF.ImageResource(downloadURL: imageURL, cacheKey: ImagesManager.shared.cacheKey(for: image, size: size)))
    }

    private func traktSource(for target: ImagesManager.TraktImageTarget, kind: ImagesManager.TraktImageKind) -> Source? {
        ImagesManager.shared.traktImageURL(for: target, kind: kind, size: size).map { Source.network($0) }
    }
}

extension MediaModel {
    func backdropURL(with completion: @escaping (_ url: URL?) -> Void) {
        let size = CGSize(width: 780, height: 0)

        switch self {
        case .movie(let movie):
            ImagesManager.shared.imageURL(for: movie.identifiers.tmdb.map { .movieBackdrop($0) },
                                          orTrakt: .movie(movie), kind: .fanart, size: size, completion: completion)
        case .show(let show), .episode(_, let show):
            ImagesManager.shared.imageURL(for: show.identifiers.tmdb.map { .showBackdrop($0) },
                                          orTrakt: .show(show), kind: .fanart, size: size, completion: completion)
        case .season:
            completion(nil)
        case .list:
            completion(nil)
        case .showProgress:
            completion(nil)
        }
    }

    func posterURL(targetSize size: CGSize, with completion: @escaping (_ url: URL?) -> Void) {
        switch self {
        case .movie(let movie):
            ImagesManager.shared.imageURL(for: movie.identifiers.tmdb.map { .moviePoster($0) },
                                          orTrakt: .movie(movie), kind: .poster, size: size, completion: completion)
        case .show(let show):
            ImagesManager.shared.imageURL(for: show.identifiers.tmdb.map { .showPoster($0) },
                                          orTrakt: .show(show), kind: .poster, size: size, completion: completion)
        case .episode:
            completion(nil)
        case .season:
            completion(nil)
        case .list:
            completion(nil)
        case .showProgress:
            completion(nil)
        }
    }
}

final class PosterImageView: UIImageView, TmdbImageView {
    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0
    /// The size the poster gets once laid out, for a cell that loads its poster before its first layout.
    var layoutSize: CGSize?
    var isRounded = false
    var isBlurred = false
    var transitionDuration: TimeInterval?
    /// When false, only images coming from the network fade in; cached ones show right away.
    var fadesCachedImages = true
    /// When true, a poster on disk is read on the main thread and shows in the same frame. For a poster that must be
    /// there when its screen appears, never for a cell: the read holds up scrolling.
    var loadsDiskImageSynchronously = false

    var completion: ((Bool) -> Void)?
    var overrideBackgroundColor: UIColor?

    override var image: UIImage? {
        didSet {
            guard let image = image, isRounded == false, isBlurred == false,
                  let media: MediaModel = movie.map({ .movie($0) }) ?? show.map({ .show($0) }) else { return }
            ImagesManager.shared.notePosterInMemory(image, of: media)
        }
    }

    /// A poster plays its title's living poster preview over itself. The detail card, which shows the living poster
    /// itself, turns it off.
    var playsLivingPosterPreview = true
    /// See `LivingPosterPreviewView.isInContextMenuPreview`.
    var isInContextMenuPreview = false
    private var livingPosterPreviewView: LivingPosterPreviewView?

    private func updateLivingPosterPreview() {
        let playsPreview = playsLivingPosterPreview && isRounded == false && isBlurred == false
        let media: MediaModel? = playsPreview ? movie.map { .movie($0) } ?? show.map { .show($0) } : nil
        LivingPosterPreviewView.show(media, over: self, in: &livingPosterPreviewView)
        livingPosterPreviewView?.isInContextMenuPreview = isInContextMenuPreview
        livingPosterPreviewView?.transitionDuration = transitionDuration
        livingPosterPreviewView?.fadesCachedImages = fadesCachedImages
        livingPosterPreviewView?.onPlainPosterNeeded = { [weak self] in
            guard let self = self, self.isHoldingPlainPoster else { return }
            self.isHoldingPlainPoster = false
            self.reload()
        }
    }

    /// A title with a living poster shows it alone, without the plain poster first.
    private var isHoldingPlainPoster = false

    private func holdPlainPosterIfLiving() -> Bool {
        isHoldingPlainPoster = livingPosterPreviewView?.isExpectingLivingPoster ?? false
        if isHoldingPlainPoster {
            // No new load replaces the one still running for the title shown before, which would put its poster here
            // when it finishes.
            kf.cancelDownloadTask()
            kf.setImage(with: nil as Resource?)
        }
        return isHoldingPlainPoster
    }

    var movie: Movie? {
        didSet {
            if movie == oldValue { return }
            updateLivingPosterPreview()
            if movie != nil {
                show = nil
                season = nil
                reload()
            }
        }
    }

    var show: Show? {
        didSet {
            if show == oldValue { return }
            updateLivingPosterPreview()
            if show != nil {
                movie = nil
                season = nil
                reload()
            }
        }
    }

    var season: (Show, Season)? {
        didSet {
            if season?.0 == oldValue?.0, season?.1 == oldValue?.1 { return }
            if season != nil {
                movie = nil
                show = nil
                reload()
            }
        }
    }

    /// Loads the poster again, for when its title or season got another one.
    func reload() {
        guard movie != nil || show != nil || season != nil else { return }
        setup()
        image = nil

        if let movie = movie {
            guard holdPlainPosterIfLiving() == false else { return }
            loadImage(movie.identifiers.tmdb.map { .moviePoster($0) }, orTrakt: .movie(movie), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return movie == self.movie
            }
        } else if let show = show {
            guard holdPlainPosterIfLiving() == false else { return }
            loadImage(show.identifiers.tmdb.map { .showPoster($0) }, orTrakt: .show(show), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return show == self.show
            }
        } else if let season = season {
            loadImage(season.0.identifiers.tmdb.map { .seasonPoster($0, season: season.1.number) }, orTrakt: .season(season.1), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return season.0 == self.season?.0 && season.1 == self.season?.1
            }
        }
    }

    private func setup() {
        let viewSize = layoutSize ?? bounds.size
        size = if viewSize.width == 0 {
            CGSize(width: 300, height: 300 * 1.5)
        } else {
            viewSize
        }
        size = if size.width == size.height {
            CGSize(width: bounds.size.width, height: bounds.size.width * 1.5)
        } else {
            size
        }

        size = size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif
        contentMode = .scaleAspectFill
        if isRounded {
            if isBlurred {
                filter = RoundCornerImageProcessor(cornerRadius: bounds.size.height / 2.0,
                                                   targetSize: size) |>
                    BlurImageProcessor(blurRadius: 10)
            } else {
                filter = RoundCornerImageProcessor(cornerRadius: bounds.size.height / 2.0,
                                                   targetSize: size)
            }
        } else {
            if isBlurred {
                filter = DownsamplingImageProcessor(size: size) |>
                    BlurImageProcessor(blurRadius: 10)
            } else {
                filter = DownsamplingImageProcessor(size: size)
            }
        }
        backgroundColor = overrideBackgroundColor ?? UIColor.tertiarySystemFill
    }

    fileprivate var imageOptions: KingfisherOptionsInfo {
        var options: KingfisherOptionsInfo = [
            .processor(filter),
            loadsDiskImageSynchronously ? .loadDiskFileSynchronously : .backgroundDecode
        ]

        if let transitionDuration = transitionDuration {
            if fadesCachedImages {
                options.append(.forceTransition)
            }
            options.append(.transition(.fade(transitionDuration)))
        }

        return ImagesManager.shared.options(adding: options)
    }

    fileprivate func imageDidLoad(_ isLoaded: Bool) {
        completion?(isLoaded)
    }
}

final class PeopleProfileImageView: UIImageView, TmdbImageView {
    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0

    var person: Person? {
        didSet {
            reload()
        }
    }

    private func setup() {
        size = bounds.size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif
        contentMode = .scaleAspectFill
        filter = FaceFilter(size: size.width / 2) |>
            DownsamplingImageProcessor(size: size) |>
            SepiaFilter()
        backgroundColor = UIColor.tertiarySystemFill
    }

    fileprivate func reload() {
        setup()

        guard let person = person else { return }

        image = nil
        loadImage(person.ids.tmdb.map { .personProfile($0) }, orTrakt: .person(person), kind: .headshot) { [weak self] in
            guard let self = self else { return false }
            return person.ids == self.person?.ids
        }
    }
}

final class BigPeopleProfileImageView: UIImageView, TmdbImageView {
    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0
    var transitionDuration: TimeInterval?

    var person: Person? {
        didSet {
            reload()
        }
    }

    private func setup() {
        size = bounds.size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif
        contentMode = .scaleAspectFill
        filter = DownsamplingImageProcessor(size: size)
        backgroundColor = UIColor.tertiarySystemFill
    }

    fileprivate var imageOptions: KingfisherOptionsInfo {
        var options: KingfisherOptionsInfo = [
            .processor(filter),
            .loadDiskFileSynchronously
        ]

        if let transitionDuration = transitionDuration {
            options.append(.forceTransition)
            options.append(.transition(.fade(transitionDuration)))
        }

        return ImagesManager.shared.options(adding: options)
    }

    fileprivate func reload() {
        setup()

        guard let person = person else { return }

        image = nil
        loadImage(person.ids.tmdb.map { .personProfile($0) }, orTrakt: .person(person), kind: .headshot) { [weak self] in
            guard let self = self else { return false }
            return person.ids == self.person?.ids
        }
    }
}

final class PosterButton: UIButton, TmdbImageView {
    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0
    var isRounded = false

    override func setImage(_ image: UIImage?, for state: UIControl.State) {
        super.setImage(image, for: state)
        guard let image = image, state == .normal, isRounded == false,
              let media: MediaModel = movie.map({ .movie($0) }) ?? show.map({ .show($0) }) else { return }
        ImagesManager.shared.notePosterInMemory(image, of: media)
    }

    /// Loads the poster again, for when its title or season got another one.
    func reload() {
        guard movie != nil || show != nil || season != nil else { return }
        setup()
        setImage(nil, for: .normal)

        if let movie = movie {
            guard holdPlainPosterIfLiving() == false else { return }
            loadImage(movie.identifiers.tmdb.map { .moviePoster($0) }, orTrakt: .movie(movie), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return movie == self.movie
            }
        } else if let show = show {
            guard holdPlainPosterIfLiving() == false else { return }
            loadImage(show.identifiers.tmdb.map { .showPoster($0) }, orTrakt: .show(show), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return show == self.show
            }
        } else if let season = season {
            loadImage(season.0.identifiers.tmdb.map { .seasonPoster($0, season: season.1.number) }, orTrakt: .season(season.1), kind: .poster) { [weak self] in
                guard let self = self else { return false }
                return season.0 == self.season?.0 && season.1 == self.season?.1
            }
        }
    }

    private var livingPosterPreviewView: LivingPosterPreviewView?

    private func updateLivingPosterPreview() {
        let media: MediaModel? = isRounded ? nil : movie.map { .movie($0) } ?? show.map { .show($0) }
        LivingPosterPreviewView.show(media, over: self, in: &livingPosterPreviewView)
        // Its posters never fade in.
        livingPosterPreviewView?.transitionDuration = nil
        livingPosterPreviewView?.onPlainPosterNeeded = { [weak self] in
            guard let self = self, self.isHoldingPlainPoster else { return }
            self.isHoldingPlainPoster = false
            self.reload()
        }
    }

    /// A title with a living poster shows it alone, without the plain poster first.
    private var isHoldingPlainPoster = false

    private func holdPlainPosterIfLiving() -> Bool {
        isHoldingPlainPoster = livingPosterPreviewView?.isExpectingLivingPoster ?? false
        if isHoldingPlainPoster {
            // No new load replaces the one still running for the title shown before, which would put its poster here
            // when it finishes.
            kf.cancelImageDownloadTask()
            kf.setImage(with: nil as Resource?, for: .normal)
        }
        return isHoldingPlainPoster
    }

    var movie: Movie? {
        didSet {
            if movie == oldValue { return }
            updateLivingPosterPreview()
            if movie != nil {
                show = nil
                season = nil
                reload()
            }
        }
    }

    var show: Show? {
        didSet {
            if show == oldValue { return }
            updateLivingPosterPreview()
            if show != nil {
                movie = nil
                season = nil
                reload()
            }
        }
    }

    var season: (Show, Season)? {
        didSet {
            if season?.0 == oldValue?.0, season?.1 == oldValue?.1 { return }
            if season != nil {
                movie = nil
                show = nil
                reload()
            }
        }
    }

    private func setup() {
        size = bounds.size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif
        contentMode = .scaleAspectFill
        if isRounded {
            filter = RoundCornerImageProcessor(cornerRadius: bounds.size.height / 2.0,
                                               targetSize: size)
        } else {
            filter = DownsamplingImageProcessor(size: size)
        }
        backgroundColor = UIColor.tertiarySystemFill
    }

    fileprivate func setImage(with source: Source?, completion: @escaping @MainActor @Sendable (Result<RetrieveImageResult, KingfisherError>) -> Void) {
        kf.setImage(with: source, for: .normal, placeholder: nil, options: imageOptions, completionHandler: completion)
    }
}

// MARK: String Helper

/// Example = Ex
/// For Example = FE
/// for example = fe
/// "" = DP
public extension String {
    var initials: String {
        let words = components(separatedBy: .whitespacesAndNewlines)

        // to identify letters
        let letters = CharacterSet.letters
        var firstChar = ""
        var secondChar = ""
        var firstCharFoundIndex: Int = -1
        var firstCharFound = false
        var secondCharFound = false

        for (index, item) in words.enumerated() {
            if item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }

            // browse through the rest of the word
            for char in item.unicodeScalars where letters.contains(char) { // check if its a aplha
                if !firstCharFound {
                    firstChar = String(char)
                    firstCharFound = true
                    firstCharFoundIndex = index

                } else if !secondCharFound {
                    secondChar = String(char)
                    if firstCharFoundIndex != index {
                        secondCharFound = true
                    }

                    break
                } else {
                    break
                }
            }
        }

        if firstChar.isEmpty && secondChar.isEmpty {
            firstChar = ""
            secondChar = ""
        }

        return firstChar + secondChar
    }
}

final class BackdropImageView: UIImageView, TmdbImageView {
    /// The language of the text on the backdrop shown, nil when it has none. A backdrop with a language has the
    /// title written on it.
    var imageLanguage: String? {
        return ImagesManager.shared.language(ofImageIn: self)
    }

    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0
    var isRounded = false
    var isBlurred = false
    var transitionDuration: TimeInterval?
    /// When false, only images coming from the network fade in; cached ones show right away.
    var fadesCachedImages = true
    /// When false, images show right away, without the fade episode stills get on their own.
    var fadesImages = true
    /// When true, a backdrop on disk is read on the main thread and shows in the same frame. For a backdrop that must
    /// be there when its screen appears, never for a cell: the read holds up scrolling.
    var loadsDiskImageSynchronously = false

    /// When true, a change of `showEpisodeSpoilers` keeps the image on screen until the other one dissolves over it.
    var dissolvesSpoilerChanges = false
    private var keepsImageWhileLoading = false

    var completion: ((Bool) -> Void)?
    var overrideBackgroundColor: UIColor?

    var showEpisodeSpoilers = true {
        didSet {
            guard showEpisodeSpoilers != oldValue,
                  media?.episode != nil else { return }
            keepsImageWhileLoading = dissolvesSpoilerChanges && image != nil
            loadCurrentBackdrop()
        }
    }

    var media: MediaModel? {
        didSet {
            if media == oldValue { return }
            keepsImageWhileLoading = false
            loadCurrentBackdrop()
        }
    }

    /// Loads the backdrop again for the view's current size. The image on screen stays until the new one dissolves over it.
    func reloadKeepingImage() {
        keepsImageWhileLoading = image != nil
        loadCurrentBackdrop()
    }

    private func loadCurrentBackdrop() {
        kf.cancelDownloadTask()
        guard let media = media else { return }

        switch media {
        case .movie:
            loadMovieBackdrop()
        case .show:
            loadShowBackdrop()
        case .episode:
            if showEpisodeSpoilers {
                loadEpisodeBackdrop()
            } else {
                loadShowBackdrop()
            }
        case .season:
            break
        case .list:
            break
        case .showProgress:
            break
        }
    }

    private func setup() {
        size = bounds.size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif
        if isBlurred {
            // A blur hides detail, so the smallest file is enough: TMDb's smallest backdrop is w300. The size stays
            // the same whatever the view's bounds, so the cached blurred image is always found.
            size = CGSize(width: 299, height: 299)
        }
        contentMode = .scaleAspectFill
        if isRounded {
            filter = RoundCornerImageProcessor(cornerRadius: bounds.size.height / 2.0,
                                               targetSize: size)
        } else if isBlurred {
            filter = DownsamplingImageProcessor(size: size) |>
                BlurImageProcessor(blurRadius: 10)
        } else {
            filter = DownsamplingImageProcessor(size: size)
        }
        backgroundColor = overrideBackgroundColor ?? UIColor.tertiarySystemFill
    }

    fileprivate var imageOptions: KingfisherOptionsInfo {
        var options: KingfisherOptionsInfo = [
            .processor(filter),
            loadsDiskImageSynchronously ? .loadDiskFileSynchronously : .backgroundDecode
        ]
        let defaultTransitionDuration: TimeInterval? = media?.episode != nil && showEpisodeSpoilers ? 0.6 : nil

        if keepsImageWhileLoading {
            options.append(contentsOf: [.keepCurrentImageWhileLoading, .forceTransition, .transition(.fade(0.3))])
        } else if fadesImages, let duration = transitionDuration ?? defaultTransitionDuration {
            if fadesCachedImages {
                options.append(.forceTransition)
            }
            options.append(.transition(.fade(duration)))
        }

        return ImagesManager.shared.options(adding: options)
    }

    private func clearImageUnlessKept() {
        if keepsImageWhileLoading == false {
            image = nil
        }
    }

    fileprivate func imageDidLoad(_ isLoaded: Bool) {
        keepsImageWhileLoading = false
        completion?(isLoaded)
    }

    fileprivate func reload() {
        reloadKeepingImage()
    }

    private func loadMovieBackdrop() {
        setup()

        guard let movie = media!.movie else { return }

        clearImageUnlessKept()
        loadImage(movie.identifiers.tmdb.map { .movieBackdrop($0) }, orTrakt: .movie(movie), kind: .fanart) { [weak self] in
            guard let self = self else { return false }
            return movie == self.media?.movie
        }
    }

    private func loadShowBackdrop() {
        setup()

        guard let show = media!.show else { return }

        clearImageUnlessKept()
        loadImage(show.identifiers.tmdb.map { .showBackdrop($0) }, orTrakt: .show(show), kind: .fanart) { [weak self] in
            guard let self = self else { return false }
            return self.isCurrentShowBackdrop(for: show)
        }
    }

    private func isCurrentShowBackdrop(for show: Show) -> Bool {
        guard show == media?.show else { return false }
        return media?.episode == nil || showEpisodeSpoilers == false
    }

    private func loadEpisodeBackdrop() {
        setup()

        guard case .episode(let episode, let show) = media else { return }

        clearImageUnlessKept()
        loadImage(show.identifiers.tmdb.map { .episodeStill($0, season: episode.season, number: episode.number) },
                  orTrakt: .episode(episode), kind: .screenshot) { [weak self] in
            guard let self = self else { return false }
            return self.isCurrentEpisodeBackdrop(for: episode)
        }
    }

    private func isCurrentEpisodeBackdrop(for episode: Episode) -> Bool {
        return showEpisodeSpoilers && episode == media?.episode
    }
}

final class LogoImageView: UIImageView, TmdbImageView {
    fileprivate var filter: ImageProcessor!
    fileprivate var size: CGSize!

    var scale: CGFloat = 1.0

    var completion: ((Bool) -> Void)?

    var media: MediaModel? {
        didSet {
            if media == oldValue { return }
            if media != nil {
                switch media! {
                case .movie:
                    loadMovieLogo()
                case .show:
                    loadShowLogo()
                case .episode:
                    image = nil
                case .season:
                    image = nil
                case .list:
                    image = nil
                case .showProgress:
                    image = nil
                }
            } else {
                image = nil
            }
        }
    }

    private func setup() {
        size = bounds.size.applying(CGAffineTransform(scaleX: scale, y: scale))
        #if targetEnvironment(macCatalyst)
        size = size.applying(CGAffineTransform(scaleX: 2.0, y: 2.0))
        #else
        size = size.applying(CGAffineTransform(scaleX: AppManager.shared.scale,
                                               y: AppManager.shared.scale))
        #endif

        backgroundColor = UIColor.clear

        filter = DownsamplingImageProcessor(size: size)
    }

    fileprivate func imageDidLoad(_ isLoaded: Bool) {
        completion?(isLoaded)
    }

    fileprivate func reload() {
        if case .movie = media {
            loadMovieLogo()
        } else if case .show = media {
            loadShowLogo()
        }
    }

    private func loadMovieLogo() {
        setup()

        guard let movie = media!.movie else { return }

        image = nil
        loadImage(movie.identifiers.tmdb.map { .movieLogo($0) }, orTrakt: .movie(movie), kind: .logo) { [weak self] in
            guard let self = self else { return false }
            return movie == self.media?.movie
        }
    }

    private func loadShowLogo() {
        setup()

        guard let show = media!.show else { return }

        image = nil
        loadImage(show.identifiers.tmdb.map { .showLogo($0) }, orTrakt: .show(show), kind: .logo) { [weak self] in
            guard let self = self else { return false }
            return show == self.media?.show
        }
    }
}
