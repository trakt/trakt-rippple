//
//  CustomListsViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 10/12/2019.
//  Copyright © Trakt. All rights reserved.
//

import NVActivityIndicatorView
import Receiver
import SafariServices
import UIKit

final class CustomListsViewController: UITableViewController {
    enum Section: Int, Hashable {
        case loading
        case error
        case standard
        case content
        case smart
        case liked
    }

    enum Wrapper: Hashable {
        case standard(name: String, card: CardType, segue: String)
        case list(List, isLiked: Bool)
        case spacer(Float)
        case header(String, String)
    }

    final class ListsDiffableDataSource: UITableViewDiffableDataSource<Section, Wrapper> {
        override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
            guard let item = itemIdentifier(for: indexPath) else { return false }
            switch item {
            case .list(_, let isLiked):
                return !isLiked
            default:
                return false
            }
        }

        override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
            guard editingStyle == .delete else { return }
            guard let item = itemIdentifier(for: indexPath) else { return }
            guard case .list(let list, let isLiked) = item, isLiked == false else { return }

            if list.isSmartList {
                SwiftMessages.show(message: String(localized: "Deleting List..."), style: .loading)
                ListsManager.shared.delete(smartList: list) { result in
                    switch result {
                    case .success:
                        SwiftMessages.show(message: String(localized: "👍 Your list has been deleted"))
                    case .failure(let error):
                        SwiftMessages.show(message: String(localized: "😓 Error deleting"), style: .error(error))
                    }
                }
                return
            }

            if list.name.localizedCaseInsensitiveContains("[couchmoney.tv]") {
                UIApplication.shared.present(SFSafariViewController(url: URL(string: "https://couchmoney.tv/mylists")!))
                return
            }

            if SessionManager.shared.isLoggedOut { return }

            SwiftMessages.show(message: String(localized: "Deleting List..."), style: .loading)

