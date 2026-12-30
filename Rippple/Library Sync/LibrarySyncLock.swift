import Foundation
import Receiver
import UIKit

let (onLibrarySyncOwnerChangedTransmitter, onLibrarySyncOwnerChangedReceiver) = Receiver<Bool>.make(with: .hot)

/// Tells every device on the iCloud account which Mac syncs the Trakt Library, so that only one does
/// and the others can show it and stay out of its way.
final class LibrarySyncLock {
    struct Owner: Codable, Equatable {
        let deviceID: String
        let deviceName: String
        let removesItems: Bool
        let lastSync: Date?
        /// Left by another device that turned this Mac off, so that the Mac learns it even if it was closed.
        var isTurnedOff: Bool?
    }

    static let shared = LibrarySyncLock()

    /// One key per Trakt account: another account on the same iCloud account is not concerned.
    private static let ownerKeyPrefix = "LibrarySync.owner."
    private static let deviceIDKey = "LibrarySync.deviceID"

    let deviceID: String

    /// Signing out forgets the account before the claim can be released.
    private var claimedKey: String?

    private init() {
        if let stored = UserDefaults.standard.string(forKey: LibrarySyncLock.deviceIDKey) {
            deviceID = stored
        } else {
            deviceID = UUID().uuidString
            UserDefaults.standard.set(deviceID, forKey: LibrarySyncLock.deviceIDKey)
        }
    }

    /// Must run before the app asks the store to synchronize, or changes made while it was closed are missed.
    func setup() {
        NotificationCenter.default.addObserver(self, selector: #selector(storeDidChange), name: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil)
    }

    /// The Mac that syncs the Library of the account signed in here.
    var owner: Owner? {
        guard let key = ownerKey, let owner = LibrarySyncLock.owner(forKey: key), owner.isTurnedOff != true else { return nil }
        return owner
    }

    /// Another device turned Library Sync off on this Mac.
    var wasTurnedOff: Bool {
        guard let key = ownerKey, let owner = LibrarySyncLock.owner(forKey: key) else { return false }
        return owner.isTurnedOff == true && owner.deviceID == deviceID
    }

    var otherOwner: Owner? {
        guard let owner = owner, owner.deviceID != deviceID else { return nil }
        return owner
    }

    /// Add and Remove removes whatever is added by hand and restores whatever is removed, on every device.
    var locksLibrary: Bool {
        owner?.removesItems ?? false
    }

    /// True, with a message, when a manual change to the Library would be undone by Add and Remove.
    func refusesManualChange() -> Bool {
        guard locksLibrary, let owner = owner else { return false }
        SwiftMessages.show(message: String(format: NSLocalizedString("Library Sync on %@ manages your Library", comment: ""), "\(owner.deviceName)"))
        return true
    }

    func claim(removesItems: Bool, lastSync: Date?) {
        guard let key = ownerKey else { return }
        claimedKey = key
        let claimed = Owner(deviceID: deviceID, deviceName: LibrarySyncLock.deviceName, removesItems: removesItems, lastSync: lastSync)
        guard claimed != owner, let data = try? JSONEncoder().encode(claimed) else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: key)
        onLibrarySyncOwnerChangedTransmitter.broadcast(true)
    }

    /// Only gives up this device's own claim.
    func release() {
        guard let key = claimedKey ?? ownerKey, LibrarySyncLock.owner(forKey: key)?.deviceID == deviceID else { return }
        claimedKey = nil
        NSUbiquitousKeyValueStore.default.removeObject(forKey: key)
        onLibrarySyncOwnerChangedTransmitter.broadcast(true)
    }

    /// Ends the claim of another device; the Mac that held it stops syncing when it hears about it, then clears the note.
    func turnOff() {
        guard let key = ownerKey, var owner = LibrarySyncLock.owner(forKey: key), owner.deviceID != deviceID else { return }
        owner.isTurnedOff = true
        guard let data = try? JSONEncoder().encode(owner) else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: key)
        onLibrarySyncOwnerChangedTransmitter.broadcast(true)
    }

    private var ownerKey: String? {
        guard let account = UserManager.shared.currentUser?.identifiers.slug else { return nil }
        return LibrarySyncLock.ownerKeyPrefix + account
    }

    private static func owner(forKey key: String) -> Owner? {
        guard let data = NSUbiquitousKeyValueStore.default.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Owner.self, from: data)
    }

    private static var deviceName: String {
        let name = UIDevice.current.name
        guard ["Mac", "iPad", "iPhone"].contains(name) else { return name }
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return String(localized: "a Mac") }
        let host = String(cString: buffer).replacingOccurrences(of: ".local", with: "").replacingOccurrences(of: "-", with: " ")
        return host.isEmpty ? "a Mac" : host
    }

    @objc private func storeDidChange(_ notification: Notification) {
        guard let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String], keys.contains(where: { $0.hasPrefix(LibrarySyncLock.ownerKeyPrefix) }) else { return }
        DispatchQueue.main.async {
            onLibrarySyncOwnerChangedTransmitter.broadcast(true)
        }
    }
}
