//
//  TraktStub.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple

/// Stands in for both Trakt servers, the API and auth. Every request the app's Trakt providers send ends here, so no
/// test reaches Trakt. It sits under the real network layer: the retry policy, the hold during a token refresh and the
/// accepted status codes all still apply.
final class TraktStub: URLProtocol {
    enum Endpoint {
        case settings
        case tokenExchange
        case tokenRefresh
        case revoke
        case activityPoll
        /// Anything the session code has no reason to call.
        case other
    }

    struct Call {
        let endpoint: Endpoint
        let path: String
        /// The access token the request carried.
        let bearer: String?
        /// The JSON or form fields it sent.
        let body: [String: String]

        /// How the call reads in a test's expected log.
        var summary: String {
            switch endpoint {
            case .settings:
                return "settings \(bearer ?? "-")"
            case .tokenExchange:
                return "exchange \(body["code"] ?? "-")"
            case .tokenRefresh:
                return "refresh \(body["refresh_token"] ?? "-")"
            case .revoke:
                return "revoke \(body["token"] ?? "-")"
            case .activityPoll:
                return "poll \(bearer ?? "-")"
            case .other:
                return "other \(path)"
            }
        }
    }

    enum Answer {
        case status(Int, body: String = "{}", after: TimeInterval = 0)
        /// The request fails without an answer from Trakt.
        case noAnswer(URLError.Code = .notConnectedToInternet, after: TimeInterval = 0)

        /// The network layer sends a load again after this answer.
        fileprivate var isRetried: Bool {
            switch self {
            case .status(let statusCode, _, _):
                return [408, 500, 502, 503, 504].contains(statusCode)
            case .noAnswer(let code, _):
                return code != .cancelled
            }
        }
    }

    /// `occurrence` counts the calls to that endpoint, starting at 1.
    typealias Script = (_ call: Call, _ occurrence: Int) -> Answer

    private static let lock = NSLock()
    private static var scripts = [Endpoint: Script]()
    private static var recorded = [Call]()
    private static var inFlight = 0
    private static var lastRetriedAnswer = Date.distantPast

    private var isStopped = false

    // MARK: - Scripting

    /// Without a script an endpoint answers the way a healthy Trakt would.
    static func on(_ endpoint: Endpoint, _ script: @escaping Script) {
        lock.lock()
        scripts[endpoint] = script
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        scripts.removeAll()
        recorded.removeAll()
        lock.unlock()
    }

    static var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// The session's own requests, in order. Screens that load their content on the side are left out.
    static var log: [String] {
        return calls.filter { $0.endpoint != .other }.map { $0.summary }
    }

    static func calls(to endpoint: Endpoint) -> [Call] {
        return calls.filter { $0.endpoint == endpoint }
    }

    /// No request is waiting for its answer, and none is about to be sent again: the network layer retries a load
    /// twice, half a second and then a second after an answer like a 503.
    static var isIdle: Bool {
        lock.lock()
        defer { lock.unlock() }
        return inFlight == 0 && Date().timeIntervalSince(lastRetriedAnswer) > 1.3
    }

    // MARK: - Answers

    static func settingsBody(for accessToken: String?) -> String {
        return """
        {"user":{"username":"user-\(accessToken ?? "none")","private":false,"name":"Test User","vip":false,"ids":{"slug":"user-\(accessToken ?? "none")"}},
        "account":{},"limits":{"list":{"count":5},"notes":{"item_count":5}},
        "permissions":{"commenting":true,"liking":true,"following":true},"browsing":{"watch_only_once":false}}
        """
    }

    static func tokenBody(_ accessToken: String) -> String {
        return """
        {"access_token":"\(accessToken)","token_type":"bearer","expires_in":86400,"refresh_token":"r-\(accessToken)","scope":"public","created_at":\(Int(Date().timeIntervalSince1970))}
        """
    }