            TraktAPIProvider.provider.request(.deleteList(id: list.identifiers.trakt!), callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                switch result {
                case .success:
                    DispatchQueue.main.async {
                        ListsManager.shared.refresh()
                        SwiftMessages.show(message: String(localized: "👍 Your list has been deleted"))
                    }
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("customLists request failure \(error)")
                        ListsManager.shared.refresh()
                        SwiftMessages.show(message: String(localized: "😓 Error deleting"), style: .error(error))
                    }
                }
            }
        }

        override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
            guard let item = itemIdentifier(for: indexPath) else { return false }
            switch item {
            case .list(let list, let isLiked):
                return !isLiked && !list.isSmartList
            default:
                return false
            }
        }

        override func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
            if SessionManager.shared.isLoggedOut { return }

            if sectionIdentifier(for: sourceIndexPath.section) != .content { return }
            if sectionIdentifier(for: destinationIndexPath.section) != .content { return }
            if sourceIndexPath == destinationIndexPath { return }

            ListsManager.shared.lists.move(fromOffsets: IndexSet(integer: sourceIndexPath.row),
                                           toOffset: destinationIndexPath.row)
            let ids = ListsManager.shared.lists.compactMap { $0.identifiers.trakt }

            TraktAPIProvider.noRatingProvider.request(.reorderLists(ids: ids), callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
                switch result {
                case .success:
                    ListsManager.shared.refresh()
                case .failure(let error):
                    DispatchQueue.main.async {
                        print("customLists request failure \(error)")
                        ListsManager.shared.refresh()
                        SwiftMessages.show(message: String(localized: "😓 Error reordering"), style: .error(error))
                    }
                }
            }
        }
    }

    var user: User!

    required init?(coder aDecoder: NSCoder) {
        user = UserManager.shared.currentUser
        super.init(coder: aDecoder)
    }

    private var listsSubtitle = String(localized: "Loading...")
    private var listBarButtonItems: [UIBarButtonItem]?
    private let listsSearchResults = ListsSearchViewController()
    private lazy var searchController = UISearchController(searchResultsController: listsSearchResults)

    private var lists = [List]()
    private var smartLists = [List]()
    private var likedLists = [List]()

    private let disposeBag = DisposeBag()

    @IBOutlet private var addListBarButtonItem: UIBarButtonItem?

    // Paging Management
    @IBOutlet private var loadingView: UIView!
    @IBOutlet private var animationViewContainer: UIView!
    private var showLoading = true

    // Error Management
    @IBOutlet private var errorView: UIView!
    private var error: Error? {
        didSet {
            if let error = error {
                errorLabel.text = String(format: NSLocalizedString("An error occurred while fetching your lists.\n%@", comment: ""), "\(error.localizedDescription)")
            } else {
                errorLabel.text = String(localized: "An error occurred while fetching your lists...")
            }
        }
    }

    @IBOutlet var errorLabel: UILabel!

    private lazy var dataSource = ListsDiffableDataSource(tableView: tableView) { [weak self] tableView, indexPath, item in
        guard let self = self else { return UITableViewCell() }
        switch item {
        case .standard(let name, let card, _):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "standard list", for: indexPath) as? StandardListTableViewCell else {
                return UITableViewCell()
            }
            cell.title.text = NSLocalizedString(name, comment: "")
            cell.card.cardType = card
            cell.chevron.isHidden = tableView.isEditing
            return cell
        case .list(let list, let isLiked):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: "custom list", for: indexPath) as? ListTableViewCell else {
                return UITableViewCell()
            }
            cell.user = isLiked ? nil : self.user
            cell.list = list
            cell.isEditingMode = tableView.isEditing && !isLiked
            cell.delegate = self
            return cell
        case .spacer(let space):
            if let cell = tableView.dequeueReusableCell(withIdentifier: "spacer") as? SpacerTableViewCell {
                cell.space = space
                return cell
            } else {
                return UITableViewCell()
            }
        case .header(let headerTitle, let headerSubtitle):
            let cell = tableView.dequeueReusableCell(withIdentifier: "header") as! ActivityHeaderTableViewCell
            cell.title.text = headerTitle
            cell.subtitle?.text = headerSubtitle
            return cell
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.style = .browser
        navigationItem.subtitle = String(localized: "Loading...")

        // if it's not the first VC on the stack, it means it's not the main user activities view but another user's
        if navigationController?.viewControllers.first != self {
            navigationItem.leftBarButtonItem = nil
        } else {
            restore()
            #if targetEnvironment(macCatalyst)
            // On Mac Catalyst, do not show a left bar button item.
            navigationItem.leftBarButtonItem = nil
            #else
            if UIDevice.current.userInterfaceIdiom == .pad {
                // On iPad, do not show a left bar button item.
                navigationItem.leftBarButtonItem = nil
            }
            #endif
        }

        if user.isCurrentUser {
            navigationItem.title = String(localized: "Your Lists")
        } else {
            navigationItem.title = String(format: NSLocalizedString("%@'s Lists", comment: ""), "\(user.username)")
            navigationItem.rightBarButtonItems = nil
        }

        listBarButtonItems = navigationItem.rightBarButtonItems
        searchController.delegate = self
        searchController.searchResultsUpdater = listsSearchResults
        searchController.showsSearchResultsController = true
        searchController.searchBar.placeholder = String(localized: "Search Lists")
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = true
        definesPresentationContext = true
        listsSearchResults.listDelegate = self
        listsSearchResults.onSubtitleChanged = { [weak self] subtitle in
            guard let self = self, self.searchController.isActive else { return }
            self.navigationItem.subtitle = subtitle
        }
        listsSearchResults.onSelectList = { [weak self] list in
            guard let self = self else { return }
            self.searchController.searchBar.resignFirstResponder()
            self.openList(list)
        }
        listsSearchResults.onSelectBrowse = { [weak self] tab in
            guard let self = self else { return }
            self.searchController.searchBar.resignFirstResponder()
            self.saveStandardList("\(tab.rawValue.lowercased()) lists")
            self.openBrowseLists(tab, animated: true)
        }

        tableView.allowsSelectionDuringEditing = true

        tableView.separatorStyle = .none

        let loading = NVActivityIndicatorView(frame: CGRect(x: 0,
                                                            y: 0,
                                                            width: animationViewContainer.frame.width,
                                                            height: animationViewContainer.frame.height))
        loading.color = UIColor(asset: .globalTint)
        loading.type = .ballScaleMultiple
        loading.startAnimating()

        animationViewContainer.addSubview(loading)

        tableView.allowsFocus = false
        tableView.register(UINib(nibName: "StandardListTableViewCell", bundle: nil), forCellReuseIdentifier: "standard list")
        tableView.register(UINib(nibName: "CustomListTableViewCell", bundle: nil), forCellReuseIdentifier: "custom list")
        tableView.register(UINib(nibName: "SpacerTableViewCell", bundle: nil), forCellReuseIdentifier: "spacer")
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")

        tableView.sectionHeaderHeight = 0
        tableView.sectionFooterHeight = 0

        tableView.dragInteractionEnabled = false
        tableView.dropDelegate = self

        tableView.dataSource = dataSource

        // Initial data source state with loading if necessary
        if showLoading {
            applySnapshot(animating: false)
        }

        if user.isCurrentUser {
            onCustomListsChangedReceiver.listen { [weak self] lists in
                guard let self = self else { return }
                if UserManager.shared.currentUser == nil { return }
                self.lists = lists
                self.showLoading = false
                self.refreshControl?.isEnabled = true
                self.refreshControl?.endRefreshing()
                self.error = nil
                self.applySnapshot(animating: true, reload: true)
                self.updateListCreationButton()
            }.disposed(by: disposeBag)

            onSmartListsChangedReceiver.listen { [weak self] smartLists in
                guard let self = self else { return }
                if UserManager.shared.currentUser == nil { return }
                self.smartLists = smartLists
                self.applySnapshot(animating: true, reload: true)
            }.disposed(by: disposeBag)
        } else {
            fetchCustomLists()
            fetchSmartLists()
        }

        navigationController?.delegate = self

        onLikedListsChangedReceiver.listen { [weak self] likedList in
            guard let self = self else { return }
            if self.user.isCurrentUser == false { return }
            self.likedLists = likedList
            if self.tableView.isEditing { return }
            self.applySnapshot(animating: true)
        }.disposed(by: disposeBag)

        #if !targetEnvironment(macCatalyst)
        refreshControl = UIRefreshControl()
        #endif
        refreshControl?.addTarget(self, action: #selector(refresh(_:)), for: .valueChanged)

        commandReceiver.listen { [weak self] keyCommand in
            guard let self = self else { return }
            if keyCommand.input == "R", keyCommand.modifierFlags == .command {
                self.refresh(self.refreshControl as Any)
            }
        }.disposed(by: disposeBag)

        updateListCreationButton()
    }

    /// Both entries stay visible at the limit, so reaching it reads as an account limit rather than a missing feature.
    private func updateListCreationButton() {
        let newSmartList = UIAction(title: String(localized: "New Smart List"), image: UIImage(systemName: "sparkles")) { [weak self] _ in
            guard let self = self else { return }
            SmartListBuilderViewController.present(from: self)
        }
        let newCustomList = UIAction(title: String(localized: "New Custom List"), image: UIImage(systemName: "list.bullet")) { [weak self] _ in
            guard let self = self else { return }
            if ListsManager.shared.lists.count < UserManager.shared.currentUserListLimit {
                self.performSegue(withIdentifier: "add", sender: nil)
            } else {
                UIApplication.shared.presentAccountLimitReached(for: .limits)
            }
        }
        addListBarButtonItem?.menu = UIMenu(children: [newSmartList, newCustomList])
        addListBarButtonItem?.target = nil
        addListBarButtonItem?.action = nil
    }

    private func restore() {
        if UserDefaults.standard.bool(forKey: "CustomListsViewController.displayList") == true {
            if let savedList = UserDefaults.standard.object(forKey: "CustomListsViewController.customList") as? Data {
                if let list = try? JSONDecoder().decode(List.self, from: savedList) {
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "list-no-animation", sender: list)
                    UIView.setAnimationsEnabled(true)
                }
            } else {
                if UserDefaults.standard.string(forKey: "CustomListsViewController.standardList") == "recommended" {
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "recommended-no-animation", sender: self)
                    UIView.setAnimationsEnabled(true)
                } else if UserDefaults.standard.string(forKey: "CustomListsViewController.standardList") == "collection" {
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "collection-no-animation", sender: self)
                    UIView.setAnimationsEnabled(true)
                } else if UserDefaults.standard.string(forKey: "CustomListsViewController.standardList") == "watched" {
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "watched-no-animation", sender: self)
                    UIView.setAnimationsEnabled(true)
                } else if UserDefaults.standard.string(forKey: "CustomListsViewController.standardList") == "collaborations" {
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "collaborations-no-animation", sender: self)
                    UIView.setAnimationsEnabled(true)
                } else if UserDefaults.standard.string(forKey: "CustomListsViewController.standardList") == "smart searches", user.isCurrentUser {
                    UserDefaults.standard.removeObject(forKey: "CustomListsViewController.standardList")
                    UserDefaults.standard.removeObject(forKey: "CustomListsViewController.displayList")
                } else if user.isCurrentUser,
                          let identifier = UserDefaults.standard.string(forKey: "CustomListsViewController.standardList"),
                          let category = browseListsCategory(identifier) {
                    openBrowseLists(category, animated: false)
                } else { // watchlist or default behaviour (retro-compatibility)
                    UIView.setAnimationsEnabled(false)
                    performSegue(withIdentifier: "watchlist-no-animation", sender: self)
                    UIView.setAnimationsEnabled(true)
                }
            }
        }
    }

    @objc func refresh(_ sender: Any) {
        if user.isCurrentUser {
            ListsManager.shared.refresh()
        } else {
            fetchCustomLists()
            fetchSmartLists()
        }
    }

    @IBAction func retry(_ sender: Any) {
        showLoading = true
        error = nil
        applySnapshot(animating: true)
        if user.isCurrentUser {
            ListsManager.shared.refresh()
        } else {
            fetchCustomLists()
            fetchSmartLists()
        }
    }

    @IBAction func edit(_ sender: UIBarButtonItem) {
        // Toggle editing mode
        let isEditingNow = !tableView.isEditing
        tableView.setEditing(isEditingNow, animated: true)

        sender.title = isEditingNow ? String(localized: "Done") : String(localized: "Edit")

        applySnapshot(animating: true, reload: true)
    }

    private func applySnapshot(animating: Bool = false, reload: Bool = false) {
        listsSearchResults.additionalLists = lists + smartLists
        var snapshot = NSDiffableDataSourceSnapshot<Section, Wrapper>()

        let contentItems = lists.map { Wrapper.list($0, isLiked: false) }

        if showLoading {
            listsSubtitle = String(localized: "Loading...")
            snapshot.appendSections([.loading])
            snapshot.appendItems([.spacer(100)], toSection: .loading)
        } else if error != nil {
            listsSubtitle = String(localized: "Error")
            snapshot.appendSections([.error])
            snapshot.appendItems([.spacer(101)], toSection: .error)
        } else {
            // Standard section
            if tableView.isEditing == false {
                snapshot.appendSections([.standard])
                let standards: [Wrapper] = [
                    .standard(name: "Watchlist", card: .top, segue: "watchlist"),
                    .standard(name: "Favorites", card: .middle, segue: "recommended"),
                    .standard(name: "Library", card: .middle, segue: "collection"),
                    .standard(name: "Watched", card: .middle, segue: "watched"),
                    .standard(name: "Collaborations", card: .bottom, segue: "collaborations")
                ]
                snapshot.appendItems(standards, toSection: .standard)
                snapshot.appendItems([.spacer(5)], toSection: .standard)
            }

            // Content (custom lists)
            snapshot.appendSections([.content])
            snapshot.appendItems(contentItems, toSection: .content)
            if reload {
                snapshot.reloadItems(contentItems)
            }

            // Smart lists stay visible while editing so they can be edited or deleted.
            if smartLists.isEmpty == false {
                let smartItems = smartLists.map { Wrapper.list($0, isLiked: false) }
                snapshot.appendSections([.smart])
                snapshot.appendItems([.spacer(11), .header(String(localized: "Smart Lists"), String(format: NSLocalizedString("%@ list%@", comment: ""), "\(smartLists.count)", "\(smartLists.count > 1 ? "s" : "")"))], toSection: .smart)
                snapshot.appendItems(smartItems, toSection: .smart)
                if reload {
                    snapshot.reloadItems(smartItems)
                }
            }

            if user.isCurrentUser, tableView.isEditing == false {
                // Liked lists
                snapshot.appendSections([.liked])
                snapshot.appendItems([.spacer(10)], toSection: .liked)
                snapshot.appendItems([Wrapper.header(String(localized: "Lists you Like"), String(format: NSLocalizedString("%@ list%@", comment: ""), "\(likedLists.count)", "\(likedLists.count > 1 ? "s" : "")"))])
                let likedItems = likedLists.map { Wrapper.list($0, isLiked: true) }
                snapshot.appendItems(likedItems, toSection: .liked)
            }
        }

        if !showLoading, error == nil {
            listsSubtitle = user.isCurrentUser
                ? String(format: NSLocalizedString("%@ curated, %@ smart, %@ liked", comment: ""), "\(lists.count)", "\(smartLists.count)", "\(likedLists.count)")
                : (smartLists.isEmpty ? String(format: NSLocalizedString("%@ curated", comment: ""), "\(lists.count)") : String(format: NSLocalizedString("%@ curated, %@ smart", comment: ""), "\(lists.count)", "\(smartLists.count)"))
        }
        navigationItem.subtitle = searchController.isActive ? listsSearchResults.subtitle : listsSubtitle
        DispatchQueue.main.async {
            self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func fetchCustomLists() {
        if SessionManager.shared.isLoggedOut {
            return
        }

        defer {
            DispatchQueue.main.async {
                self.refreshControl?.isEnabled = true
                self.refreshControl?.endRefreshing()
            }
        }

        TraktAPIProvider.fetchAllCustomLists(slug: user.identifiers.slug ?? "me") { [weak self] result in
            guard let self = self else { return }

            switch result {
            case .success(let lists):
                DispatchQueue.main.async {
                    self.lists = lists
                    self.showLoading = false
                    self.error = nil
                    self.applySnapshot(animating: true)
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    print("customLists request failure \(error)")
                    self.error = error
                    self.showLoading = false
                    self.applySnapshot(animating: true)
                }
            }
        }
    }

    /// Only public smart lists are returned for other users.
    private func fetchSmartLists() {
        guard SessionManager.shared.isLoggedOut == false, let user = user else { return }
        TraktAPIProvider.fetchSmartLists(user: user) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.user == user else { return }
                switch result {
                case .success(let smartLists):
                    self.smartLists = smartLists
                    self.applySnapshot(animating: true, reload: true)
                case .failure(let error):
                    print("smartLists request failure \(error)")
                }
            }
        }
    }

    private func openList(_ list: List) {
        if navigationController?.viewControllers.first == self,
           let encoded = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(true, forKey: "CustomListsViewController.displayList")
            UserDefaults.standard.set(encoded, forKey: "CustomListsViewController.customList")
            UserDefaults.standard.removeObject(forKey: "CustomListsViewController.standardList")
        }
        performSegue(withIdentifier: "list", sender: list)
    }

    private func saveStandardList(_ identifier: String) {
        guard navigationController?.viewControllers.first == self else { return }
        UserDefaults.standard.set(true, forKey: "CustomListsViewController.displayList")
        UserDefaults.standard.set(identifier, forKey: "CustomListsViewController.standardList")
        UserDefaults.standard.removeObject(forKey: "CustomListsViewController.customList")
    }

    private func openStandardList(_ identifier: String) {
        saveStandardList(identifier)
        if let category = browseListsCategory(identifier) {
            openBrowseLists(category, animated: true)
        } else {
            performSegue(withIdentifier: identifier, sender: self)
        }
    }

    private func browseListsCategory(_ identifier: String) -> BrowseListsViewController.Category? {
        switch identifier {
        case "browseLists", "browse lists", "trendingLists", "trending lists": return .trending
        case "officialLists", "official lists", "trakt official lists": return .official
        case "popularLists", "popular lists": return .popular
        default: return nil
        }
    }

    private func openBrowseLists(_ category: BrowseListsViewController.Category, animated: Bool) {
        let controller = BrowseListsViewController()
        controller.category = category
        navigationController?.pushViewController(controller, animated: animated)
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if segue.identifier == "edit",
           let listFormViewController = (segue.destination as? UINavigationController)?.viewControllers.first as? ListFormViewController,
           let list = sender as? List {
            listFormViewController.list = list
        }

        if segue.identifier == "user",
           let list = sender as? List,
           let commentsViewController = segue.destination as? CommentsViewController {
            commentsViewController.coordinator = CommentsCoordinator(type: CommentsCoordinator.ListType.user(list.user))
        }

        if segue.identifier == "user",
           let user = sender as? User,
           let commentsViewController = segue.destination as? CommentsViewController {
            commentsViewController.coordinator = CommentsCoordinator(type: CommentsCoordinator.ListType.user(user))
        }

        if let watchlistViewController = segue.destination as? WatchlistViewController {
            watchlistViewController.user = user
        }

        if let userFavoritesViewController = segue.destination as? UserFavoritesViewController {
            userFavoritesViewController.user = user
        }

        if let collectionViewController = segue.destination as? CollectionViewController {
            collectionViewController.user = user
        }

        if let watchedViewController = segue.destination as? WatchedViewController {
            watchedViewController.user = user
        }

        if let collaborationsViewController = segue.destination as? CollaborationsViewController {
            collaborationsViewController.user = user
        }
    }

    @IBSegueAction
    func makeListViewController(coder: NSCoder, sender: Any?) -> ListViewController? {
        guard let list = sender as? List else { return nil }
        return ListViewController(coder: coder,
                                  list: list,
                                  user: user == list.user ? user : nil)
    }
}

