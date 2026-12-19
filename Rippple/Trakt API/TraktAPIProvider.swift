//
//  TraktAPIProvider.swift
//  Rippple
//
//  Created by Kevin Cador on 11/11/2017.
//  Copyright © Trakt. All rights reserved.
//

import Alamofire
import Foundation
import Moya
import Receiver

enum TraktAPIProvider {
    static let source = TokenSource()

    private static let commentsCacheBuster = CommentsCacheBuster()
    private static let listsCacheBuster = ListsCacheBuster()
    private static let mediaReactionsCacheBuster = MediaReactionsCacheBuster()

    #if DEBUG
    /// The session tests answer for Trakt themselves. It has to be set before the first request.
    static var stubProtocolClass: AnyClass?
    #endif

    private static func makeSession(eventMonitors: [EventMonitor] = [AlamofireNotifications()]) -> Session {
        let configuration = URLSessionConfiguration.af.default
        #if DEBUG
        if let stubProtocolClass = stubProtocolClass {
            configuration.protocolClasses = [stubProtocolClass]
        } else {
            precondition(!KeychainStore.usesTestStore, "A Trakt provider was made before the session tests could answer for Trakt.")
        }
        #endif
        return Session(configuration: configuration, interceptor: RipppleRetryPolicy(), eventMonitors: eventMonitors)
    }

    static let networkLogger = NetworkLoggerPlugin(configuration: NetworkLoggerPlugin.Configuration(logOptions: .verbose))

    static let debug_provider = MoyaProvider<TraktAPIService>(session: makeSession(),
                                                              plugins: [networkLogger,
                                                                        AuthPlugin { source.token },
                                                                        commentsCacheBuster,
                                                                        listsCacheBuster,
                                                                        mediaReactionsCacheBuster])

    static let provider = MoyaProvider<TraktAPIService>(session: makeSession(eventMonitors: [checkRatingMonitor]),
                                                        plugins: [AuthPlugin { source.token },
                                                                  commentsCacheBuster,
                                                                  listsCacheBuster,
                                                                  mediaReactionsCacheBuster])

    static let noRatingProvider = MoyaProvider<TraktAPIService>(session: makeSession(),
                                                                plugins: [AuthPlugin { source.token },
                                                                          commentsCacheBuster,
                                                                          listsCacheBuster,
                                                                          mediaReactionsCacheBuster])

    static let noChacheProvider = MoyaProvider<TraktAPIService>(requestClosure: requestClosure,
                                                                session: makeSession(eventMonitors: [checkRatingMonitor]),
                                                                plugins: [AuthPlugin { source.token },
                                                                          commentsCacheBuster,
                                                                          listsCacheBuster,
                                                                          mediaReactionsCacheBuster])
    static let noChacheDebugProvider = MoyaProvider<TraktAPIService>(requestClosure: requestClosure,
                                                                     session: makeSession(eventMonitors: [checkRatingMonitor]),
                                                                     plugins: [networkLogger,
                                                                               AuthPlugin { source.token },
                                                                               commentsCacheBuster,
                                                                               listsCacheBuster,
                                                                               mediaReactionsCacheBuster])

    #if targetEnvironment(macCatalyst)
    /// MCP reports upstream failures directly; mutations must never be retried automatically.
    static let mcpProvider = MoyaProvider<MCPAPIService>(endpointClosure: { target in
        Endpoint(url: target.baseURL.absoluteString,
                 sampleResponseClosure: { .networkResponse(200, Data()) },
                 method: target.method,
                 task: target.task,
                 httpHeaderFields: target.headers)
    }, session: Session(configuration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        return configuration
    }(), redirectHandler: Redirector(behavior: .doNotFollow)), plugins: [AuthPlugin { source.token }])
    #endif

    static let decoder = setupJSONDecoder()

    static let checkRatingMonitor: ClosureEventMonitor = {
        let monitor = ClosureEventMonitor()
        monitor.requestDidCompleteTaskWithError = { request, _, error in
            if request.request?.method == .post, error == nil {
                // a rejected POST (4xx/5xx) still completes without error, so only 2xx counts toward a rating ask
                if let statusCode = request.response?.statusCode, (200..<300).contains(statusCode) {
                    DispatchQueue.main.async {
                        AppManager.shared.checkRating()
                    }
                }
                TraktStatusCheckManager.shared.refresh()
            }
        }
        return monitor
    }()

    static let requestClosure = { (endpoint: Endpoint, done: MoyaProvider.RequestResultClosure) in
        do {
            var request: URLRequest = try endpoint.urlRequest()
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            done(.success(request))
        } catch {
            print("Error trying to create a request: \(error)")
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private static let dateAndTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private static let dateAndTimeWithoutMillisecondsFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZZZZZ"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private static func setupJSONDecoder() -> JSONDecoder {
        let decoder = TraktJSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder -> Date in
            let container = try decoder.singleValueContainer()
            let dateString = try container.decode(String.self)
            // yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ
            if let date = dateAndTimeFormatter.date(from: dateString) {
                return date
            }
            // yyyy-MM-dd'T'HH:mm:ssZZZZZ
            if let date = dateAndTimeWithoutMillisecondsFormatter.date(from: dateString) {
                return date
            }
            // yyyy-MM-dd
            if let date = dateFormatter.date(from: dateString) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container,
                                                   debugDescription: "Cannot decode date string \(dateString)")
        }
        return decoder
    }
}

