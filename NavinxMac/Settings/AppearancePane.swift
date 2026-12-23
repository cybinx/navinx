import AppCore
import PlaybackKit
import SwiftUI

/// The iPhone's Appearance page (`Navinx/Settings/DisplaySettingsPage.swift`): the theme and accent, now
/// playing's options, Home's favourite playlists, the lyrics display and the recommendations; the same rows,
/// texts and settings. No app icon picker on a Mac (the plan, "Not on the Mac").
struct AppearancePane: View {
    @Environment(RecommendationModel.self) private var recommendations
    @Environment(ToastCenter.self) private var toasts

    @AppStorage(LyricsSettings.showsCurrentLineCapsule) private var showsLyricPill = false
    @AppStorage(PlayerDisplayOptions.showsRatingStars) private var showsStarRatings = false
    @AppStorage(PinnedPlaylistsModel.showOnHomeKey) private var showsPinnedPlaylists = false
    @AppStorage(LyricsSettings.softensOtherLines) private var softensOtherLines = false
    @AppStorage(LyricsSettings.alignment) private var alignment = "left"
    @AppStorage(LyricsSettings.glowsCurrentLine) private var glowsCurrentLine = true
    @AppStorage(LyricsSettings.holdsScreenAwake) private var keepsScreenOn = true

    /// The menu bar item (M7, the Mac's own).
    @AppStorage(MenuBarPlayer.shownKey) private var showsMenuBarItem = true
    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: 24) {
            SettingsSection(title: "THEME") { LookEditor() }
            SettingsSection(title: "NOW PLAYING") {
                SettingsSwitchRow(
                    title: "Show Star Ratings",
                    subtitle: "Rate songs and view ratings",
                    isOn: $showsStarRatings
                ) { SettingsGlyph("star.leadinghalf.filled", colors: gradient(0xFFD700, 0xFFA500)) }
                SettingsRule(indent: 16)
                SettingsSwitchRow(
                    title: "Live Lyrics Under Artwork",
                    subtitle: "Show currently synced lyric line under the album cover in the full-screen player",
                    isOn: $showsLyricPill
                ) { SettingsGlyph("text.below.photo.fill", colors: gradient(0x5856D6, 0xAF52DE)) }
            }
            SettingsSection(title: "MENU BAR") {
                SettingsSwitchRow(
                    title: "Show in Menu Bar",
                    subtitle: "The playing song and its controls in the menu bar",
                    isOn: $showsMenuBarItem
                ) { SettingsGlyph("menubar.rectangle", colors: gradient(0x8E8E93, 0x636366)) }
            }
            SettingsSection(title: "HOME") {
                SettingsSwitchRow(
                    title: "Favorite playlists on Home",
                    subtitle: "Show each favorite playlist as its own row at the top of the Home screen",
                    isOn: $showsPinnedPlaylists
                ) { SettingsGlyph("pin.fill", colors: gradient(0xFA243C, 0xFF2D55)) }
            }
            lyricsDisplay
            recommendationsSection
        }
        .toggleStyle(.switch)
        .neutralAlert("Clear Listening History", isPresented: $confirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                recommendations.clear()
                toasts.show("Listening history cleared")
            }
        } message: {
            Text("This will reset all your listening data and recommendations. Are you sure?")
        }
    }

    private var lyricsDisplay: some View {
        SettingsSection(title: "LYRICS") {
            SettingsSwitchRow(
                title: "Blur Unfocused Lyrics",
                subtitle: "Add blur effect to past and upcoming lyric lines",
                isOn: $softensOtherLines
            )
            SettingsRule(indent: 16)
            SettingsRow(title: "Lyrics Alignment", subtitle: alignment == "center" ? "Centered" : "Left aligned") {
                EmptyView()
            } trailing: {
                Picker("Lyrics Alignment", selection: $alignment) {
                    Label("Left", systemImage: "text.justify.left").tag("left")
                    Label("Center", systemImage: "text.justify").tag("center")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            SettingsRule(indent: 16)
            SettingsSwitchRow(
                title: "Active Line Glow",
                subtitle: "Subtle glow effect on currently playing lyric line",
                isOn: $glowsCurrentLine
            )
            SettingsRule(indent: 16)
            SettingsSwitchRow(
                title: "Keep Screen On",
                subtitle: "Prevent the screen from turning off while reading lyrics",
                isOn: $keepsScreenOn
            )
        }
    }

    private var recommendationsSection: some View {
        let stats = recommendations.data.listeningStats
        return SettingsSection(title: "RECOMMENDATIONS") {
            SettingsSwitchRow(
                title: "Recommendations",
                subtitle: "Get personalized music suggestions",
                isOn: Binding(get: { recommendations.data.isEnabled }, set: { recommendations.setEnabled($0) })
            ) { SettingsGlyph("wand.and.stars", colors: gradient(0xFF2D55, 0xFF6B6B)) }
            SettingsRule(indent: 16)
            SettingsRow(title: "Listening Data", subtitle: "\(stats.totalPlays) total plays") {
                EmptyView()
            } trailing: {
                Text(SettingsFormat.songs(stats.songs)).font(.system(size: 14))
            }
            .accessibilityElement(children: .combine)
            SettingsRule(indent: 16)
            SettingsRow(title: "Clear Listening History", titleColor: Color(hex: 0xFF3B30), action: { confirmingClear = true }) {
                EmptyView()
            }
        }
    }
}

/// The theme's three tiles and the accent's circles, each under a small tinted icon and a label (the iPhone's
/// `LookEditor`).
private struct LookEditor: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            editorRow("sun.lefthalf.filled", color: Color(hex: 0x5856D6), label: "Theme") {
                HStack(spacing: 6) {
                    ForEach(AppearanceModel.Theme.allCases) { theme in
                        themeTile(theme)
                    }
                }
            }
            editorRow("swatchpalette.fill", color: Color(hex: 0xFF9500), label: "Accent color") {
                HStack(spacing: 10) {
                    ForEach(AppearanceModel.Accent.allCases) { accent in
                        accentCircle(accent)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editorRow(_ systemImage: String, color: Color, label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(color.opacity(0.15))
                    .frame(width: 28, height: 28)
                    .overlay {
                        Image(systemName: systemImage)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(color)
                    }
                Text(label).font(.system(size: 14, weight: .semibold))
            }
            content()
        }
    }

    private func themeTile(_ theme: AppearanceModel.Theme) -> some View {
        let isSelected = appearance.theme == theme
        let unselected: Color = colorScheme == .dark ? .white.opacity(0.7) : .black.opacity(0.54)
        return Button {
            withAnimation(.easeOut(duration: 0.18)) { appearance.theme = theme }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: theme.systemImage).font(.system(size: 16))
                Text(theme.title).font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? .white : unselected)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                isSelected ? Palette.accent : (colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.06)),
                in: .rect(cornerRadius: 10)
            )
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func accentCircle(_ accent: AppearanceModel.Accent) -> some View {
        let isSelected = appearance.accent == accent
        return Button {
            withAnimation(.easeOut(duration: 0.16)) { appearance.accent = accent }
        } label: {
            Circle()
                .fill(accent.color)
                .frame(width: 30, height: 30)
                .overlay { if isSelected { Circle().strokeBorder(.white, lineWidth: 2.5) } }
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .shadow(color: isSelected ? accent.color.opacity(0.6) : .clear, radius: 5)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accent.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
