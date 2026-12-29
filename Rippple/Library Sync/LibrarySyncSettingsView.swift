#if targetEnvironment(macCatalyst)
import Receiver
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class LibrarySyncNavigation: NSObject, UIDocumentPickerDelegate {
    weak var controller: UINavigationController?

    init(_ controller: UINavigationController?) {
        self.controller = controller
    }

    func pickFolders() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = true
        picker.delegate = self
        var presenter = controller?.view.window?.rootViewController
        while let presented = presenter?.presentedViewController {
            presenter = presented
        }
        presenter?.present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        LibrarySyncManager.shared.addFolders(urls)
    }
}

@MainActor
final class LibrarySyncStore: ObservableObject {
    @Published private(set) var snapshot = LibrarySyncManager.shared.snapshot
    private let disposeBag = DisposeBag()

    init() {
        LibrarySyncManager.shared.onChangeReceiver.listen { [weak self] value in
            guard let self = self else { return }
            self.snapshot = value
        }.disposed(by: disposeBag)
    }
}

/// The filter button of a screen's navigation bar, built in UIKit like the other filter menus of the app.
@MainActor
final class LibrarySyncFilter: ObservableObject {
    struct Option {
        let id: String
        let title: String
        let count: () -> Int
    }

    @Published private(set) var hidden = Set<String>()
    let barButtonItem = UIBarButtonItem()
    private let options: [Option]

    init(accessibilityLabel: String, options: [Option]) {
        self.options = options
        barButtonItem.accessibilityLabel = accessibilityLabel
        barButtonItem.image = UIImage(systemName: "line.3.horizontal.decrease")
        barButtonItem.menu = menu()
    }

    private func menu() -> UIMenu {
        let deferredMenuElement = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self = self else {
                completion([])
                return
            }
            let actions = self.options.map { option in
                UIAction(title: "\(option.title) · \(option.count())", attributes: .keepsMenuPresented, state: self.hidden.contains(option.id) ? .off : .on) { [weak self] _ in
                    guard let self = self else { return }
                    if self.hidden.contains(option.id) {
                        self.hidden.remove(option.id)
                    } else {
                        self.hidden.insert(option.id)
                    }
                    self.barButtonItem.menu = self.menu()
                }
            }
            completion([UIMenu(title: String(localized: "What do you want to see?"), options: .displayInline, children: actions)])
        }
        return UIMenu(children: [deferredMenuElement])
    }
}

/// The explanation that opens each Library Sync screen.
struct LibrarySyncInfoCell: View {
    let symbol: String
    let title: String
    let paragraphs: [LocalizedStringKey]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(Image(systemName: symbol)) \(title)")
                .font(.headline)
            ForEach(paragraphs.indices, id: \.self) { index in
                Text(paragraphs[index])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 10)
    }
}

struct LibrarySyncSettingsView: View {
    private let navigation: LibrarySyncNavigation

    @StateObject private var store = LibrarySyncStore()
    @StateObject private var ownerStore = LibrarySyncOwnerStore()
    @State private var isCheckingRemovals = false
    @State private var removalCountToConfirm: Int?
    @State private var isConfirmingRemovals = false
    @State private var isConfirmingTakeOver = false
    @State private var isConfirmingReset = false
    @State private var isClearing = false
    @State private var clearCount: Int?

    init(navigationController: UINavigationController?) {
        navigation = LibrarySyncNavigation(navigationController)
    }

    private var snapshot: LibrarySyncManager.Snapshot {
        store.snapshot
    }

