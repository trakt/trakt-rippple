import Receiver
import SwiftUI

final class LibrarySyncOwnerStore: ObservableObject {
    @Published private(set) var otherOwner = LibrarySyncLock.shared.otherOwner
    private let disposeBag = DisposeBag()

    init() {
        onLibrarySyncOwnerChangedReceiver.listen { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.otherOwner = LibrarySyncLock.shared.otherOwner
            }
        }.disposed(by: disposeBag)
    }
}

/// What a device shows about the Mac that syncs the Library.
struct LibrarySyncOwnerSection: View {
    let owner: LibrarySyncLock.Owner

    @State private var isConfirmingTurnOff = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text("Running on \(owner.deviceName)")
                Text(lastSync).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Turn Off Library Sync", role: .destructive) { isConfirmingTurnOff = true }
        } footer: {
            Text(owner.removesItems
                ? "Add and Remove is on: whatever is not in the folders scanned on that Mac is removed from your Trakt Library, so Add to Library and Remove from Library are turned off in Rippple on all your devices."
                : "Add Only is on: nothing is removed from your Trakt Library. An item you remove comes back while its file is in a scanned folder.")
        }
        .alert(String(format: NSLocalizedString("Turn off Library Sync on %@?", comment: ""), "\(owner.deviceName)"), isPresented: $isConfirmingTurnOff) {
            Button("Turn Off", role: .destructive) {
                LibrarySyncLock.shared.turnOff()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(owner.deviceName) stops scanning the next time Rippple is open there. Nothing is removed from your Trakt Library.")
        }
    }

    private var lastSync: String {
        guard let lastSync = owner.lastSync else { return String(localized: "Not scanned yet") }
        let ago = Date().timeIntervalSince(lastSync) < 60 ? "just now" : lastSync.formatted(.relative(presentation: .numeric))
        return String(format: NSLocalizedString("Last scan %@", comment: ""), "\(ago)")
    }
}

/// The Library Sync screen of the devices that cannot sync folders themselves.
struct LibrarySyncOwnerView: View {
    @StateObject private var store = LibrarySyncOwnerStore()

    var body: some View {
        RipppleForm {
            if let owner = store.otherOwner {
                LibrarySyncOwnerSection(owner: owner)
            } else {
                Section {
                    Text("Library Sync is not running on any of your Macs.").foregroundStyle(.secondary)
                }
            }
        }
    }
}
