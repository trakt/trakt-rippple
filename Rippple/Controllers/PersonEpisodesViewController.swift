//
//  PersonEpisodesViewController.swift
//  Rippple
//
//  Created by Damilola Dami on 02/01/2027.
//  Copyright © Trakt. All rights reserved.
//

import Receiver
import UIKit

/// The episodes of a show a person acts in, grouped by season.
final class PersonEpisodesViewController: UITableViewController {
    private let person: Person
    private let show: Show

    private let disposeBag = DisposeBag()

    /// Episodes by season, in airing order. Nil until they're loaded.
    private var seasons: [[Episode]]? {
        didSet {
            updateState()
        }
    }

    private var error: Error? {
        didSet {
            updateState()
        }
    }

    private var progress: ShowProgress? {
        didSet {
            if progress != oldValue {
                tableView.reloadData()
            }
        }
    }

    init(person: Person, show: Show) {
        self.person = person
        self.show = show

        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.style = .browser
        navigationItem.largeTitleDisplayMode = .never
        title = show.title

        tableView.backgroundColor = .ripppleViewBackground
        tableView.allowsFocus = false
        tableView.separatorStyle = .none
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
        tableView.register(UINib(nibName: "ActivityHeaderTableViewCell", bundle: nil), forCellReuseIdentifier: "header")
        tableView.register(UINib(nibName: "EpisodeShowTableViewCell", bundle: nil), forCellReuseIdentifier: "episode")
        tableView.register(UINib(nibName: "LoadingIndicatorTableViewCell", bundle: nil), forCellReuseIdentifier: "loading")

        // Progress is computed and broadcast from background queues
        onProgressCacheChangedReceiver.listen { [weak self] progress in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if progress.show == self.show {
                    self.progress = progress.showProgress
                }
            }
        }.disposed(by: disposeBag)

        episodeListTitlesReceiver.listen { [weak self] _ in
            guard let self = self else { return }
            self.tableView.reloadData()
        }.disposed(by: disposeBag)

        show.mediaModel.progress { [weak self] progress in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.progress = progress
            }
        }

        fetch()
    }

    private func fetch() {
        seasons = nil
        error = nil

        guard let personId = person.ids.trakt, let showId = show.identifiers.trakt else {
            seasons = []
            return
        }

        Task { @MainActor [weak self] in
            do {
                let credits = try await TraktAPIProvider.fetchAllPersonShowEpisodes(personId: personId, showId: showId, extended: .full)
                // Episodes they only worked on as crew have no characters
                let episodes = credits.filter { !$0.characters.isEmpty }.map { $0.episode }
                guard let self = self else { return }
                self.seasons = Dictionary(grouping: episodes) { $0.season }
                    .sorted { $0.key < $1.key }
                    .map { $0.value.sorted { $0.number < $1.number } }
            } catch {
                guard let self = self else { return }
                self.error = error
            }
        }
    }

    private func updateState() {
        var configuration: UIContentUnavailableConfiguration?

        if let error = error {
            navigationItem.subtitle = "Error!"

            var button = UIButton.Configuration.plain()
            button.title = "Try Again"
            button.baseForegroundColor = UIColor(asset: .globalTint)

            configuration = .empty()
            configuration?.image = UIImage(systemName: "exclamationmark.triangle")
            configuration?.text = "Couldn’t Load Episodes"
            configuration?.secondaryText = error.localizedDescription
            configuration?.button = button
            configuration?.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let self = self else { return }
                self.fetch()
            }
        } else if let seasons = seasons {
            navigationItem.subtitle = "Episodes with \(person.name)"

            if seasons.isEmpty {
                configuration = .empty()
                configuration?.image = UIImage(systemName: "list.and.film")
                configuration?.text = "No Episodes"
                configuration?.secondaryText = "Trakt doesn’t list the episodes \(person.name) appears in. Specials aren’t included."
            }
        } else {
            navigationItem.subtitle = "Loading..."
        }

        contentUnavailableConfiguration = configuration
        tableView.reloadData()
    }

    private func episode(at indexPath: IndexPath) -> Episode? {
        guard let seasons = seasons, seasons.indices.contains(indexPath.section) else { return nil }
        let episodes = seasons[indexPath.section]
        // The first row is the season's header
        guard episodes.indices.contains(indexPath.row - 1) else { return nil }
        return episodes[indexPath.row - 1]
    }

    private func progress(for episode: Episode) -> EpisodeProgress? {
        return progress?.seasons.first { $0.number == episode.season }?.episodes.first { $0.number == episode.number }
    }
}

extension PersonEpisodesViewController {
    override func numberOfSections(in tableView: UITableView) -> Int {
        if error != nil { return 0 }
        return seasons?.count ?? 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let seasons = seasons else { return 1 }
        return seasons[section].count + 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let seasons = seasons else {
            return tableView.dequeueReusableCell(withIdentifier: "loading", for: indexPath)
        }

        let episodes = seasons[indexPath.section]

        guard let episode = episode(at: indexPath) else {
            let cell = tableView.dequeueReusableCell(withIdentifier: "header", for: indexPath) as! ActivityHeaderTableViewCell
            cell.title.text = "Season \(episodes[0].season)"
            cell.subtitle?.text = episodes.count == 1 ? "1 episode" : "\(episodes.count) episodes"
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "episode", for: indexPath) as! EpisodeShowTableViewCell
        cell.resetDate = progress?.resetAt // needs to be set before other properties
        cell.media = episode.mediaModel(given: show)
        cell.progress = progress(for: episode)
        cell.additionalInfo.isHidden = progress?.nextEpisodeToWatch != episode
        if episodes.count == 1 {
            cell.card.cardType = .alone
        } else if indexPath.row == 1 {
            cell.card.cardType = .top
        } else {
            cell.card.cardType = indexPath.row == episodes.count ? .bottom : .middle
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        guard let episode = episode(at: indexPath) else { return }
        guard let mediaViewController = UIStoryboard(name: "Main", bundle: nil).instantiateViewController(identifier: "MediaViewController") as? MediaViewController else { return }
        mediaViewController.media = episode.mediaModel(given: show)
        navigationController?.show(mediaViewController, sender: self)
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        return episode(at: indexPath)?.mediaModel(given: show).trailingSwipeActions(for: self)
    }
}
