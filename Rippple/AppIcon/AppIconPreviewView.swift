//
//  AppIconPreviewView.swift
//  Rippple
//
//  Created by Kevin Cador on 07/07/2023.
//  Copyright © Trakt. All rights reserved.
//

import SwiftUI

enum AppIconIdentifier: String, Hashable, CaseIterable {
    case original
    case red
    case orange
    case yellow
    case green
    case mint
    case teal
    case cyan
    case blue
    case indigo
    case purple
    case pink
    case brown
    case pride
    case prism
    case monochrome
    case graphite
    case shadow
    case ghost
    case unity
    case peace

    var name: String {
        switch self {
        case .original:
            return "Rippple"
        case .red:
            return String(localized: "Red")
        case .orange:
            return String(localized: "Orange")
        case .yellow:
            return String(localized: "Yellow")
        case .green:
            return String(localized: "Green")
        case .mint:
            return String(localized: "Mint")
        case .teal:
            return String(localized: "Teal")
        case .cyan:
            return String(localized: "Cyan")
        case .blue:
            return String(localized: "Blue")
        case .indigo:
            return String(localized: "Indigo")
        case .purple:
            return String(localized: "Purple")
        case .pink:
            return String(localized: "Pink")
        case .brown:
            return String(localized: "Brown")
        case .pride:
            return String(localized: "Pride")
        case .prism:
            return String(localized: "Prism")
        case .monochrome:
            return String(localized: "Monochrome")
        case .graphite:
            return String(localized: "Graphite")
        case .shadow:
            return String(localized: "Shadow")
        case .ghost:
            return String(localized: "Ghost")
        case .unity:
            return String(localized: "Unity")
        case .peace:
            return String(localized: "Peace")
        }
    }

    var alternateIconName: String? {
        return self == .original ? nil : rawValue
    }

    fileprivate func previewAssetName(for appearance: AppIconPreviewAppearance) -> String {
        if appearance == .clear {
            switch self {
            case .red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink, .brown:
                return AppIconIdentifier.original.previewAssetName(for: appearance)
            case .graphite:
                return AppIconIdentifier.monochrome.previewAssetName(for: appearance)
            case .ghost:
                return AppIconIdentifier.shadow.previewAssetName(for: appearance)
            default:
                break
            }
        }

        return "app_icon_preview_\(rawValue)_\(appearance.rawValue)"
    }
}

enum AppIconPreviewAppearance: String, CaseIterable, Identifiable {
    case `default`
    case dark
    case clear

    var id: AppIconPreviewAppearance {
        return self
    }

    var name: String {
        switch self {
        case .default:
            return String(localized: "Default")
        case .dark:
            return String(localized: "Dark")
        case .clear:
            return String(localized: "Clear")
        }
    }
}

struct AppIconPreviewView: View {
    let appIconIdentifier: AppIconIdentifier
    let appearance: AppIconPreviewAppearance

    var body: some View {
        Image(appIconIdentifier.previewAssetName(for: appearance))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .accessibilityHidden(true)
    }
}

#Preview {
    HStack {
        ForEach(AppIconPreviewAppearance.allCases) { appearance in
            AppIconPreviewView(appIconIdentifier: .unity,
                               appearance: appearance)
                .frame(width: 100, height: 100)
        }
    }
    .padding()
}