extension CustomListsViewController {
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else {
            tableView.deselectRow(at: indexPath, animated: true)
            return
        }

        if tableView.isEditing {
            switch item {
            case .list(let list, let isLiked):
                if isLiked {
                    // Don't allow editing liked lists
                    break
                }
                if list.isSmartList {
                    SmartListBuilderViewController.present(from: self, list: list)
                } else if list.name.localizedCaseInsensitiveContains("[couchmoney.tv]") == false {
                    performSegue(withIdentifier: "edit", sender: list)
                } else {
                    UIApplication.shared.present(SFSafariViewController(url: URL(string: "https://couchmoney.tv/mylists")!))
                }
            default:
                break
            }
        } else {
            switch item {
            case .standard(_, _, let identifier):
                openStandardList(identifier)
            case .list(let list, _):
                openList(list)
            default:
                break
            }
        }
        tableView.deselectRow(at: indexPath, animated: true)
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let snapshot = dataSource.snapshot()
        let sectionType = snapshot.sectionIdentifiers[section]

        if sectionType == .loading {
            return loadingView
        }
        if sectionType == .error {
            return errorView
        }
        if sectionType == .liked || sectionType == .smart {
            return UIView()
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        guard tableView.isEditing else { return .none }
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return .none }
        switch item {
        case .list(_, let isLiked):
            return isLiked ? .none : .delete
        default:
            return .none
        }
    }

    override func tableView(_ tableView: UITableView, targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath, toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        let snapshot = dataSource.snapshot()
        let destSection = snapshot.sectionIdentifiers[proposedDestinationIndexPath.section]

        if destSection != .content {
            // Move into first row of content section
            if let contentSectionIndex = snapshot.indexOfSection(.content) {
                return IndexPath(row: 0, section: contentSectionIndex)
            } else {
                return proposedDestinationIndexPath
            }
        }
        return proposedDestinationIndexPath
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return UITableView.automaticDimension
    }
}

