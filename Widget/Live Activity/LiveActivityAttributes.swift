//
//  LiveActivityAttributes.swift
//  Rippple
//
//  Created by Kevin Cador on 16/09/2022.
//  Copyright © Trakt. All rights reserved.
//

import ActivityKit
import Foundation

@available(macCatalyst 27.3, *)
struct RipppleLiveActivityAttributes: ActivityAttributes {
    typealias LiveActivityStatus = ContentState

    struct ContentState: Codable, Hashable {
        var entry: WidgetModel
    }
}
