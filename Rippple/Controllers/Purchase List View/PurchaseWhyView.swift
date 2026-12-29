//
//  PurchaseWhyView.swift
//  Rippple
//
//  Created by Kevin Cador on 10/01/2025.
//  Copyright © Trakt. All rights reserved.
//

import SwiftUI

/// What Trakt VIP unlocks in Rippple, declared from most to least valuable and sorted like https://app.trakt.tv/vip.
enum VIPBenefit: CaseIterable {
    case stats
    case limits
    case smartLists
    case info
    case toWatch
    case shelf
    case rewatching
    case relatedTitles
    case support

    /// The benefit that matches why the paywall opened comes first, then the rest by value.
    static func ordered(leading benefit: VIPBenefit?) -> [VIPBenefit] {
        guard let benefit = benefit else { return allCases }
        return [benefit] + allCases.filter { $0 != benefit }
    }

    var imageName: String {
        switch self {
        case .stats: return "chart.pie"
        case .smartLists: return "sparkles"
        case .info: return "lightbulb"
        case .toWatch: return "checklist"
        case .limits: return "square.stack.3d.up"
        case .shelf: return "sparkles.rectangle.stack"
        case .rewatching: return "backward.circle"
        case .relatedTitles: return "rectangle.on.rectangle.angled"
        case .support: return "heart"
        }
    }

    var title: String {
        switch self {
        case .stats: return String(localized: "Advanced Stats")
        case .smartLists: return String(localized: "More Smart Lists")
        case .info: return String(localized: "More Info")
        case .toWatch: return String(localized: "Your To Watch")
        case .limits: return String(localized: "Higher Limits")
        case .shelf: return String(localized: "Your Shelf")
        case .rewatching: return String(localized: "Smarter Rewatching")
        case .relatedTitles: return String(localized: "More Related Titles")
        case .support: return String(localized: "Support Trakt & Rippple")
        }
    }

    var description: String {
        switch self {
        case .stats:
            return String(localized: "Relive what you watched with Month in Review, Year in Review, and all-time stats.")
        case .smartLists:
            return String(localized: "Describe what you want to watch and keep more Smart Lists that update themselves.")
        case .info:
            return String(localized: "Learn more about the shows and movies you love, starting with trivia.")
        case .toWatch:
            return String(localized: "Pin, group, sort, and filter To Watch to plan what you'll watch next.")
        case .limits:
            return String(localized: "Keep more in your lists and track without worrying about limits.")
        case .shelf:
            return String(localized: "Arrange your Shelf and add your own rails to browse your way.")
        case .rewatching:
            return String(localized: "Start and stop rewatches so your progress and history stay accurate.")
        case .relatedTitles:
            return String(localized: "See more shows and movies like the ones you're exploring.")
        case .support:
            return String(localized: "Help keep independent media tracking going.")
        }
    }

    /// Markdown header for a paywall opened by this benefit; the bold part takes the tint color.
    var headline: String {
        switch self {
        case .stats: return String(localized: "Relive everything you watched with **Trakt VIP**.")
        case .smartLists: return String(localized: "Keep more Smart Lists with **Trakt VIP**.")
        case .info: return String(localized: "Know more about what you watch with **Trakt VIP**.")
        case .toWatch: return String(localized: "Make To Watch yours with **Trakt VIP**.")
        case .limits: return String(localized: "Track and save more with **Trakt VIP**.")
        case .shelf: return String(localized: "Build your own Shelf with **Trakt VIP**.")
        case .rewatching: return String(localized: "Track every rewatch with **Trakt VIP**.")
        case .relatedTitles: return String(localized: "Find more like this with **Trakt VIP**.")
        case .support: return String(localized: "Support Trakt and Rippple with **Trakt VIP**.")
        }
    }
}

struct PurchaseWhyView: View {
    /// Why the paywall opened. `nil` when the person came to browse VIP rather than hitting a gate.
    let benefit: VIPBenefit?