extension CustomListsViewController: UINavigationControllerDelegate {
    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        if navigationController.viewControllers.first == self, navigationController.viewControllers.firstIndex(of: viewController) == 0 {
            UserDefaults.standard.removeObject(forKey: "CustomListsViewController.displayList")
            UserDefaults.standard.removeObject(forKey: "CustomListsViewController.customList")
            UserDefaults.standard.removeObject(forKey: "CustomListsViewController.standardList")
            UserDefaults.standard.synchronize()
        } else {
            // do nothing
        }
    }
}

extension CustomListsViewController: ListTableViewCellDelegate {
    func cell(_ cell: ListTableViewCell, action: ListTableViewCell.Action) {
        guard let list = cell.list else { return }
        if action == .touch {
            openList(list)
        } else if action == .user {
            if let type = list.type, type == "official" {
                let alert = UIAlertController(title: String(localized: "Trakt Official List"),
                                              message: String(localized: "This is an official list created and maintained by Trakt."),
                                              preferredStyle: .alert)
                let okay = UIAlertAction(title: String(localized: "Okay"), style: .default) { [weak self] _ in
                    guard let self = self else { return }

                    self.dismiss(animated: true)
                }
                alert.addAction(okay)
                present(alert, animated: true)
            } else if UserManager.shared.canOpenProfiles() {
                if let user = cell.user {
                    performSegue(withIdentifier: "user", sender: user)
                } else {
                    performSegue(withIdentifier: "user", sender: list)
                }
            }
        }
    }
}

