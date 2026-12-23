import AppCore
import PlaybackKit
import SwiftUI

/// The iPhone's Storage page (`Navinx/Settings/StorageSettingsPage.swift`, D65, C10, C37): the artwork cache and
/// all caches, then Smart Downloads, Playlist Downloads (a page of the main window) and Delete All Downloads,
/// with the iPhone's texts but where a Mac's words differ (D323): a Mac has no mobile data, so Smart Downloads
/// waits for a network that isn't a Personal Hotspot or in Low Data Mode (`NetworkMonitor`'s rule, unchanged).
struct StoragePane: View {
    @Environment(DownloadModel.self) private var downloads
    @Environment(SmartDownloads.self) private var smartDownloads
    @Environment(ToastCenter.self) private var toasts
    @Environment(AccountModel.self) private var account
    @Environment(OpenAccount.self) private var open
    @Environment(\.openWindow) private var openWindow

    @State private var artworkSize: Int64 = 0
    @State private var totalSize: Int64 = 0
    @State private var downloadsSize: Int64 = 0
    @State private var asksToDeleteDownloads = false
    /// The switch-on question (D144): how many songs, and about how much space.
    @State private var smartPlan: SmartDownloads.Plan?

    var body: some View {
        VStack(spacing: 24) {
            SettingsSection(title: "CACHE") {
                SettingsRow(title: "Artwork Cache", subtitle: "\(SettingsFormat.bytes(artworkSize)) used on disk") {
                    SettingsGlyph("photo.stack", colors: gradient(0xFF9500, 0xFFCC00))
                } trailing: {
                    Button("Clear image cache", systemImage: "xmark.bin") { clearArtwork() }
                        .labelStyle(.iconOnly)
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: 0xFF3B30))
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                        .help("Clear image cache")
                }
                SettingsRule()
                SettingsRow(title: "Clear All Cache", subtitle: "Total cache: \(SettingsFormat.bytes(totalSize))", action: clearAll) {
                    SettingsGlyph("xmark.bin.fill", colors: gradient(0xFF3B30, 0xFF453A))
                }
            }
            SettingsSection(title: "DOWNLOADS") {
                SettingsSwitchRow(
                    title: "Smart Downloads",
                    subtitle: SmartDownloadWords.subtitle,
                    isOn: Binding(get: { smartDownloads.isEnabled }, set: { setSmartDownloads($0) })
                ) {
                    SettingsGlyph("arrow.down.heart.fill", colors: gradient(0xE91E63, 0xF06292))
                }
                // Turning it on asks the server what it would download; off works offline too.
                .disabled(smartDownloads.isPreparing || (!smartDownloads.isEnabled && downloads.activeClient == nil))
                SettingsRule()
                SettingsRow(
                    title: "Playlist Downloads",
                    subtitle: SettingsFormat.songsDownloaded(downloads.downloadedIDs.count),
                    action: account.active == nil ? nil : { OpenInMainWindow(open: open, openWindow: openWindow)(.playlistDownloads) }
                ) {
                    SettingsGlyph("arrow.down.circle.fill", colors: gradient(0x5856D6, 0x7B68EE))
                } trailing: {
                    ImportChevron()
                }
                SettingsRule()
                SettingsRow(
                    title: "Delete All Downloads",
                    subtitle: "\(CountText.of(downloads.downloadedIDs.count, "song")) • \(SettingsFormat.bytes(downloadsSize))",
                    action: { asksToDeleteDownloads = true }
                ) {
                    SettingsGlyph("externaldrive.badge.minus", colors: gradient(0xFF3B30, 0xFF453A))
                }
                .disabled(downloads.downloadedIDs.isEmpty && downloads.records.queue.isEmpty)
            }
        }
        .task { await measureCaches() }
        .task(id: downloads.downloadedIDs.count) {
            let size = await downloads.totalSize()
            if !Task.isCancelled { downloadsSize = size }
        }
        .alert(
            "Turn On Smart Downloads?",
            isPresented: Binding(get: { smartPlan != nil }, set: { if !$0 { smartPlan = nil } }),
            presenting: smartPlan
        ) { plan in
            Button("Cancel", role: .cancel) {}
            Button("Turn On") { smartDownloads.turnOn(with: plan) }
        } message: { plan in
            Text(SmartDownloadWords.question(plan))
        }
        .neutralAlert("Delete All Downloads", isPresented: $asksToDeleteDownloads) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                downloads.removeAll()
                toasts.show("All downloads deleted")
            }
        } message: {
            Text("Delete every downloaded song from this Mac? They stay on the server.")
        }
        #if DEBUG
        .task { pageNote("storage: artwork \(artworkSize > 0 ? "measured" : "empty"), smart downloads \(smartDownloads.isEnabled ? "on" : "off"), downloaded \(downloads.downloadedIDs.count)") }
        #endif
    }

    private func setSmartDownloads(_ isOn: Bool) {
        guard isOn else {
            smartDownloads.turnOff()
            return
        }
        Task {
            guard let plan = await smartDownloads.prepare() else {
                toasts.show("Couldn't reach the server")
                return
            }
            // Nothing to download yet: nothing to ask.
            if plan.songCount == 0 {
                smartDownloads.turnOn(with: plan)
            } else {
                smartPlan = plan
            }
        }
    }

    /// The artwork cache, plus the system's shared web cache for "all" (Flutter: songs, images, BPMs).
    private func measureCaches() async {
        artworkSize = ArtworkCache.shared.diskUsage
        // N89: with the song heads fetched ahead for the own engine.
        let heads = await Task.detached { SongHeads.shared.diskUsage }.value
        totalSize = artworkSize + Int64(URLCache.shared.currentDiskUsage) + heads
    }

    private func clearArtwork() {
        ArtworkCache.shared.clear()
        toasts.show("Artwork cache cleared")
        Task { await measureCaches() }
    }

    private func clearAll() {
        ArtworkCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        SongHeads.shared.wipe()
        toasts.show("All cache cleared")
        Task { await measureCaches() }
    }
}

/// Smart Downloads' words on a Mac (D323): the iPhone's "on Wi-Fi" is, on a Mac, any network that isn't a
/// Personal Hotspot (expensive) or in Low Data Mode (constrained), which is what `NetworkMonitor` already
/// checks on both.
enum SmartDownloadWords {
    static let subtitle = "Downloads your favorite songs and albums, except on a Personal Hotspot or in Low Data Mode, and keeps downloaded playlists up to date. Songs you unfavorite are removed."

    /// The iPhone's question (`StorageSettingsPage.smartQuestion`) in a Mac's words. `server`: named when the
    /// question comes by itself for a server just added (C47).
    static func question(_ plan: SmartDownloads.Plan, server: String? = nil) -> String {
        let songs = plan.songCount == 1 ? "1 song" : "\(plan.songCount) songs"
        let size = plan.bytes > 0 ? " (about \(SettingsFormat.bytes(plan.bytes)))" : ""
        let start = server.map { "On \($0), this" } ?? "This"
        return "\(start) downloads \(songs)\(size) when this Mac isn't on a Personal Hotspot or in Low Data Mode, and more as you add favorites."
    }
}
