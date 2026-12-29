//
//  MovieToWatchSettingsViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 06/02/2020.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import SwiftUI
import UIKit

let (movieToWatchSettingsUpdatedTransmitter, movieToWatchSettingsUpdatedReceiver) = Receiver<MovieToWatchSettings>.make(with: .hot)

let (movieUpcomingEnabledTransmitter, movieUpcomingEnabledReceiver) = Receiver<Bool>.make(with: .hot)
let (movieToWatchStatsEnabledTransmitter, movieToWatchStatsEnabledReceiver) = Receiver<Bool>.make(with: .hot)
let (movieToWatchGroupModeTransmitter, movieToWatchGroupModeReceiver) = Receiver<MovieToWatchGroupMode>.make(with: .hot)
let (movieToWatchHideDuplicatesTransmitter, movieToWatchHideDuplicatesReceiver) = Receiver<Bool>.make(with: .hot)

private let movieToWatchGroupModeStorageKey = "MovieToWatchSettings.groupMode"

enum MovieToWatchGroupMode: Int, CaseIterable {
    case byLists = 0
    case singleList = 1
}

extension MovieToWatchGroupMode {
    static func currentValue(using defaults: UserDefaults = .standard) -> MovieToWatchGroupMode {
        MovieToWatchGroupMode(rawValue: defaults.integer(forKey: movieToWatchGroupModeStorageKey)) ?? .byLists
    }

    func persist(using defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: movieToWatchGroupModeStorageKey)
        defaults.synchronize()
    }

    var label: String {
        switch self {
        case .byLists:
            return String(localized: "By Lists")
        case .singleList:
            return String(localized: "In One List")
        }
    }
}

struct MovieToWatchListItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
        case smartSearch
        case customList
        case likedList
        case collaboration
    }

    var kind: Kind
    var smartSearch: SmartSearch?
    var list: List?
    var enabled: Bool
    var rank: Int

    var id: String {
        MovieToWatchListItem.identifier(kind: kind, smartSearch: smartSearch, list: list)
    }

    static func identifier(kind: Kind, smartSearch: SmartSearch?, list: List?) -> String {
        switch kind {
        case .smartSearch:
            return "smart-\(smartSearch?.uuid ?? smartSearch?.name ?? UUID().uuidString)"
        case .customList, .likedList, .collaboration:
            if let smartListSlug = list?.smartListSlug {
                return "\(kind.rawValue)-smart-\(smartListSlug)"
            }
            if let trakt = list?.identifiers.trakt {
                return "\(kind.rawValue)-\(trakt)"
            }
            if let slug = list?.identifiers.slug {
                return "\(kind.rawValue)-\(slug)"
            }
            return "\(kind.rawValue)-\(list?.name ?? UUID().uuidString)"
        }
    }

    func matches(kind: Kind, smartSearch: SmartSearch? = nil, list: List? = nil) -> Bool {
        switch kind {
        case .smartSearch:
            guard let smartSearch else { return false }
            return self.kind == kind && self.smartSearch == smartSearch
        case .customList, .likedList, .collaboration:
            guard let list else { return false }
            return self.kind == kind && self.list == list
        }
    }

    var title: String {
        if let smartSearch {
            return smartSearch.name ?? "A Smart Search"
        }
        if let list {
            return list.name.emojiUnescapedString
        }
        return String(localized: "A List")
    }

    var subtitle: String? {
        switch kind {
        case .smartSearch:
            return String(localized: "Smart Search")
        case .customList:
            return list?.isSmartList == true ? "Smart List" : "Custom List"
        case .likedList:
            return String(localized: "Liked List")
        case .collaboration:
            return String(localized: "Collaboration")
        }
    }

    enum CodingKeys: String, CodingKey {
        case kind
        case smartSearch
        case list
        case enabled
        case rank
    }

    init(kind: Kind, smartSearch: SmartSearch?, list: List?, enabled: Bool, rank: Int) {
        self.kind = kind
        self.smartSearch = smartSearch
        self.list = list
        self.enabled = enabled
        self.rank = rank
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(Kind.self, forKey: .kind)
        smartSearch = try container.decodeIfPresent(SmartSearch.self, forKey: .smartSearch)
        list = try container.decodeIfPresent(List.self, forKey: .list)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        rank = try container.decodeIfPresent(Int.self, forKey: .rank) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(smartSearch, forKey: .smartSearch)
        try container.encodeIfPresent(list, forKey: .list)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(rank, forKey: .rank)
    }
}