    static let activitiesBody = """
    {"all":"2026-11-01T00:00:00.000Z","movies":{"watched_at":"2026-11-01T00:00:00.000Z"},"episodes":{"watched_at":"2026-11-01T00:00:00.000Z"},
    "shows":{"hidden_at":"2026-11-01T00:00:00.000Z","dropped_at":"2026-11-01T00:00:00.000Z"},"comments":{"blocked_at":"2026-11-01T00:00:00.000Z"},
    "watchlist":{"updated_at":"2026-11-01T00:00:00.000Z"}}
    """

    /// What Trakt answers, with a 400, for a refresh token it no longer knows.
    static let invalidGrantBody = #"{"error":"invalid_grant","error_description":"session not found"}"#

    private static func healthyAnswer(to call: Call) -> Answer {
        switch call.endpoint {
        case .settings:
            return .status(200, body: settingsBody(for: call.bearer))
        case .tokenExchange:
            return .status(200, body: tokenBody("token-for-\(call.body["code"] ?? "code")"))
        case .tokenRefresh:
            return .status(200, body: tokenBody("refreshed-\(call.body["refresh_token"] ?? "token")"))
        case .revoke:
            return .status(200)
        case .activityPoll:
            return .status(200, body: activitiesBody)
        case .other:
            return .status(404)
        }
    }

    // MARK: - URLProtocol

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        let call = TraktStub.call(for: request)
        TraktStub.lock.lock()
        TraktStub.recorded.append(call)
        TraktStub.inFlight += 1
        let occurrence = TraktStub.recorded.filter { $0.endpoint == call.endpoint }.count
        let script = TraktStub.scripts[call.endpoint]
        TraktStub.lock.unlock()

        let answer = script?(call, occurrence) ?? TraktStub.healthyAnswer(to: call)
        if case .status(429, _, _) = answer {
            // The app waits as long as Trakt says before it sends the request again, which `isIdle` can't follow.
            preconditionFailure("TraktStub doesn't answer 429: no session test needs a rate limit.")
        }
        let delay: TimeInterval
        switch answer {
        case .status(_, _, let after), .noAnswer(_, let after):
            delay = after
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            TraktStub.lock.lock()
            TraktStub.inFlight -= 1
            if self?.request.httpMethod == "GET", answer.isRetried {
                TraktStub.lastRetriedAnswer = Date()
            }
            TraktStub.lock.unlock()
            guard let self = self, !self.isStopped, let url = self.request.url else { return }
            switch answer {
            case .status(let statusCode, let body, _):
                guard let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(body.utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            case .noAnswer(let code, _):
                self.client?.urlProtocol(self, didFailWithError: URLError(code))
            }
        }
    }

    override func stopLoading() {
        isStopped = true
    }

    // MARK: - Reading requests

    private static func call(for request: URLRequest) -> Call {
        let path = request.url?.path ?? ""
        let body = fields(of: request)
        let endpoint: Endpoint
        switch path {
        case "/users/settings":
            endpoint = .settings
        case "/oauth/token":
            endpoint = body["grant_type"] == "refresh_token" ? .tokenRefresh : .tokenExchange
        case "/oauth/revoke":
            endpoint = .revoke
        case "/sync/last_activities":
            endpoint = .activityPoll
        default:
            endpoint = .other
        }
        let bearer = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
        return Call(endpoint: endpoint, path: path, bearer: bearer, body: body)
    }

    private static func fields(of request: URLRequest) -> [String: String] {
        guard let data = bodyData(of: request), !data.isEmpty else { return [:] }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return json.mapValues { "\($0)" }
        }
        var components = URLComponents()
        components.percentEncodedQuery = String(data: data, encoding: .utf8)
        var fields = [String: String]()
        for item in components.queryItems ?? [] {
            fields[item.name] = item.value
        }
        return fields
    }

    /// A request reaches a URL protocol with its body as a stream.
    private static func bodyData(of request: URLRequest) -> Data? {
        if let data = request.httpBody {
            return data
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
