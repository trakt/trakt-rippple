//
//  ProductManager.swift
//  Rippple
//
//  Created by Kevin Cador on 26/12/2017.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
import Receiver
import StoreKit

final class ProductManager {
    enum State {
        case loading
        case error
        case content
    }

    private init() {}

    static let shared = ProductManager()

    let (onProductChangedTransmitter, onProductChangedReceiver) = Receiver<State>.make(with: .warm(upTo: 1))

    var loading = false {
        didSet {
            if loading {
                onProductChangedTransmitter.broadcast(.loading)
            }
        }
    }

    var error: Error? {
        didSet {
            if error != nil {
                onProductChangedTransmitter.broadcast(.error)
            }
        }
    }

    var isEligibleForFreeTrial = false

    func reloadProducts() {
        products = nil
        error = nil
        loading = true
        isEligibleForFreeTrial = false

        Task {
            await retrieveProductsInfo()
        }
    }

    private var products: [Product]? {
        didSet {
            if products != nil {
                onProductChangedTransmitter.broadcast(.content)
            }
        }
    }

    var monthlySubscription: Product? {
        guard let products = products else { return nil }
        for product in products where product.id == "tv.trakt.rippple.vip.1m" {
            return product
        }
        return nil
    }

    var monthlyPrice: String {
        guard let product = monthlySubscription else { return "" }
        return String(format: NSLocalizedString("%@ a month", comment: ""), "\(product.displayPrice)")
    }

    var freeTrial: String? {
        guard let product = monthlySubscription else { return nil }
        if let introductoryOffer = product.subscription?.introductoryOffer {
            switch introductoryOffer.period.unit {
            case .day:
                if introductoryOffer.period.value <= 1 {
                    return String(format: NSLocalizedString("%@ day", comment: ""), "\(introductoryOffer.period.value)")
                } else {
                    return String(format: NSLocalizedString("%@ days", comment: ""), "\(introductoryOffer.period.value)")
                }
            case .week:
                if introductoryOffer.period.value <= 1 {
                    return String(format: NSLocalizedString("%@ week", comment: ""), "\(introductoryOffer.period.value)")
                } else {
                    return String(format: NSLocalizedString("%@ weeks", comment: ""), "\(introductoryOffer.period.value)")
                }
            case .month:
                if introductoryOffer.period.value <= 1 {
                    return String(format: NSLocalizedString("%@ month", comment: ""), "\(introductoryOffer.period.value)")
                } else {
                    return String(format: NSLocalizedString("%@ months", comment: ""), "\(introductoryOffer.period.value)")
                }
            case .year:
                if introductoryOffer.period.value <= 1 {
                    return String(format: NSLocalizedString("%@ year", comment: ""), "\(introductoryOffer.period.value)")
                } else {
                    return String(format: NSLocalizedString("%@ years", comment: ""), "\(introductoryOffer.period.value)")
                }
            @unknown default:
                return String(localized: "Some time")
            }
        }
        return nil
    }

    @MainActor
    private func retrieveProductsInfo() async {
        do {
            products = try await Product.products(for: ["tv.trakt.rippple.vip.1m"])
            error = nil
            loading = false
            Task {
                self.isEligibleForFreeTrial = await monthlySubscription?.subscription?.isEligibleForIntroOffer ?? false
            }
        } catch {
            print("Purchase Manager Error: \(error)")
            self.error = error
            loading = false
            isEligibleForFreeTrial = false
        }
    }
}