extension CustomListsViewController: UITableViewDropDelegate {
    func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
        for item in session.items where item.itemProvider.canLoadObject(ofClass: NSURL.self) {
            return true
        }
        return false
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        for visibleCell in tableView.visibleCells {
            visibleCell.isSelected = false
        }

        guard let destinationIndexPath = destinationIndexPath else { return UITableViewDropProposal(operation: .cancel) }
        let snapshot = dataSource.snapshot()
        let destSection = snapshot.sectionIdentifiers[destinationIndexPath.section]

        // Items cannot be added to smart lists: Trakt resolves them from their conditions.
        if destSection == .liked || destSection == .smart {
            return UITableViewDropProposal(operation: .cancel)
        }
        if destSection == .standard,
           case .standard(_, _, let identifier) = dataSource.itemIdentifier(for: destinationIndexPath),
           ["watchlist", "recommended", "collection"].contains(identifier) == false {
            return UITableViewDropProposal(operation: .cancel)
        }
        tableView.cellForRow(at: destinationIndexPath)?.isSelected = true
        return UITableViewDropProposal(operation: .copy)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        for visibleCell in tableView.visibleCells {
            visibleCell.isSelected = false
        }

        guard let destinationIndexPath = coordinator.destinationIndexPath else { return }
        let snapshot = dataSource.snapshot()
        let destSection = snapshot.sectionIdentifiers[destinationIndexPath.section]

