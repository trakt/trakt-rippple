//
//  ListedItemsStore.swift
//  Rippple
//
//  Created by Kevin Cador on 10/12/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import TinyStorage

let (onListedItemsChangedTransmitter, onListedItemsChangedReceiver) = Receiver<Void>.make(with: .hot)

/// Which of the user's lists hold an item, as `/listed` answered it, kept until a list change can make it wrong.
/// Edits made in the app update the answers in place; a list edited elsewhere drops only the answers it can affect.
final class ListedItemsStore {
    static let shared = ListedItemsStore()

    private struct Snapshot: Codable {
        let entries: [String: Set<Int64>]
        let listUpdatedAt: [Int64: Date]?
    }

    private static let storageKey = "ListedItemsStore.snapshot"
    private static let maxEntries = 5000

    private let disposeBag = DisposeBag()
    private let lock = NSLock()
    private var entries = [String: Set<Int64>]()
    /// `nil` until the user's lists were seen once.
    private var listUpdatedAt: [Int64: Date]?
    /// Lists edited in the app since the last lists refresh: their new `updatedAt` is already accounted for.
    private var listsEditedHere = Set<Int64>()

    private init() {
        if let snapshot = TinyStorage.cache.retrieve(type: Snapshot.self, forKey: ListedItemsStore.storageKey) {
            entries = snapshot.entries
            listUpdatedAt = snapshot.listUpdatedAt
        }

        onCustomListsChangedReceiver.listen { [weak self] lists in
            guard let self = self else { return }
            self.listsRefreshed(lists)
        }.disposed(by: disposeBag)

        applicationLifecycleReceiver.listen { [weak self] applicationLifecycle in
            guard let self = self, case .didEnterBackground = applicationLifecycle else { return }
            self.save()
        }.disposed(by: disposeBag)

        onUserLoggedOutReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.lock.lock()
            self.entries.removeAll()
            self.listUpdatedAt = nil
            self.listsEditedHere.removeAll()
            self.lock.unlock()
            TinyStorage.cache.remove(key: ListedItemsStore.storageKey)
            self.broadcastChange()
        }.disposed(by: disposeBag)
    }

    // MARK: - Answers

    /// `nil` when `/listed` has to be asked.
    func listIds(for media: MediaModel) -> Set<Int64>? {
        guard let key = ListedItemsStore.key(for: media) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func store(_ listIds: Set<Int64>, for media: MediaModel) {
        guard let key = ListedItemsStore.key(for: media) else { return }
        lock.lock()
        entries[key] = listIds
        lock.unlock()
    }

    // MARK: - List changes

    /// Called by `ListsCacheBuster` for every successful Trakt request: list edits made in the app update the answers
    /// without a request.
    func record(_ target: TraktAPIService) {
        switch target {
        case .addToList(let slug, let id, let item):
            guard ListedItemsStore.isOwnList(slug: slug) else { return }
            insert(keys: ListedItemsStore.keys(for: item), listId: id)
        case .addToListWithNotes(let slug, let id, let item):
            guard ListedItemsStore.isOwnList(slug: slug) else { return }
            insert(keys: ListedItemsStore.keys(for: item), listId: id)
        case .removeFromList(let slug, let id, let item):
            guard ListedItemsStore.isOwnList(slug: slug) else { return }
            forget(keys: ListedItemsStore.keys(for: item), listId: id)
        case .deleteList(let id):
            lock.lock()
            entries = entries.filter { !$0.value.contains(id) }
            listUpdatedAt?[id] = nil
            lock.unlock()
            broadcastChange()
        case .reorderListItems(let slug, let id, _):
            guard ListedItemsStore.isOwnList(slug: slug) else { return }
            markEditedHere(id)
        case .updateListItem(_, let userId, let id, _):
            guard ListedItemsStore.isOwnList(slug: userId) else { return }
            markEditedHere(id)
        case .updateList(let id, _, _, _, _, _):
            markEditedHere(id)
        default:
            return
        }
    }

    /// Only items already answered are updated: an item never asked about may be in other lists too.
    private func insert(keys: [String], listId: Int64) {
        lock.lock()
        listsEditedHere.insert(listId)
        for key in keys {
            entries[key]?.insert(listId)
        }
        lock.unlock()
        broadcastChange()
    }

    /// An answer can miss lists edited elsewhere since it was fetched, so a removal asks `/listed` again.
    private func forget(keys: [String], listId: Int64) {
        lock.lock()
        listsEditedHere.insert(listId)
        for key in keys {
            entries[key] = nil
        }
        lock.unlock()
        broadcastChange()
    }

    private func markEditedHere(_ listId: Int64) {
        lock.lock()
        listsEditedHere.insert(listId)
        lock.unlock()
    }

    /// A list changed elsewhere can have lost any of its items or gained any item, so answers holding it and answers
    /// holding no list are dropped. Answers holding a deleted list are dropped too: other lists may have gained the item
    /// since it was answered.
    private func listsRefreshed(_ lists: [List]) {
        var current = [Int64: Date]()
        var nonEmptyLists = Set<Int64>()
        for list in lists where !list.isSmartList {
            guard let id = list.identifiers.trakt, let updatedAt = list.updatedAt else { return }
            current[id] = updatedAt
            if (list.itemCount ?? 0) > 0 {
                nonEmptyLists.insert(id)
            }
        }

        lock.lock()
        let isFirstRefresh = listUpdatedAt == nil
        var changedElsewhere = Set<Int64>()
        for (id, updatedAt) in current where !listsEditedHere.contains(id) {
            if let known = listUpdatedAt?[id] {
                if updatedAt != known {
                    changedElsewhere.insert(id)
                }
            } else if !isFirstRefresh, nonEmptyLists.contains(id) {
                changedElsewhere.insert(id)
            }
        }
        let deleted = Set(listUpdatedAt.map { Array($0.keys) } ?? []).subtracting(current.keys)
        let changesAnswers = !changedElsewhere.isEmpty || !deleted.isEmpty
        if !deleted.isEmpty {
            entries = entries.filter { $0.value.isDisjoint(with: deleted) }
        }
        if !changedElsewhere.isEmpty {
            entries = entries.filter { !$0.value.isEmpty && $0.value.isDisjoint(with: changedElsewhere) }
        }
        listUpdatedAt = current
        listsEditedHere.removeAll()
        lock.unlock()

        if changesAnswers {
            broadcastChange()
        }
    }

    private func save() {
        lock.lock()
        if entries.count > ListedItemsStore.maxEntries {
            entries.removeAll()
        }
        let snapshot = Snapshot(entries: entries, listUpdatedAt: listUpdatedAt)
        lock.unlock()
        TinyStorage.cache.store(snapshot, forKey: ListedItemsStore.storageKey)
    }

    private func broadcastChange() {
        DispatchQueue.main.async {
            onListedItemsChangedTransmitter.broadcast(())
        }
    }

    // MARK: - Keys

    private static func isOwnList(slug: String?) -> Bool {
        guard let slug = slug, slug != "me" else { return true }
        return slug == UserManager.shared.currentUser?.slug
    }

    private static func key(for media: MediaModel) -> String? {
        switch media {
        case .movie(let movie):
            return movie.identifiers.trakt.map { "movie-\($0)" }
        case .show(let show):
            return show.identifiers.trakt.map { "show-\($0)" }
        case .season(let season, _):
            return season.identifiers.trakt.map { "season-\($0)" }
        case .episode(let episode, _):
            return episode.identifiers.trakt.map { "episode-\($0)" }
        case .list, .showProgress:
            return nil
        }
    }

    private static func keys(for item: WatchlistedItem) -> [String] {
        let movies = (item.movies ?? []).compactMap { $0.identifiers.trakt.map { "movie-\($0)" } }
        let shows = (item.shows ?? []).compactMap { $0.identifiers.trakt.map { "show-\($0)" } }
        let seasons = (item.seasons ?? []).compactMap { $0.identifiers.trakt.map { "season-\($0)" } }
        let episodes = (item.episodes ?? []).compactMap { $0.identifiers.trakt.map { "episode-\($0)" } }
        return movies + shows + seasons + episodes
    }

    private static func keys(for item: WatchlistedItemWithNotes) -> [String] {
        let movies = (item.movies ?? []).compactMap { $0.identifiers.trakt.map { "movie-\($0)" } }
        let shows = (item.shows ?? []).compactMap { $0.identifiers.trakt.map { "show-\($0)" } }
        return movies + shows
    }
}
