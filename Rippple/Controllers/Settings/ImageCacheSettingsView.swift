//
//  ImageCacheSettingsView.swift
//  Rippple
//
//  Created by Kevin Cador on 13/03/2026.
//  Copyright © Trakt. All rights reserved.
//

import SwiftUI

struct ImageCacheSettingsView: View {
    @State private var selectedMode: ImagesManager.CacheMode = ImagesManager.shared.cacheMode
    @State private var stats: ImagesManager.CacheStats?
    @State private var unreachableTmdbHosts = [String]()
    @State private var isConfirmingClear = false

    var body: some View {
        RipppleForm {
            if unreachableTmdbHosts.isEmpty == false {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("TMDb didn't respond on this network")
                                .font(.headline)
                            Text("\(unreachableTmdbHosts.joined(separator: " and ")) didn't respond, so some artwork may not load. Try another network, or ask your network provider whether it blocks TMDb.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                    }
                }
            }

            Section(header: Text("Disk Image Usage")) {
                if let stats = stats {
                    cacheSizeProgressRow(diskSize: stats.diskSize,
                                         diskLimit: stats.diskSizeLimit)
                } else {
                    Text("Loading...")
                        .foregroundColor(.secondary)
                }

                Button("Refresh Stats") {
                    reloadStats()
                }

                Button("Clear Image Cache", role: .destructive) {
                    isConfirmingClear = true
                }
                .alert("Clear Image Cache?", isPresented: $isConfirmingClear) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear", role: .destructive) {
                        ImagesManager.shared.clearCache {
                            reloadStats()
                        }
                    }
                } message: {
                    Text("Every image saved on this device is removed and downloads again the next time it shows.")
                }
            }

            Section(header: Text("Cache Mode"),
                    footer: Text(selectedMode.description)
                        .font(.footnote)
                        .foregroundColor(.secondary)) {
                if let stats = stats {
                    Picker("Cache Mode", selection: $selectedMode) {
                        Text(ImagesManager.CacheMode.offlineFirst.name)
                            .tag(ImagesManager.CacheMode.offlineFirst)
                        Text(ImagesManager.CacheMode.balanced.name)
                            .tag(ImagesManager.CacheMode.balanced)
                        Text(ImagesManager.CacheMode.alwaysFresh.name)
                            .tag(ImagesManager.CacheMode.alwaysFresh)
                    }.pickerStyle(.segmented)

                    statRow(title: String(localized: "Memory Expiration"), value: stats.memoryExpirationDescription)
                    statRow(title: String(localized: "Disk Expiration"), value: stats.diskExpirationDescription)
                } else {
                    Text("Loading...")
                        .foregroundColor(.secondary)
                }
            }
        }.navigationTitle("Image Cache")
            .onAppear {
                selectedMode = ImagesManager.shared.cacheMode
                reloadStats()
                ImagesManager.shared.checkTmdbReachability { hosts in
                    unreachableTmdbHosts = hosts
                }
            }
            .onChange(of: selectedMode) { _, newValue in
                ImagesManager.shared.updateCacheMode(newValue) {
                    reloadStats()
                }
            }
    }

    private func statRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
    }

    private func cacheSizeProgressRow(diskSize: UInt, diskLimit: UInt) -> some View {
        let limit = max(diskLimit, 1)
        let progress = min(Double(diskSize) / Double(limit), 1.0)
        let ratioText = String(format: NSLocalizedString("%@ of %@", comment: ""), "\(byteString(bytes: diskSize))", "\(byteString(bytes: diskLimit))")

        return HStack {
            Text(ratioText)
                .foregroundColor(.secondary)
            Spacer()
            Text(String(format: "%.0f%%", progress * 100.0))
                .foregroundColor(.secondary)
            CircularProgress(progress: progress)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        }
    }

    private func reloadStats() {
        ImagesManager.shared.loadCacheStats { stats in
            DispatchQueue.main.async {
                self.stats = stats
            }
        }
    }

    private func byteString(bytes: UInt) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(bytes))
    }
}

/// Rippple's circular progress, styled like the one in list stats.
private struct CircularProgress: UIViewRepresentable {
    let progress: Double

    func makeUIView(context: Context) -> CircularProgressView {
        let view = CircularProgressView()
        view.thicknessRatio = 0.2
        return view
    }

    func updateUIView(_ uiView: CircularProgressView, context: Context) {
        let tint = UIColor(asset: .globalTint).resolvedColor(with: uiView.traitCollection)
        uiView.trackTintColor = tint.withAlphaComponent(0.2)
        uiView.progressTintColor = tint
        uiView.updateProgress(CGFloat(progress), animated: false)
    }
}