@MainActor
final class MovieToWatchSettingsViewModel: ObservableObject {
    @Published var watchlist: Bool
    @Published var recommended: Bool
    @Published var collected: Bool

    @Published var availableSmartSearches: [SmartSearch]
    @Published var availableCustomLists: [List]
    @Published var availableLikedLists: [List]
    @Published var availableCollaborations: [List]

    @Published var otherListItems: [MovieToWatchListItem]

    @Published var sort: MovieToWatchSettings.Sort
    @Published var reverse: Bool
    @Published var hideDuplicates: Bool
    @Published var upcomingEnabled: Bool
    @Published var statsEnabled: Bool
    @Published var groupMode: MovieToWatchGroupMode

    @Published private(set) var shouldRefresh = false

    private let disposeBag = DisposeBag()
    private let settings = MovieToWatchSettings.shared

    init() {
        watchlist = settings.watchlist
        recommended = settings.recommended
        collected = settings.collected
        sort = settings.sort
        reverse = settings.reverse
        hideDuplicates = settings.hideDuplicates
        upcomingEnabled = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.upcoming")
        statsEnabled = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.stats")
        groupMode = MovieToWatchGroupMode.currentValue()

        availableSmartSearches = SmartSearch.smartSearches(for: .movie)
        availableCustomLists = ListsManager.shared.ownedLists
        availableLikedLists = [] // Will be set by the receiver once it's binded
        availableCollaborations = CollaborationsManager.shared.collaborations
        otherListItems = [] // Will be set by the receiver once it's binded

        rebuildOtherListItems()
        bindReceivers()
    }

    var sortedSorts: [MovieToWatchSettings.Sort] {
        MovieToWatchSettings.Sort.allCases
    }

    func setWatchlist(_ newValue: Bool) {
        updateSetting(\.watchlist, settingsKeyPath: \.watchlist, to: newValue)
    }

    func setRecommended(_ newValue: Bool) {
        updateSetting(\.recommended, settingsKeyPath: \.recommended, to: newValue)
    }

    func setCollected(_ newValue: Bool) {
        updateSetting(\.collected, settingsKeyPath: \.collected, to: newValue)
    }

    func addSmartSearch(_ smartSearch: SmartSearch) {
        addOtherList(kind: .smartSearch, smartSearch: smartSearch, list: nil)
    }

    func addCustomList(_ list: List) {
        addOtherList(kind: .customList, smartSearch: nil, list: list)
    }

    func addLikedList(_ list: List) {
        addOtherList(kind: .likedList, smartSearch: nil, list: list)
    }

    func addCollaboration(_ list: List) {
        addOtherList(kind: .collaboration, smartSearch: nil, list: list)
    }

    func setOtherList(_ item: MovieToWatchListItem, enabled: Bool) {
        updateOtherLists { configs in
            guard let index = configs.firstIndex(where: { $0.id == item.id }) else { return }
            configs[index].enabled = enabled
        }
    }

    func moveOtherLists(from offsets: IndexSet, to destination: Int) {
        var items = otherListItems
        items.move(fromOffsets: offsets, toOffset: destination)
        replaceOtherLists(with: items)
    }

    func deleteOtherLists(at offsets: IndexSet) {
        var items = otherListItems
        items.remove(atOffsets: offsets)
        replaceOtherLists(with: items)
    }

    func isAdded(_ smartSearch: SmartSearch) -> Bool {
        settings.otherLists.contains { $0.matches(kind: .smartSearch, smartSearch: smartSearch) }
    }

    func isAdded(_ list: List, kind: MovieToWatchListItem.Kind) -> Bool {
        settings.otherLists.contains { $0.matches(kind: kind, list: list) }
    }

    func select(sort newSort: MovieToWatchSettings.Sort) {
        applyChange {
            if sort != newSort {
                reverse = false
                settings.reverse = false
            }
            sort = newSort
            settings.sort = newSort
        }
    }

