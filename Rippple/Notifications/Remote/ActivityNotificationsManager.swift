//
//  ActivityNotificationsManager.swift
//  Rippple
//
//  Created by Kevin Cador on 07/06/2020.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver

#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

let (onLiveActivityStartTokenChangedTransmitter, onLiveActivityStartTokenChangedReceiver) = Receiver<Void>.make(with: .hot)

final class ActivityNotificationsManager {
    static let shared = ActivityNotificationsManager()

    /// Settings
    var commentNewLikes: Bool {
        didSet {
            UserDefaults.standard.set(commentNewLikes, forKey: "ActivityNotificationsManager.commentNewLikes")
            UserDefaults.standard.synchronize()
        }
    }

    var commentNewReply: Bool {
        didSet {
            UserDefaults.standard.set(commentNewReply, forKey: "ActivityNotificationsManager.commentNewReply")
            UserDefaults.standard.synchronize()
        }
    }

    var commentNewMention: Bool {
        didSet {
            UserDefaults.standard.set(commentNewMention, forKey: "ActivityNotificationsManager.commentNewMention")
            UserDefaults.standard.synchronize()
        }
    }

    var activityNewFollower: Bool {
        didSet {
            UserDefaults.standard.set(activityNewFollower, forKey: "ActivityNotificationsManager.activityNewFollower")
            UserDefaults.standard.synchronize()
        }
    }

    var activityNewFollowRequest: Bool {
        didSet {
            UserDefaults.standard.set(activityNewFollowRequest, forKey: "ActivityNotificationsManager.activityNewFollowRequest")
            UserDefaults.standard.synchronize()
        }
    }

    var activityNewCollaboration: Bool {
        didSet {
            UserDefaults.standard.set(activityNewCollaboration, forKey: "ActivityNotificationsManager.activityNewCollaboration")
            UserDefaults.standard.synchronize()
        }
    }

    /// Silent pushes that refresh what is being watched and the Trakt activity, without showing a notification.
    var backgroundRefresh: Bool {
        didSet {
            UserDefaults.standard.set(backgroundRefresh, forKey: "ActivityNotificationsManager.backgroundRefresh")
            UserDefaults.standard.synchronize()
        }
    }

    /// The SNS endpoint of the push-to-start token kept by `LiveActivityManager`. It is only shared while
    /// background refresh is on, so turning that off also stops the push server from starting the Live Activity.
    /// The push server sends a device with this endpoint the start push instead of the silent one, so it is also
    /// withheld while Live Activities are off in Settings.
    var liveActivityStartEndpointARN: String? {
        #if targetEnvironment(macCatalyst)
        return nil
        #else
        guard backgroundRefresh, ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        return UserDefaults.standard.string(forKey: "LiveActivityManager.pushToStartEndpointARN")
        #endif
    }

    // ----

    private init() {
        commentNewLikes = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.commentNewLikes")
        commentNewReply = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.commentNewReply")
        commentNewMention = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.commentNewMention")
        activityNewFollower = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.activityNewFollower")
        activityNewFollowRequest = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.activityNewFollowRequest")
        activityNewCollaboration = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.activityNewCollaboration")
        backgroundRefresh = UserDefaults.standard.bool(forKey: "ActivityNotificationsManager.backgroundRefresh")
    }
}
