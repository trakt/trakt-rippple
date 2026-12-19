//
//  LivingPosterAPIService.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Moya

enum LivingPosterAPIService {
    static let baseURL: URL = .init(string: "https://posters.rippple.app/")!

    case index
    /// A manifest at its path from the index.
    case manifest(String)

    /// The folder holding a manifest and its content-hashed assets.
    static func folderURL(forManifest path: String) -> URL {
        return LivingPosterAPIService.baseURL.appendingPathComponent(path).deletingLastPathComponent()
    }
}

extension LivingPosterAPIService: TargetType {
    var baseURL: URL {
        return LivingPosterAPIService.baseURL
    }

    var path: String {
        switch self {
        case .index:
            return "v1/index.json"
        case .manifest(let path):
            return path
        }
    }

    var method: Moya.Method {
        return .get
    }

    var task: Task {
        return .requestPlain
    }

    var validationType: ValidationType {
        return .successCodes
    }

    var headers: [String: String]? {
        return nil
    }
}

enum LivingPosterAPIProvider {
    static let provider = MoyaProvider<LivingPosterAPIService>(session: Session(interceptor: RipppleRetryPolicy()),
                                                               plugins: [ConstrainedNetworkPlugin()])
    static let decoder = JSONDecoder()
}

/// Low Data Mode keeps the plain poster: manifest requests fail instead of using a constrained network. The index is
/// small and picks the plain poster too, so it still loads.
private struct ConstrainedNetworkPlugin: PluginType {
    func prepare(_ request: URLRequest, target: TargetType) -> URLRequest {
        if case .index = target as? LivingPosterAPIService {
            return request
        }
        var request = request
        request.allowsConstrainedNetworkAccess = false
        return request
    }
}