    func setReverse(_ newValue: Bool) {
        updateSetting(\.reverse, settingsKeyPath: \.reverse, to: newValue)
    }

    func setHideDuplicates(_ newValue: Bool) {
        guard PurchaseManager.shared.purchased else {
            UIApplication.shared.switchToPurchase(for: .toWatch)
            return
        }
        hideDuplicates = newValue
        settings.hideDuplicates = newValue
        movieToWatchHideDuplicatesTransmitter.broadcast(newValue)
    }

    func setUpcomingEnabled(_ newValue: Bool) {
        guard PurchaseManager.shared.purchased else {
            UIApplication.shared.switchToPurchase(for: .toWatch)
            return
        }
        upcomingEnabled = newValue
        UserDefaults.standard.setValue(newValue, forKey: "MovieToWatchSettings.upcoming")
        UserDefaults.standard.synchronize()
        movieUpcomingEnabledTransmitter.broadcast(newValue)
    }

    func setStatsEnabled(_ newValue: Bool) {
        statsEnabled = newValue
        UserDefaults.standard.set(newValue, forKey: "MovieToWatchSettings.stats")
        movieToWatchStatsEnabledTransmitter.broadcast(newValue)
    }

    func setGroupMode(_ newValue: MovieToWatchGroupMode) {
        guard PurchaseManager.shared.purchased else {
            UIApplication.shared.switchToPurchase(for: .toWatch)
            return
        }
        groupMode = newValue
        newValue.persist()
        movieToWatchGroupModeTransmitter.broadcast(newValue)
    }

    func label(for sort: MovieToWatchSettings.Sort) -> String {
        let reversed = reverse && self.sort == sort
        switch sort {
        case .released:
            return reversed ? "Oldest Release" : "Recently Released"
        case .rating:
            return reversed ? "Worst Trakt Rating (%)" : "Best Trakt Rating (%)"
        case .voteCount:
            return reversed ? "Least Vote Count" : "Most Vote Count"
        case .runtime:
            return reversed ? "Shortest" : "Longest"
        case .random:
            return reversed ? "Still Random" : "Random"
        case .automatic:
            return reversed ? "Automatic (Reversed)" : "Automatic"
        case .title:
            return reversed ? "Reverse Alphabetical" : "Alphabetical"
        }
    }

    func broadcastIfNeeded() {
        guard shouldRefresh else { return }
        settings.setDefaultIfNeeded()
        shouldRefresh = false
        movieToWatchSettingsUpdatedTransmitter.broadcast(settings)
    }

    private func addOtherList(kind: MovieToWatchListItem.Kind,
                              smartSearch: SmartSearch?,
                              list: List?) {
        updateOtherLists { configs in
            let identifier = MovieToWatchListItem.identifier(kind: kind,
                                                             smartSearch: smartSearch,
                                                             list: list)
            if let index = configs.firstIndex(where: { $0.id == identifier }) {
                configs[index].enabled = true
                if let smartSearch { configs[index].smartSearch = smartSearch }
                if let list { configs[index].list = list }
            } else {
                configs.append(.init(kind: kind,
                                     smartSearch: smartSearch,
                                     list: list,
                                     enabled: true,
                                     rank: nextRank(from: configs)))
            }
        }
    }

    private func updateOtherLists(_ transform: (inout [MovieToWatchListItem]) -> Void) {
        var configs = settings.otherLists
        transform(&configs)
        configs.sort { $0.rank < $1.rank }
        configs = configs.enumerated().map { index, item in
            var updated = item
            updated.rank = index
            return updated
        }
        guard configs != settings.otherLists else {
            rebuildOtherListItems()
            return
        }
        applyChange {
            settings.otherLists = configs
        }
        rebuildOtherListItems()
    }

    private func rebuildOtherListItems() {
        otherListItems = settings.otherLists
            .sorted { $0.rank < $1.rank }
    }

    private func nextRank(from configs: [MovieToWatchListItem]? = nil) -> Int {
        let source = configs ?? settings.otherLists
        return (source.map { $0.rank }.max() ?? -1) + 1
    }

