//
//  PushInformationModel.swift
//  Rippple
//
//  Created by Kevin Cador on 25/01/2018.
//  Copyright © Trakt. All rights reserved.
//

import Foundation

struct PushInformationModel: Codable, Equatable {
    let traktId: String
    let enpointARN: String
    let environement: String
    let premium: String

    let commentNewLikes: Bool
    let commentNewReply: Bool
    let commentNewMention: Bool
    let activityNewFollower: Bool
    let activityNewFollowRequest: Bool
    let activityNewCollaboration: Bool
    let backgroundRefresh: Bool
    let liveActivityStartEndpointARN: String?
}
