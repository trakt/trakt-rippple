//
//  GenresBrowseTableViewCell.swift
//  Rippple
//
//  Created by Kevin Cador on 04/07/2023.
//  Copyright © Trakt. All rights reserved.
//

import LRUCache
import UIKit

class GenresBrowseTableViewCell: TintedCanvasTableViewCell {
    private struct CacheEntry {
        let items: [Genre]
        let expirationDate: Date
    }

    private static let cacheLifetime: TimeInterval = 2 * 60
    private static let cache = LRUCache<String, CacheEntry>(countLimit: 3)

    @IBOutlet var collectionView: UICollectionView!

    weak var presentingViewController: UIViewController?

    private var items = [Genre]() {
        didSet {
            collectionView.reloadData()
        }
    }

    var service: TraktAPIService? {
        didSet {
            let service = service ?? .movieGenres
            let cacheKey = service.path
            if let entry = Self.cache.value(forKey: cacheKey) {
                if entry.expirationDate > Date() {
                    items = entry.items
                    return
                }
                Self.cache.removeValue(forKey: cacheKey)
            }

            TraktAPIProvider.provider.request(service, callbackQueue: .global(qos: .userInitiated)) { [weak self] result in
                guard let self = self else { return }

                switch result {
                case .success(let moyaResponse):
                    do {
                        let response = try moyaResponse.filterSuccessfulStatusCodes()

                        let genres = try response.map([Genre].self, using: TraktAPIProvider.decoder).filter { $0.slug != "none" }
                        let entry = CacheEntry(items: genres,
                                               expirationDate: Date().addingTimeInterval(Self.cacheLifetime))
                        Self.cache.setValue(entry, forKey: cacheKey, cost: genres.count)

                        DispatchQueue.main.async {
                            self.items = genres
                        }
                    } catch {
                        print("Error Fetching Genres \(error)")
                    }
                case .failure(let error):
                    print("Error Fetching Genres \(error)")
                }
            }
        }
    }

    static func removeAllCachedItems() {
        cache.removeAll()
    }

    override func awakeFromNib() {
        super.awakeFromNib()

        collectionView.backgroundColor = .ripppleViewBackground
        collectionView.allowsFocus = false
        collectionView.delegate = self

        collectionView.register(UINib(nibName: "GenreBrowseCollectionViewCell", bundle: nil), forCellWithReuseIdentifier: "cell")
    }
}

extension GenresBrowseTableViewCell: UICollectionViewDataSource, UICollectionViewDelegate {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath) as! GenreBrowseCollectionViewCell

        cell.label?.text = items[indexPath.row].name.localizedMediaMetadata
        cell.emoji?.text = items[indexPath.row].emoji

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let presentingViewController = presentingViewController else {
            return
        }

        let filter: SavedFilter
        if service?.path.localizedStandardContains("shows") ?? false {
            filter = items[indexPath.row].showsSavedFilter
        } else {
            filter = items[indexPath.row].moviesSavedFilter
        }

        if let browseViewController = presentingViewController as? BrowseViewController {
            browseViewController.showBrowse(with: filter)
        } else {
            presentingViewController.performSegue(withIdentifier: "browse", sender: filter)
        }
    }
}

extension Genre {
    var moviesSavedFilter: SavedFilter {
        return SavedFilter(section: "movies", name: "\(name)", path: "/movies/trending", query: "genres=\(slug)", limit: 100)
    }

    var showsSavedFilter: SavedFilter {
        return SavedFilter(section: "shows", name: "\(name)", path: "/shows/trending", query: "genres=\(slug)", limit: 100)
    }

    var emoji: String {
        switch slug {
        case "action": return "💥"
        case "adventure": return "⚔️"
        case "animation": return "🐰"
        case "anime": return "🍱"
        case "comedy": return "😂"
        case "crime": return "🔎"
        case "disaster": return "🌪️"
        case "documentary": return "🗂️"
        case "donghua": return "🐉"
        case "drama": return "🎭"
        case "eastern": return "🏯"
        case "family": return "👨‍👩‍👧‍👦"
        case "fan-film": return "📹"
        case "fantasy": return "🧚"
        case "film-noir": return "🌃"
        case "history": return "🏛️"
        case "holiday": return "🎄"
        case "horror": return "🧟‍♂️"
        case "indie": return "🎥"
        case "music": return "🎵"
        case "musical": return "🎶"
        case "mystery": return "🕵️‍♂️"
        case "none": return "❌"
        case "road": return "🛣️"
        case "romance": return "❤️"
        case "science-fiction": return "🚀"
        case "short": return "🎞️"
        case "sports": return "⚽"
        case "sporting-event": return "🏆"
        case "suspense": return "😱"
        case "thriller": return "🩸"
        case "tv-movie": return "📺"
        case "war": return "🫡"
        case "western": return "🌵"
        case "superhero": return "🦸‍♂️"
        case "biography": return "✍️"
        case "children": return "🛝"
        case "game-show": return "🎯"
        case "mini-series": return "1️⃣"
        case "news": return "📰"
        case "reality": return "💊"
        case "soap": return "🧼"
        case "talk-show": return "🎙️"
        case "home-and-garden": return "🏡"
        case "special-interest": return "🧐"
        default: return ""
        }
    }
}