    private func pruneUnavailableOtherLists() {
        updateOtherLists { configs in
            configs = configs.compactMap { config in
                switch config.kind {
                case .smartSearch:
                    guard let search = config.smartSearch else { return nil }
                    guard let available = availableSmartSearches.first(where: { $0 == search }) else { return nil }
                    var updated = config
                    updated.smartSearch = available
                    return updated
                case .customList:
                    guard let list = config.list else { return nil }
                    guard let available = availableCustomLists.first(where: { $0 == list }) else { return nil }
                    var updated = config
                    updated.list = available
                    return updated
                case .likedList:
                    guard let list = config.list else { return nil }
                    guard let available = availableLikedLists.first(where: { $0 == list }) else { return nil }
                    var updated = config
                    updated.list = available
                    return updated
                case .collaboration:
                    guard let list = config.list else { return nil }
                    guard let available = availableCollaborations.first(where: { $0 == list }) else { return nil }
                    var updated = config
                    updated.list = available
                    return updated
                }
            }
        }
    }

    private func replaceOtherLists(with items: [MovieToWatchListItem]) {
        let ranked = items.enumerated().map { index, item in
            var updated = item
            updated.rank = index
            return updated
        }
        updateOtherLists { configs in
            configs = ranked
        }
    }

    private func updateSetting(_ stateKeyPath: ReferenceWritableKeyPath<MovieToWatchSettingsViewModel, Bool>,
                               settingsKeyPath: ReferenceWritableKeyPath<MovieToWatchSettings, Bool>,
                               to newValue: Bool) {
        applyChange {
            self[keyPath: stateKeyPath] = newValue
            settings[keyPath: settingsKeyPath] = newValue
        }
    }

    private func applyChange(_ updates: () -> Void) {
        guard PurchaseManager.shared.purchased else {
            UIApplication.shared.switchToPurchase(for: .toWatch)
            return
        }
        updates()
        settings.setDefaultIfNeeded()
        syncFromSettings()
        shouldRefresh = true
    }

    private func bindReceivers() {
        movieToWatchSettingsUpdatedReceiver.listen { [weak self] _ in
            guard let self else { return }
            syncFromSettings()
        }.disposed(by: disposeBag)

        onOwnedListsChangedReceiver.hotOnly().listen { [weak self] lists in
            guard let self else { return }
            availableCustomLists = lists
            pruneUnavailableOtherLists()
        }.disposed(by: disposeBag)

        onLikedListsChangedReceiver.listen { [weak self] likedList in
            guard let self else { return }
            availableLikedLists = likedList
            pruneUnavailableOtherLists()
        }.disposed(by: disposeBag)

        onCollaborationsChangedReceiver.hotOnly().listen { [weak self] collaborations in
            guard let self else { return }
            availableCollaborations = collaborations
            pruneUnavailableOtherLists()
        }.disposed(by: disposeBag)

        onMovieSmartSearchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self else { return }
            availableSmartSearches = SmartSearch.smartSearches(for: .movie)
            pruneUnavailableOtherLists()
        }.disposed(by: disposeBag)
    }

    private func syncFromSettings() {
        watchlist = settings.watchlist
        recommended = settings.recommended
        collected = settings.collected
        sort = settings.sort
        reverse = settings.reverse
        hideDuplicates = settings.hideDuplicates
        upcomingEnabled = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.upcoming")
        statsEnabled = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.stats")
        groupMode = MovieToWatchGroupMode.currentValue()
        rebuildOtherListItems()
    }
}

struct MovieToWatchSettingsView: View {
    @ObservedObject var viewModel: MovieToWatchSettingsViewModel
    @State private var editMode: EditMode = .inactive
    @State private var isPresentingAddListPicker = false