    private var otherBenefits: [VIPBenefit] {
        VIPBenefit.ordered(leading: benefit).filter { $0 != benefit }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let benefit = benefit {
                FeaturedBenefitView(benefit: benefit)
                Text("Also with VIP")
                    .font(.title3)
                    .bold()
                    .padding(.bottom, -10)
            }

            VStack(spacing: 24) {
                ForEach(otherBenefits, id: \.self) { benefit in
                    FeatureItemView(imageName: benefit.imageName,
                                    title: benefit.title,
                                    description: benefit.description)
                }
            }

            ReviewsView()
        }.padding([.leading, .trailing], 30)
    }
}

private struct FeaturedBenefitView: View {
    let benefit: VIPBenefit

    var body: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: benefit.imageName)
                .font(.title)
                .foregroundStyle(Color(uiColor: .ripppleTintContrastingLabel))
                .frame(width: 52, height: 52)
                .background(Color(UIColor(asset: .globalTint)), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(benefit.title)
                    .font(.title3)
                    .bold()
                Text(benefit.description)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(Color(uiColor: .ripppleCardBackground), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color(uiColor: .ripppleCardBorder), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ReviewsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Loved by people who track")
                .font(.title3)
                .bold()
            ReviewItemView(title: "One of the best Movie & TV trackers!",
                           rating: 5,
                           name: "Hulk",
                           review: "If you use Trakt, you owe it to yourself to try this app. It is easy to use, has a beautiful Interface, and provides everything you need and more to keep track & discover new things to watch. Absolutely love this app, and it keeps getting better!",
                           country: "United States")

            ReviewItemView(title: "This is the one",
                           rating: 5,
                           name: "Tic0uk",
                           review: "Fab app, does everything I need and more. It’s a really slick interface… the whole app feels made by someone who just ‘gets it’ and understands what their customers would want. Highly recommended.",
                           country: "United Kingdom")

            ReviewItemView(title: "Great TV Time replacement",
                           rating: 5,
                           name: "Holodoctor1",
                           review: "I’m impressed with all of the features and customization, which made it a no brainer. No other app even comes close. Very pleased with Rippple!",
                           country: "United States")

            ReviewItemView(title: "Absolute Perfection In My Eyes",
                           rating: 5,
                           name: "Whoseveret",
                           review: "This app basically rectifies almost every single gripe I had with the Trakt app… I strongly believe that every single one of Trakt’s users should be downloading this client.",
                           country: "United States")

            ReviewItemView(title: "Same great app as before with more features",
                           rating: 5,
                           name: "anjp6219",
                           review: "Still one of my favorite iOS Trakt clients! The Shelf is my number one feature, it’s customizable to include all lists and sections of your account in one place.",
                           country: "United States")
        }
    }
}

private extension UIColor {
    /// Same border the app's cards use.
    static let ripppleCardBorder = UIColor { traits in
        let separator = UIColor(asset: .separator)
        if traits.ripppleTintedAppearance || traits.userInterfaceStyle == .dark {
            return separator.withAlphaComponent(0.5)
        }
        return separator.lighter(amount: 0.15)
    }
}

struct FeatureItemView: View {
    var imageName: String
    var title: String
    var description: String

    var body: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: imageName)
                .foregroundStyle(Color(UIColor(asset: .globalTint)))
                .font(.title3)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(title)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.accessibilityElement(children: .combine)
    }
}

struct ReviewItemView: View {
    var title: String
    var rating: Int
    var name: String
    var review: String
    var country: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.headline)
            HStack(spacing: 2) {
                ForEach(0..<5) { index in
                    Image(systemName: index < rating ? "star.fill" : "star")
                        .resizable()
                        .frame(width: 14, height: 14)
                        .foregroundColor(.orange)
                }
            }.accessibilityElement()
                .accessibilityLabel("\(rating) out of 5 stars")
            Text(review)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("by **\(name)** from **\(country)**")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .ripppleCardBackground))
        .cornerRadius(15)
        .overlay {
            RoundedRectangle(cornerRadius: 15)
                .stroke(Color(uiColor: .ripppleCardBorder), lineWidth: 1)
        }
    }
}

#Preview("From a gate") {
    ScrollView {
        PurchaseWhyView(benefit: .info)
    }
}

#Preview("Browsing VIP") {
    ScrollView {
        PurchaseWhyView(benefit: nil)
    }
}
