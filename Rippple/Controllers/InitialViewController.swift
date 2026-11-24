//
//  InitialViewController.swift
//  Rippple
//
//  Created by Kevin Cador on 02/12/2017.
//  Copyright © Trakt. All rights reserved.
//

import NVActivityIndicatorView
import Receiver
import UIKit

final class InitialViewController: UIViewController {
    @IBOutlet var loadingAnimationContainer: NVActivityIndicatorView!

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        AppManager.shared.setup()
        loadingAnimationContainer.tintColor = UIColor(asset: .globalTint)
        loadingAnimationContainer.startAnimating()
    }

    private var disposable: Disposable?

    deinit {
        disposable?.dispose()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        #if DEBUG
        // The session tests start from this screen: the login page would talk to Trakt before they are ready.
        if KeychainStore.usesTestStore { return }
        #endif

        if SessionManager.shared.isLoggedIn {
            guard UserManager.shared.currentUser == nil else {
                UIApplication.shared.switchToMainApp()
                return
            }

            disposable = onSettingsChangedReceiver.listen { _ in
                guard UserManager.shared.currentUser != nil else { return }
                DispatchQueue.main.async {
                    UIApplication.shared.switchToMainApp()
                }
            }
        } else {
            UIApplication.shared.switchToLogin()
        }
    }
}