    var body: some View {
        RipppleList {
            Section {
                toggleRow(title: String(localized: "Watchlisted"),
                          value: Binding(get: { viewModel.watchlist },
                                         set: { viewModel.setWatchlist($0) }))
                toggleRow(title: String(localized: "Favorites"),
                          value: Binding(get: { viewModel.recommended },
                                         set: { viewModel.setRecommended($0) }))
                toggleRow(title: String(localized: "Collected"),
                          value: Binding(get: { viewModel.collected },
                                         set: { viewModel.setCollected($0) }))
            } header: {
                Text("Find movies in:")
            }

            Section {
                ForEach(viewModel.otherListItems) { item in
                    otherListRow(item: item)
                }.onMove(perform: viewModel.moveOtherLists)
                    .onDelete(perform: viewModel.deleteOtherLists)
                addListMenuRow
            } header: {
                HStack {
                    Text("And also movies in:")
                    Spacer()
                    Button(editMode == .active ? String(localized: "Done") : String(localized: "Edit")) {
                        editMode = editMode == .active ? .inactive : .active
                    }
                }
            } footer: {
                if viewModel.otherListItems.contains(where: { $0.enabled && $0.list?.isSmartList == true }) {
                    Text("Each Smart List adds up to \(TraktAPIProvider.smartListToWatchItemsLimit) items to To Watch.")
                }
            }

            Section {
                sortingRow
                reverseRow
            } header: {
                Text("Then:")
            }

            Section {
                upcomingRow
                groupingRow
                hideDuplicatesRow
                statsRow
            } header: {
                Text("Display options:")
            }
        }.listStyle(.insetGrouped)
            .onDisappear {
                viewModel.broadcastIfNeeded()
            }
            .environment(\.editMode, $editMode)
            .sheet(isPresented: $isPresentingAddListPicker) {
                MovieAddListPickerView(viewModel: viewModel)
            }
            .buttonStyle(.borderless)
    }