private final class TraktJSONDecoder: JSONDecoder, @unchecked Sendable {
    override func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        if type == [Comment].self {
            return try super.decode(LossyCommentArray<Comment>.self, from: data).elements as! T
        }

        if type == [CommentItem].self {
            return try super.decode(LossyCommentArray<CommentItem>.self, from: data).elements as! T
        }

        return try super.decode(type, from: data)
    }
}

private struct LossyCommentArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements = [Element]()

        while container.isAtEnd == false {
            let decodedElement = try container.decode(LossyDecodableElement<Element>.self)
            if let element = decodedElement.value {
                elements.append(element)
            } else if let error = decodedElement.error, shouldSkip(error) == false {
                throw error
            }
        }

        self.elements = elements
    }
}

private func shouldSkip(_ error: Error) -> Bool {
    switch error {
    case DecodingError.keyNotFound(let key, _):
        return key.stringValue == "comment"
    case DecodingError.valueNotFound(_, let context),
         DecodingError.typeMismatch(_, let context):
        return context.codingPath.last?.stringValue == "comment"
    default:
        return false
    }
}

private struct LossyDecodableElement<Element: Decodable>: Decodable {
    let value: Element?
    let error: Error?

    init(from decoder: Decoder) {
        do {
            value = try Element(from: decoder)
            error = nil
        } catch {
            value = nil
            self.error = error
        }
    }
}

// MARK: - CommentsCacheBuster

private final class CommentsCacheBuster: PluginType {
    private let lock = NSLock()
    private var marker: String?

    func prepare(_ request: URLRequest, target: TargetType) -> URLRequest {
        guard target.method == .get || target.method == .head,
              target.path.split(separator: "/").contains("comments") else { return request }

        lock.lock()
        let marker = marker
        lock.unlock()

        guard let marker = marker else { return request }
        return request.addingCacheMarker(marker)
    }

    func didReceive(_ result: Result<Response, MoyaError>, target: TargetType) {
        guard target.method == .post || target.method == .put || target.method == .patch || target.method == .delete,
              target.path.split(separator: "/").contains("comments"),
              case .success(let response) = result,
              (200..<300).contains(response.statusCode) else { return }

        // Moya calls this before completion handlers trigger follow-up reads.
        lock.lock()
        marker = UUID().uuidString
        lock.unlock()
    }
}

// MARK: - ListsCacheBuster

private final class ListsCacheBuster: PluginType {
    private enum Key: Hashable {
        case list(Int64)
        case smartList(String)
    }

    private let disposeBag = DisposeBag()
    private let lock = NSLock()
    private var markers = [Key: String]()