    var body: some View {
        RipppleForm {
            if let owner = ownerStore.otherOwner {
                LibrarySyncOwnerSection(owner: owner)
                Section {
                    Button("Take Over on This Mac") { isConfirmingTakeOver = true }
                } footer: {
                    Text("This Mac starts scanning its own folders and \(owner.deviceName) stops.")
                }
            } else {
                syncSections
            }
        }.contentMargins(.top, 6, for: .scrollContent)
            .navigationTitle("Library Sync")
            .alert("Take over Library Sync on this Mac?", isPresented: $isConfirmingTakeOver) {
                Button("Take Over") {
                    LibrarySyncManager.shared.setEnabled(true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Only one Mac can keep your Trakt Library up to date. The other Mac stops the next time Rippple is open there.")
            }
            .alert("Turn on Add and Remove?", isPresented: Binding(get: { removalCountToConfirm != nil }, set: { if !$0 { removalCountToConfirm = nil } }), presenting: removalCountToConfirm) { count in
                Button("Turn On", role: .destructive) {
                    LibrarySyncManager.shared.setMode(.addAndRemove, approvedRemovals: count)
                }
                Button("Cancel", role: .cancel) {}
            } message: { count in
                let summary = count == 0 ? String(localized: "Nothing in your Trakt Library needs to be removed right now.") : String(format: NSLocalizedString("%@ %@ in your Trakt Library %@ not in your folders and will be removed now.", comment: ""), "\(count)", count == 1 ? "item" : "items", count == 1 ? "is" : "are")
                Text("\(summary) From then on, anything in your Trakt Library that is not in your folders is removed, including items added from other apps and files Rippple could not identify. Items Trakt syncs from Plex or Jellyfin are kept. The items in your folders get the dates of their files in your Trakt Library. Add to Library and Remove from Library are turned off in Rippple on all your devices.")
            }
            .alert(String(format: NSLocalizedString("Remove %@ items from your Trakt Library?", comment: ""), "\(snapshot.pendingRemovalCount)"), isPresented: $isConfirmingRemovals) {
                Button("Remove", role: .destructive) {
                    LibrarySyncManager.shared.approvePendingRemovals()
                }
                Button("Switch to Add Only") {
                    LibrarySyncManager.shared.setMode(.addOnly)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These items are in your Trakt Library but not in your folders. Removals pause when more than \(LibrarySyncManager.removalLimit) items would be removed at once.")
            }
            .alert("Reset Library Sync?", isPresented: $isConfirmingReset) {
                Button("Reset", role: .destructive) {
                    LibrarySyncManager.shared.reset()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The activity log is erased, so past changes can no longer be undone. Every file is identified again from scratch, including files left out after an undo. Your folders and settings are kept, and your Trakt Library is not cleared.")
            }
            .alert("Clear your Trakt Library?", isPresented: Binding(get: { clearCount != nil }, set: { if !$0 { clearCount = nil } }), presenting: clearCount) { _ in
                Button("Clear", role: .destructive, action: clearLibrary)
                Button("Cancel", role: .cancel) {}
            } message: { count in
                Text("\(count) \(count == 1 ? "movie or episode is" : "movies and episodes are") removed from your Trakt Library, with the dates they were added. This cannot be undone. Library Sync is turned off so that nothing is added back.")
            }
    }

    private var scanStatus: String? {
        if !snapshot.enabled { return String(localized: "Library Sync is off") }
        if snapshot.folders.isEmpty { return String(localized: "Waiting for a folder") }
        if let reason = snapshot.removalsPausedReason { return reason }
        return snapshot.lastSync == nil ? "Waiting for the first scan" : nil
    }

    @ViewBuilder private var syncSections: some View {
        Section {
            LibrarySyncInfoCell(symbol: "externaldrive", title: String(localized: "About Rippple's Library Sync"), paragraphs: [
                String(localized: "Rippple scans the video files in the folders you give it access to on your Mac, identifies the movies and episodes, and keeps your Trakt Library up to date automatically."),
                String(localized: "Folders and their sub-folders are scanned while Rippple is open."),
                String(localized: "**Add Only** adds what it identifies and never removes anything from your Trakt Library."),
                String(localized: "**Add and Remove** also removes whatever is in your Trakt Library but not in your folders, except what Trakt syncs from Plex or Jellyfin."),
                String(localized: "Rippple only scans, it never changes your files.")
            ])
            LabeledContent(String(localized: "Library Sync")) {
                Toggle("Library Sync", isOn: Binding(get: { snapshot.enabled }, set: { LibrarySyncManager.shared.setEnabled($0) }))
                    .labelsHidden()
                    .disabled(isClearing)
            }
            Picker("Mode", selection: Binding(get: { snapshot.mode }, set: selectMode)) {
                Text("Add Only").tag(LibrarySyncMode.addOnly)
                Text("Add and Remove").tag(LibrarySyncMode.addAndRemove)
            }.disabled(isCheckingRemovals)
        }

        Section("Folders") {
            ForEach(snapshot.folders) { folder in
                Button {
                    showFolder(folder)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name)
                            Text(summary(of: folder)).font(.footnote).foregroundStyle(folder.isReachable ? Color.secondary : Color.red)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button("Add Folder…") { navigation.pickFolders() }
        }

        Section("Activity") {
            if snapshot.pendingRemovalCount > 0 {
                Button {
                    isConfirmingRemovals = true
                } label: {
                    Label("\(snapshot.pendingRemovalCount) items are waiting to be removed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            HStack {
                Button("Scan Now") { LibrarySyncManager.shared.scan(retry: true) }
                    .disabled(!snapshot.enabled || snapshot.isScanning || snapshot.folders.isEmpty)
                Spacer()
                if snapshot.isScanning {
                    if let progress = snapshot.progress {
                        Text(progress).foregroundStyle(.secondary)
                    }
                    ProgressView()
                } else if let scanStatus = scanStatus {
                    Text(scanStatus).foregroundStyle(.secondary)
                }
            }
            Button(action: showLog) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity Log")
                        Text(snapshot.lastSync.map { String(format: NSLocalizedString("Last scan %@", comment: ""), "\($0.formatted(date: .abbreviated, time: .shortened))") } ?? String(localized: "No last scan")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(String(snapshot.log.count)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }

        Section("Danger Zone") {
            Button(role: .destructive) {
                isConfirmingReset = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reset Library Sync…")
                    Text("Erases the log and identifies every file again.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button(role: .destructive, action: checkLibraryClear) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clear Trakt Library…")
                        Text("Removes everything and turns Library Sync off.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isClearing { ProgressView() }
                }
            }.disabled(isClearing)
        }
    }

    private func summary(of folder: LibrarySyncFolder) -> String {
        guard folder.isReachable else { return String(localized: "Cannot be scanned. Is the drive connected?") }
        let synced = folder.files.filter { $0.status == .synced }.count
        let notFound = folder.files.filter { $0.status == .notFound || $0.status == .failed }.count
        var parts = [String(format: NSLocalizedString("%@ synced", comment: ""), "\(synced)")]
        if notFound > 0 { parts.append(String(format: NSLocalizedString("%@ not found", comment: ""), "\(notFound)")) }
        return ([folder.path] + parts).joined(separator: " · ")
    }

    private func selectMode(_ mode: LibrarySyncMode) {
        guard mode != snapshot.mode else { return }
        guard mode == .addAndRemove else {
            LibrarySyncManager.shared.setMode(.addOnly)
            return
        }
        isCheckingRemovals = true
        _Concurrency.Task {
            do {
                removalCountToConfirm = try await LibrarySyncManager.shared.removalCount()
            } catch {
                SwiftMessages.show(message: String(localized: "Could not read your Trakt Library"), style: .error(error))
            }
            isCheckingRemovals = false
        }
    }

    private func checkLibraryClear() {
        isClearing = true
        _Concurrency.Task {
            do {
                let count = try await LibrarySyncManager.shared.libraryItemCount()
                if count == 0 {
                    SwiftMessages.show(message: String(localized: "Your Trakt Library is already empty"))
                } else {
                    clearCount = count
                }
            } catch {
                SwiftMessages.show(message: String(localized: "Could not read your Trakt Library"), style: .error(error))
            }
            isClearing = false
        }
    }

    private func clearLibrary() {
        isClearing = true
        _Concurrency.Task {
            do {
                let removed = try await LibrarySyncManager.shared.clearLibrary()
                SwiftMessages.show(message: String(format: NSLocalizedString("Removed %@ %@ from your Trakt Library", comment: ""), "\(removed)", "\(removed == 1 ? "item" : "items")"))
            } catch {
                SwiftMessages.show(message: String(localized: "Could not clear your Trakt Library"), style: .error(error))
            }
            isClearing = false
        }
    }

    private func showFolder(_ folder: LibrarySyncFolder) {
        let filter = LibrarySyncFolderView.makeFilter(folderID: folder.id)
        let controller = RipppleHostingController(rootView: LibrarySyncFolderView(folderID: folder.id, navigation: navigation, filter: filter))
        controller.navigationItem.rightBarButtonItem = filter.barButtonItem
        controller.title = folder.name
        navigation.controller?.pushViewController(controller, animated: true)
    }

    private func showLog() {
        let filter = LibrarySyncLogView.makeFilter()
        let controller = RipppleHostingController(rootView: LibrarySyncLogView(filter: filter))
        controller.navigationItem.rightBarButtonItem = filter.barButtonItem
        controller.title = String(localized: "Activity Log")
        navigation.controller?.pushViewController(controller, animated: true)
    }
}
#endif