        switch destSection {
        case .standard:
            if let item = dataSource.itemIdentifier(for: destinationIndexPath) {
                switch item {
                case .standard(let name, _, _):
                    switch name {
                    case "Watchlist":
                        addToWatchlist(models: coordinator.items.compactMap { $0.dragItem.localObject as? MediaModel })
                    case "Favorites":
                        addToRecommendations(models: coordinator.items.compactMap { $0.dragItem.localObject as? MediaModel })
                    case "Library":
                        addToCollection(models: coordinator.items.compactMap { $0.dragItem.localObject as? MediaModel })
                    default:
                        break
                    }
                default:
                    break
                }
            }
        case .content:
            if let item = dataSource.itemIdentifier(for: destinationIndexPath) {
                switch item {
                case .list(let list, _):
                    add(models: coordinator.items.compactMap { $0.dragItem.localObject as? MediaModel }, to: list)
                default:
                    break
                }
            }
        default:
            break
        }
    }

    private func add(models: [MediaModel], to list: List) {
        SwiftMessages.show(message: String(localized: "Adding to List..."), style: .loading)

        if UserDefaults.standard.bool(forKey: "GeneralSettings.addtowatchlistautolistsync") {
            MediaModel.addShowsToWatchlistUndercover(medias: models)
        }

        TraktAPIProvider.provider.request(.addToList(id: list.identifiers.trakt!,
                                                     item: WatchlistedItem(models: models)), callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Add to list successful \(response)")

                    DispatchQueue.main.async {
                        onListChangedTransmitter.broadcast([list])
                        SwiftMessages.show(message: String(format: NSLocalizedString("✅ Added %@ to list", comment: ""), "\(models.count)"))
                    }

                } catch {
                    print("Error adding to recommendations \(error)")
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: "😓 Adding failed"), style: .error(error))
                    }
                }
            case .failure(let error):
                print("Error adding to recommendations \(error)")
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: "😓 Adding failed"), style: .error(error))
                }
            }
        }
    }

    private func addToCollection(models: [MediaModel]) {
        guard !LibrarySyncLock.shared.refusesManualChange() else { return }
        SwiftMessages.show(message: String(localized: "Adding to Library..."), style: .loading)
        TraktAPIProvider.provider.request(TraktAPIService.addToCollection(item: WatchlistedItem(models: models)),
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Library successful \(response)")

                    DispatchQueue.main.async {
                        CollectionManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("📚 Added %@ to Library", comment: ""), "\(models.count)"))
                    }

                } catch {
                    print("Error adding to collection \(error)")
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                print("Error adding to collection \(error)")
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    private func addToRecommendations(models: [MediaModel]) {
        SwiftMessages.show(message: String(localized: "Adding to Favorites..."), style: .loading)
        TraktAPIProvider.provider.request(TraktAPIService.addToRecommendations(item: WatchlistedItem(models: models)),
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Recommendation successful \(response)")

                    DispatchQueue.main.async {
                        UserFavoritesManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("⭐️ Added %@ to Favorites", comment: ""), "\(models.count)"))
                    }

                } catch {
                    print("Error adding to recommendations \(error)")
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                print("Error adding to recommendations \(error)")
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }

    private func addToWatchlist(models: [MediaModel]) {
        SwiftMessages.show(message: String(localized: "Adding to Watchlist..."), style: .loading)
        TraktAPIProvider.provider.request(TraktAPIService.addToWatchlist(item: WatchlistedItem(models: models)),
                                          callbackQueue: DispatchQueue.global(qos: .userInitiated)) { result in
            switch result {
            case .success(let moyaResponse):
                do {
                    let response = try moyaResponse.filterSuccessfulStatusCodes()

                    print("Add to watchlist successful \(response)")

                    DispatchQueue.main.async {
                        WatchlistManager.shared.refresh()
                        SwiftMessages.show(message: String(format: NSLocalizedString("🕒 Added %@ to Watchlist", comment: ""), "\(models.count)"))
                    }

                } catch {
                    print("Error adding to watchlist \(error)")
                    DispatchQueue.main.async {
                        SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                    }
                }
            case .failure(let error):
                print("Error adding to watchlist \(error)")
                DispatchQueue.main.async {
                    SwiftMessages.show(message: String(localized: " 😓 An error occurred"), style: .error(error))
                }
            }
        }
    }
}

extension CustomListsViewController: UISearchControllerDelegate {
    func willPresentSearchController(_ searchController: UISearchController) {
        navigationItem.title = String(localized: "Lists")
        navigationItem.setRightBarButtonItems(nil, animated: false)
        listsSearchResults.loadViewIfNeeded()
        navigationItem.subtitle = listsSearchResults.subtitle
    }

    func willDismissSearchController(_ searchController: UISearchController) {
        navigationItem.title = user.isCurrentUser ? String(localized: "Your Lists") : String(format: NSLocalizedString("%@'s Lists", comment: ""), "\(user.username)")
        navigationItem.setRightBarButtonItems(listBarButtonItems, animated: false)
        navigationItem.subtitle = listsSubtitle
    }
}