    init() {
        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.lock.lock()
            self.markers.removeAll()
            self.lock.unlock()
        }.disposed(by: disposeBag)
    }

    func prepare(_ request: URLRequest, target: TargetType) -> URLRequest {
        guard let target = target as? TraktAPIService,
              let key = itemsKey(for: target) else { return request }

        lock.lock()
        let marker = markers[key] ?? UUID().uuidString
        markers[key] = marker
        lock.unlock()

        return request.addingCacheMarker(marker)
    }

    func didReceive(_ result: Result<Response, MoyaError>, target: TargetType) {
        guard let target = target as? TraktAPIService,
              case .success(let response) = result,
              (200..<300).contains(response.statusCode) else { return }

        ListedItemsStore.shared.record(target)

        let key: Key
        switch target {
        case .addToList(_, let id, _), .removeFromList(_, let id, _), .addToListWithNotes(_, let id, _),
             .reorderListItems(_, let id, _), .updateListItem(_, _, let id, _),
             .updateList(let id, _, _, _, _, _), .deleteList(let id):
            key = .list(id)
        case .updateSmartList(let slug, _), .deleteSmartList(let slug):
            key = .smartList(slug)
        default:
            return
        }

        lock.lock()
        markers[key] = UUID().uuidString
        lock.unlock()
    }

    /// Smart list items are also read through shelf rails and grids, as `/smart-lists/:slug/items` saved filters.
    private func itemsKey(for target: TraktAPIService) -> Key? {
        switch target {
        case .listItems(_, let id, _, _, _), .listFeaturedPeople(let id):
            return .list(id)
        case .smartListItems(let slug, _):
            return .smartList(slug)
        case .savedFilter(_, let path, _, _):
            let components = path.split(separator: "/")
            guard components.count == 3, components[0] == "smart-lists", components[2] == "items" else { return nil }
            return .smartList(String(components[1]))
        default:
            return nil
        }
    }
}

private extension URLRequest {
    func addingCacheMarker(_ marker: String) -> URLRequest {
        guard let url = url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return self }

        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "marker" }
        queryItems.append(URLQueryItem(name: "marker", value: marker))
        components.queryItems = queryItems

        guard let url = components.url else { return self }

        var request = self
        request.url = url
        return request
    }
}

// MARK: - MediaReactionsCacheBuster

/// The API edge-caches reaction reads by URL for a few minutes and does not purge them on mutation.
private final class MediaReactionsCacheBuster: PluginType {
    private let lock = NSLock()
    private var markers = [MediaReactionsTarget: String]()

    func prepare(_ request: URLRequest, target: TargetType) -> URLRequest {
        guard let target = target as? TraktAPIService else { return request }

        let reactionsTarget: MediaReactionsTarget
        switch target {
        case .mediaReactionsSummary(let mediaTarget), .userMediaReactions(let mediaTarget):
            reactionsTarget = mediaTarget
        default:
            return request
        }

        lock.lock()
        let marker = markers[reactionsTarget]
        lock.unlock()

        guard let marker = marker else { return request }
        return request.addingCacheMarker(marker)
    }

    func didReceive(_ result: Result<Response, MoyaError>, target: TargetType) {
        guard let target = target as? TraktAPIService,
              case .success(let response) = result,
              (200..<300).contains(response.statusCode) else { return }

        let reactionsTarget: MediaReactionsTarget
        switch target {
        case .addMediaReaction(let mediaTarget, _), .removeMediaReactions(let mediaTarget, _):
            reactionsTarget = mediaTarget
        default:
            return
        }

        lock.lock()
        markers[reactionsTarget] = UUID().uuidString
        lock.unlock()
    }
}

// MARK: - AuthPlugin

final class TokenSource {
    var token: String?

    private let lock = NSLock()
    private var refreshing = false
    private var waitingRequests = [() -> Void]()

    init() {}

    var isRefreshing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return refreshing
    }

    func beginRefresh() {
        lock.lock()
        refreshing = true
        lock.unlock()
    }

    func endRefresh() {
        lock.lock()
        refreshing = false
        let requests = waitingRequests
        waitingRequests.removeAll()
        lock.unlock()
        for request in requests {
            request()
        }
    }

    /// Runs `request` right away, or once the token refresh in flight has ended.
    func afterRefresh(_ request: @escaping () -> Void) {
        lock.lock()
        guard refreshing else {
            lock.unlock()
            request()
            return
        }
        waitingRequests.append(request)
        lock.unlock()
    }
}

protocol AuthorizedTargetType: TargetType {
    var needsAuth: Bool { get }
}

private struct AuthPlugin: PluginType {
    let tokenClosure: () -> String?

    func prepare(_ request: URLRequest, target: TargetType) -> URLRequest {
        if let token = tokenClosure(),
           let target = target as? AuthorizedTargetType,
           target.needsAuth {
            var request = request
            request.addValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            return request
        } else if tokenClosure() == nil,
                  let target = target as? AuthorizedTargetType,
                  target.needsAuth,
                  target.method == .delete || target.method == .patch || target.method == .post || target.method == .put {
            onNeedsToShowLoginTransmitter.broadcast(true)
            return request
        } else {
            return request
        }
    }
}
