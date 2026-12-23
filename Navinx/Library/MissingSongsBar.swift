import AppCore
import ImportKit
import SwiftUI

/// The way into the server's own section for the phone's Missing Music (C117, D298), for the app's pages:
/// the server's tab's title and symbol (its own words, D106) and what opens that section, at a missing
/// song's artist or at its start. Set by `MainTabView` only while the server offers the section to this
/// account (`HubModel.offersMissing`); nil for everyone else, and on pages laid over the tabs.
struct ServerMissingLink {
    let tabTitle: String
    let tabSymbol: String
    let open: (_ artist: String?) -> Void

    /// The grey row's menu item: neutral words around the server's own tab title ("Show in Add").
    var showLabel: String { "Show in \(tabTitle)" }
}

extension EnvironmentValues {
    @Entry var serverMissing: ServerMissingLink? = nil
}

/// Whether the Library's bar for missing songs is hidden (C117, D298): the user's choice, kept per saved
/// account (its profile) in `UserDefaults`. Hidden from the bar itself, shown again from Settings.
enum MissingBarSetting {
    static func key(profile: String) -> String { "libraryMissingBarHidden.\(profile)" }

    static func isHidden(profile: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let profile else { return false }
        return defaults.bool(forKey: key(profile: profile))
    }

    static func setHidden(_ hidden: Bool, profile: String?, defaults: UserDefaults = .standard) {
        guard let profile else { return }
        if hidden { defaults.set(true, forKey: key(profile: profile)) } else { defaults.removeObject(forKey: key(profile: profile)) }
    }

    /// The bar's words: "1 song missing", "12 songs missing"; nil with none (no bar).
    static func text(_ list: MissingList) -> String? {
        let songs = MissingRows.counts(list).songs
        guard songs > 0 else { return nil }
        return "\(SettingsFormat.songs(songs)) missing"
    }
}

/// The small bar under Your Library's title while songs from an import are missing (C117, D298): its count
/// and a chevron opens them; the ✕ (and the bar's long press) hides it for good, Settings → Servers brings it
/// back. The Library's look is the app's own (D178, D210): a plain card, Apple's sizes.
struct MissingSongsBar: View {
    let text: String
    let open: () -> Void
    let hide: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.tint)
                    Text(text)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.secondaryText)
                    Spacer(minLength: 8)
                }
                .padding(.leading, 14)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("libraryMissingBar")
            Button("Hide", systemImage: "xmark", action: hide)
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .buttonStyle(.plain)
                .accessibilityLabel("Hide This Bar")
                .accessibilityIdentifier("libraryMissingBarHide")
        }
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .contextMenu {
            Button("Hide This Bar", systemImage: "eye.slash", action: hide)
        }
    }
}
