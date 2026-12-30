import Foundation
import LRUCache
import Moya
import Receiver

enum ContentLanguage {
    static let choices = ["", "en", "zh-CN", "zh-TW", "zh-HK", "ja-JP", "ko-KR", "fr-FR", "fr-CA", "de-DE", "es-ES", "es-MX", "it-IT", "pt-BR", "pt-PT", "nl-NL", "ru-RU", "uk-UA", "pl-PL", "tr-TR", "ar-SA", "hi-IN", "th-TH", "vi-VN", "id-ID", "sv-SE"]
    static let (transmitter, receiver) = Receiver<String>.make(with: .hot)

    static var selection: String {
        get { UserDefaults.standard.string(forKey: "GeneralSettings.contentLanguage") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "GeneralSettings.contentLanguage")
            transmitter.broadcast(newValue)
        }
    }

    static func name(_ code: String) -> String {
        code.isEmpty ? String(localized: "System Default") : Locale.current.localizedString(forIdentifier: code) ?? code
    }

    static var locale: Locale {
        let selected = selection
        return Locale(identifier: selected.isEmpty ? Locale.preferredLanguages.first ?? "en" : selected)
    }
}

extension Translation {
    static func preferred(in translations: [Translation], locale: Locale) -> Translation {
        let language = locale.language.languageCode?.identifier
        let region = locale.region?.identifier.lowercased()
        let matching = translations.filter { $0.language?.lowercased() == language }
        let ordered = matching.filter { $0.country?.lowercased() == region } + matching.filter { $0.country?.lowercased() != region }

        func field(_ key: KeyPath<Translation, String?>) -> String? {
            ordered.compactMap { $0[keyPath: key] }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }

        return Translation(title: field(\.title), overview: field(\.overview), tagline: field(\.tagline), language: language, country: region)
    }
}

private enum TranslationTarget: Hashable {
    case movie(Int64)
    case show(Int64)
    case season(Int64, Int)
    case episode(Int64, Int, Int)

    var service: TraktAPIService {
        switch self {
        case .movie(let id): return .movieTranslations(id: String(id))
        case .show(let id): return .showTranslations(id: String(id))
        case .season(let id, let season): return .seasonTranslations(id: String(id), season: season)
        case .episode(let id, let season, let number): return .episodeTranslations(id: String(id), season: season, episode: number)
        }
    }
}

/// The endpoints return every locale. Share that response across languages and visible cells.
private final class TranslationStore {
    static let shared = TranslationStore()

    private struct Entry {
        let translations: [Translation]
        let date = Date()
    }

    private let cache = LRUCache<TranslationTarget, Entry>(countLimit: 500)
    private var pending = [TranslationTarget: [([Translation]) -> Void]]()
    private var queue = [TranslationTarget]()
    private var active = 0

    func cached(_ target: TranslationTarget) -> [Translation]? {
        guard let entry = cache.value(forKey: target), Date().timeIntervalSince(entry.date) < 86400 else { return nil }
        return entry.translations
    }

    func load(_ target: TranslationTarget, refresh: @escaping ([Translation]) -> Void) -> [Translation]? {
        if let translations = cached(target) { return translations }
        if pending[target] == nil {
            queue.append(target)
        }
        pending[target, default: []].append(refresh)
        startNext()
        return nil
    }

    private func startNext() {
        while active < 4, let target = queue.popLast() {
            active += 1
            TraktAPIProvider.provider.request(target.service, callbackQueue: .global(qos: .utility)) { result in
                let translations = try? result.get().filterSuccessfulStatusCodes().map([Translation].self, using: TraktAPIProvider.decoder)
                DispatchQueue.main.async {
                    self.active -= 1
                    let callbacks = self.pending.removeValue(forKey: target)
                    if let translations = translations {
                        self.cache.setValue(Entry(translations: translations), forKey: target)
                        callbacks?.forEach { $0(translations) }
                    }
                    self.startNext()
                }
            }
        }
    }
}

final class MediaTranslations {
    private let disposeBag = DisposeBag()
    private var media: MediaModel?
    private var refresh: (() -> Void)?
    private var primary: Translation?
    private var child: Translation?

    init() {
        ContentLanguage.receiver.listen { [weak self] _ in
            self?.resolve()
            self?.refresh?()
        }.disposed(by: disposeBag)
    }

    func bind(_ media: MediaModel?, refresh: @escaping () -> Void) {
        self.media = media
        self.refresh = refresh
        resolve()
    }

    private func resolve() {
        primary = nil
        child = nil
        let locale = ContentLanguage.locale
        if locale.language.languageCode == .english { return }

        func translation(_ target: TranslationTarget, child: Bool = false) -> Translation? {
            let requested = media
            let values = TranslationStore.shared.load(target) { [weak self] translations in
                guard let self = self, self.media == requested, ContentLanguage.locale == locale else { return }
                let result = Translation.preferred(in: translations, locale: locale)
                if child {
                    self.child = result
                } else {
                    self.primary = result
                }
                self.refresh?()
            }
            return values.map { Translation.preferred(in: $0, locale: locale) }
        }

        if let id = media?.movie?.identifiers.trakt {
            primary = translation(.movie(id))
        } else if let id = media?.show?.identifiers.trakt {
            primary = translation(.show(id))
            if let season = media?.season {
                child = translation(.season(id, season.number), child: true)
            } else if let episode = media?.episode {
                child = translation(.episode(id, episode.season, episode.number), child: true)
            }
        }
    }

    static func cachedTitle(for media: MediaModel) -> String? {
        let locale = ContentLanguage.locale
        if locale.language.languageCode == .english { return nil }
        let target = media.movie?.identifiers.trakt.map(TranslationTarget.movie) ?? media.show?.identifiers.trakt.map(TranslationTarget.show)
        guard let target = target, let values = TranslationStore.shared.cached(target) else { return nil }
        return Translation.preferred(in: values, locale: locale).title
    }

    var title: String? {
        primary?.title
    }

    var episodeTitle: String? {
        child?.title
    }

    var seasonTitle: String? {
        child?.title
    }

    var overview: String? {
        media?.episode != nil || media?.season != nil ? child?.overview : primary?.overview
    }

    var tagline: String? {
        primary?.tagline
    }
}

extension String {
    var localizedMediaMetadata: String {
        NSLocalizedString("metadata." + lowercased(), value: self, comment: "")
    }
}