    private func toggleRow(title: String, value: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Toggle(title, isOn: value)
                .labelsHidden()
        }.contentShape(Rectangle())
    }

    private func otherListRow(item: MovieToWatchListItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .foregroundStyle(.primary)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(get: { item.enabled }, set: { viewModel.setOtherList(item, enabled: $0) }))
                .labelsHidden()
        }.contentShape(Rectangle())
    }

    private var addListMenuRow: some View {
        Button {
            isPresentingAddListPicker = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                Text("Add List")
            }
        }
    }

    private var sortingRow: some View {
        HStack {
            Text("Sort By")
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                ForEach(viewModel.sortedSorts, id: \.self) { sort in
                    Button {
                        viewModel.select(sort: sort)
                    } label: {
                        HStack {
                            Text(viewModel.label(for: sort))
                            Spacer()
                            if viewModel.sort == sort {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(viewModel.label(for: viewModel.sort))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.callout)
                }
            }
        }
    }

    private var reverseRow: some View {
        HStack {
            Text("Reversed")
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: Binding(get: { viewModel.reverse },
                                     set: { viewModel.setReverse($0) }))
                .labelsHidden()
        }
    }

    private var hideDuplicatesRow: some View {
        HStack {
            Text("Hide Duplicates Across Lists")
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: Binding(get: { viewModel.hideDuplicates },
                                     set: { viewModel.setHideDuplicates($0) }))
                .labelsHidden()
        }
    }

    private var groupingRow: some View {
        HStack {
            Text("Group")
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                Button {
                    viewModel.setGroupMode(.byLists)
                } label: {
                    HStack {
                        Text("By Lists")
                        Spacer()
                        if viewModel.groupMode == .byLists {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                Button {
                    viewModel.setGroupMode(.singleList)
                } label: {
                    HStack {
                        Text("In One List")
                        Spacer()
                        if viewModel.groupMode == .singleList {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(viewModel.groupMode.label)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.callout)
                }
            }
        }
    }

    private var statsRow: some View {
        Toggle("Stats", isOn: Binding(get: { viewModel.statsEnabled },
                                      set: { viewModel.setStatsEnabled($0) }))
    }

    private var upcomingRow: some View {
        HStack {
            Text(UpcomingLabelManager.shared.label)
                .foregroundStyle(.primary)
            Spacer()
            Toggle("", isOn: Binding(get: { viewModel.upcomingEnabled },
                                     set: { viewModel.setUpcomingEnabled($0) }))
                .labelsHidden()
        }
    }
}

struct MovieAddListPickerView: View {
    @ObservedObject var viewModel: MovieToWatchSettingsViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var selectedIDs: Set<String>

    init(viewModel: MovieToWatchSettingsViewModel) {
        self.viewModel = viewModel
        let addedIDs = Set(viewModel.otherListItems.map(\.id))
        _selectedIDs = State(initialValue: addedIDs)
    }

    var body: some View {
        NavigationStack {
            RipppleList {
                listSection(title: String(localized: "Custom Lists"),
                            lists: viewModel.availableCustomLists.filter { !$0.isSmartList },
                            kind: .customList)
                listSection(title: String(localized: "Smart Lists"),
                            lists: viewModel.availableCustomLists.filter { $0.isSmartList },
                            kind: .customList)
                listSection(title: String(localized: "Liked Lists"),
                            lists: viewModel.availableLikedLists,
                            kind: .likedList)
                listSection(title: String(localized: "Collaborations"),
                            lists: viewModel.availableCollaborations,
                            kind: .collaboration)
                smartSearchSection
                if hasNoResults {
                    Section {
                        Text("No Custom List, Smart List, Liked List, Collaboration or Smart Search found.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Add List")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: String(localized: "Search"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "checkmark")
                    }
                }
            }
        }
    }

    private var hasNoResults: Bool {
        filteredSmartSearches.isEmpty &&
            filteredCustomLists.isEmpty &&
            filteredLikedLists.isEmpty &&
            filteredCollaborations.isEmpty
    }

    private var filteredSmartSearches: [SmartSearch] {
        viewModel.availableSmartSearches.filter { matchesSearch($0.name ?? "A Smart Search") }
    }

    private var filteredCustomLists: [List] {
        viewModel.availableCustomLists.filter { matchesSearch($0.name.emojiUnescapedString) }
    }

    private var filteredLikedLists: [List] {
        viewModel.availableLikedLists.filter { matchesSearch($0.name.emojiUnescapedString) }
    }

    private var filteredCollaborations: [List] {
        viewModel.availableCollaborations.filter { matchesSearch($0.name.emojiUnescapedString) }
    }

    @ViewBuilder
    private var smartSearchSection: some View {
        if filteredSmartSearches.isEmpty == false {
            Section("Smart Searches") {
                ForEach(filteredSmartSearches, id: \.self) { smartSearch in
                    let id = MovieToWatchListItem.identifier(kind: .smartSearch,
                                                             smartSearch: smartSearch,
                                                             list: nil)
                    selectionRow(id: id,
                                 title: smartSearch.name ?? String(localized: "A Smart Search"),
                                 subtitle: itemCountText(count: smartSearch.count))
                }
            }
        }
    }

    @ViewBuilder
    private func listSection(title: String,
                             lists: [List],
                             kind: MovieToWatchListItem.Kind) -> some View {
        let filtered = lists.filter { matchesSearch($0.name.emojiUnescapedString) }
        if filtered.isEmpty == false {
            Section(title) {
                ForEach(filtered, id: \.self) { list in
                    let id = MovieToWatchListItem.identifier(kind: kind,
                                                             smartSearch: nil,
                                                             list: list)
                    selectionRow(id: id,
                                 title: list.name.emojiUnescapedString,
                                 subtitle: list.isSmartList ? list.description ?? String(localized: "Smart List") : itemCountText(count: list.itemCount))
                }
            }
        }
    }

    private func selectionRow(id: String,
                              title: String,
                              subtitle: String) -> some View {
        Button {
            toggleSelection(for: id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if selectedIDs.contains(id) {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color(UIColor(asset: .globalTint)))
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleSelection(for id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
            disableItem(with: id)
        } else {
            selectedIDs.insert(id)
            addItem(with: id)
        }
    }

    private func matchesSearch(_ text: String) -> Bool {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return true }
        return text.range(of: trimmed, options: .caseInsensitive) != nil
    }

    private func itemCountText(count: Int?) -> String {
        let value = count ?? 0
        return value == 1 ? "1 item" : String(format: String(localized: "%@ items"), "\(value)")
    }

    private func addItem(with id: String) {
        if let smartSearch = viewModel.availableSmartSearches.first(where: { MovieToWatchListItem.identifier(kind: .smartSearch, smartSearch: $0, list: nil) == id }) {
            viewModel.addSmartSearch(smartSearch)
            return
        }
        if let list = viewModel.availableCustomLists.first(where: { MovieToWatchListItem.identifier(kind: .customList, smartSearch: nil, list: $0) == id }) {
            viewModel.addCustomList(list)
            return
        }
        if let list = viewModel.availableLikedLists.first(where: { MovieToWatchListItem.identifier(kind: .likedList, smartSearch: nil, list: $0) == id }) {
            viewModel.addLikedList(list)
            return
        }
        if let list = viewModel.availableCollaborations.first(where: { MovieToWatchListItem.identifier(kind: .collaboration, smartSearch: nil, list: $0) == id }) {
            viewModel.addCollaboration(list)
            return
        }
    }

    private func disableItem(with id: String) {
        guard let index = viewModel.otherListItems.firstIndex(where: { $0.id == id }) else { return }
        viewModel.deleteOtherLists(at: IndexSet(integer: index))
    }
}

final class MovieToWatchSettingsViewController: RipppleHostingController<MovieToWatchSettingsView> {
    private let viewModel = MovieToWatchSettingsViewModel()

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder, rootView: MovieToWatchSettingsView(viewModel: viewModel))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        presentationController?.delegate = self
        navigationController?.presentationController?.delegate = self
    }

    @IBAction func info(_ sender: Any) {
        let controller = RipppleHostingController(rootView: MovieToWatchInfoView())
        controller.modalPresentationStyle = .formSheet
        present(controller, animated: true, completion: nil)
    }

    @IBAction func done(_ sender: Any) {
        viewModel.broadcastIfNeeded()
        dismiss(animated: true, completion: nil)
    }
}

final class MovieToWatchSettings {
    private let disposeBag = DisposeBag()

    private init() {
        watchlist = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.watchlist")
        recommended = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.recommended")
        collected = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.collected")

        sort = Sort(rawValue: UserDefaults.standard.integer(forKey: "MovieToWatchSettings.sort")) ?? Sort.automatic
        reverse = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.reverse")
        hideDuplicates = UserDefaults.standard.bool(forKey: "MovieToWatchSettings.hideDuplicates")

        if let encodedOtherLists = UserDefaults.standard.object(forKey: "MovieToWatchSettings.otherLists") as? Data,
           let storedOtherLists = try? JSONDecoder().decode([MovieToWatchListItem].self, from: encodedOtherLists) {
            otherLists = storedOtherLists
        }

        ensureSequentialRanks()
        setDefaultIfNeeded()

        onOwnedListsChangedReceiver.hotOnly().listen { [weak self] lists in
            guard let self else { return }
            refreshOtherLists(customLists: lists)
        }.disposed(by: disposeBag)

        onLikedListsChangedReceiver.hotOnly().listen { [weak self] likedList in
            guard let self else { return }
            refreshOtherLists(likedLists: likedList)
        }.disposed(by: disposeBag)

        onCollaborationsChangedReceiver.hotOnly().listen { [weak self] collaborations in
            guard let self else { return }
            refreshOtherLists(collaborations: collaborations)
        }.disposed(by: disposeBag)

        onMovieSmartSearchChangedReceiver.hotOnly().listen { [weak self] _ in
            guard let self else { return }
            let smartSearchMovies = SmartSearch.smartSearches(for: .movie)
            refreshOtherLists(smartSearches: smartSearchMovies)
        }.disposed(by: disposeBag)
    }

    fileprivate func setDefaultIfNeeded() {
        if watchlist == false,
           recommended == false,
           collected == false,
           !(otherLists.contains(where: { $0.enabled }) == true) {
            watchlist = true
        }
    }

    enum Sort: Int, CaseIterable {
        case automatic = 0
        case released = 1
        case rating = 2
        case voteCount = 3
        case runtime = 4
        case random = 5
        case title = 6
    }

    static let shared = MovieToWatchSettings()

    var otherLists = [MovieToWatchListItem]() {
        didSet {
            if let encoded = try? JSONEncoder().encode(otherLists) {
                UserDefaults.standard.set(encoded, forKey: "MovieToWatchSettings.otherLists")
                UserDefaults.standard.synchronize()
            }
            setDefaultIfNeeded()
        }
    }

    var smartSearches: [SmartSearch] {
        let ordered = otherLists.sorted { $0.rank < $1.rank }
        return ordered.compactMap { config in
            guard config.enabled else { return nil }
            if case .smartSearch = config.kind {
                return config.smartSearch
            }
            return nil
        }
    }

    var lists: [List] {
        let ordered = otherLists.sorted { $0.rank < $1.rank }
        return ordered.compactMap { config in
            guard config.enabled else { return nil }
            if case .customList = config.kind {
                return config.list
            }
            return nil
        }
    }

    var watchlist = true {
        didSet {
            UserDefaults.standard.set(watchlist, forKey: "MovieToWatchSettings.watchlist")
            UserDefaults.standard.synchronize()
        }
    }

    var recommended = true {
        didSet {
            UserDefaults.standard.set(recommended, forKey: "MovieToWatchSettings.recommended")
            UserDefaults.standard.synchronize()
        }
    }

    var collected = true {
        didSet {
            UserDefaults.standard.set(collected, forKey: "MovieToWatchSettings.collected")
            UserDefaults.standard.synchronize()
        }
    }

    var sort = Sort.automatic {
        didSet {
            UserDefaults.standard.set(sort.rawValue, forKey: "MovieToWatchSettings.sort")
            UserDefaults.standard.synchronize()
        }
    }

    var reverse = false {
        didSet {
            UserDefaults.standard.set(reverse, forKey: "MovieToWatchSettings.reverse")
            UserDefaults.standard.synchronize()
        }
    }

    var hideDuplicates = false {
        didSet {
            UserDefaults.standard.set(hideDuplicates, forKey: "MovieToWatchSettings.hideDuplicates")
            UserDefaults.standard.synchronize()
        }
    }

    private func ensureSequentialRanks() {
        let normalized = otherLists.enumerated().map { index, item -> MovieToWatchListItem in
            var updated = item
            updated.rank = index
            return updated
        }
        if normalized != otherLists {
            otherLists = normalized
        }
    }

    /// Removes a deleted list so refreshes stop requesting it.
    func remove(list: List) {
        guard otherLists.contains(where: { $0.list == list }) else { return }
        otherLists = otherLists.filter { $0.list != list }.enumerated().map { index, item in
            var copy = item
            copy.rank = index
            return copy
        }
        movieToWatchSettingsUpdatedTransmitter.broadcast(self)
    }

    private func refreshOtherLists(customLists: [List]? = nil,
                                   likedLists: [List]? = nil,
                                   collaborations: [List]? = nil,
                                   smartSearches: [SmartSearch]? = nil) {
        var updated = otherLists

        if let provided = smartSearches {
            updated = updated.map { item in
                guard item.kind == .smartSearch, let current = item.smartSearch,
                      let refreshed = provided.first(where: { $0 == current }) else { return item }
                var copy = item
                copy.smartSearch = refreshed
                return copy
            }
        } else if let provided = customLists {
            updated = updated.map { item in
                guard item.kind == .customList, let current = item.list,
                      let refreshed = provided.first(where: { $0 == current }) else { return item }
                var copy = item
                copy.list = refreshed
                return copy
            }
        } else if let provided = likedLists {
            updated = updated.map { item in
                guard item.kind == .likedList, let current = item.list,
                      let refreshed = provided.first(where: { $0 == current }) else { return item }
                var copy = item
                copy.list = refreshed
                return copy
            }
        } else if let provided = collaborations {
            updated = updated.map { item in
                guard item.kind == .collaboration, let current = item.list,
                      let refreshed = provided.first(where: { $0 == current }) else { return item }
                var copy = item
                copy.list = refreshed
                return copy
            }
        }

        // Normalize ranks without changing order
        updated = updated.enumerated().map { index, item in
            var copy = item
            copy.rank = index
            return copy
        }

        otherLists = updated
        movieToWatchSettingsUpdatedTransmitter.broadcast(self)
    }
}

extension MovieToWatchSettingsViewController: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        viewModel.broadcastIfNeeded()
    }
}
