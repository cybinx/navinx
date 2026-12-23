import AppCore
import SwiftUI

/// The iPhone's About page (`Navinx/Settings/AboutSettingsPage.swift`): version, platform (the Mac's system),
/// the policy and support pages, the thanks, and Navinx Playback all year (its own window, M6).
struct AboutPane: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 24) {
            SettingsSection(title: "INFORMATION") {
                SettingsRow(title: "Version") {
                    tintedIcon("tag", color: Palette.accent)
                } trailing: {
                    Text(Self.version).fixedSize()
                }
                SettingsRule()
                SettingsRow(title: "Platform") {
                    tintedIcon("laptopcomputer", color: Color(hex: 0x007AFF))
                } trailing: {
                    Text(DeviceFacts.system).fixedSize()
                }
            }
            SettingsSection(title: "SUPPORT") {
                SettingsRow(
                    title: "Privacy Policy",
                    subtitle: "How Navinx handles your data",
                    action: { openURL(PublicPages.privacyPolicy) }
                ) {
                    SettingsGlyph("lock.shield", colors: gradient(0x34C759, 0x30D158))
                } trailing: {
                    Image(systemName: "arrow.up.forward").font(.system(size: 15))
                }
                SettingsRule()
                SettingsRow(
                    title: "Support",
                    subtitle: "Help and contact",
                    action: { openURL(PublicPages.support) }
                ) {
                    SettingsGlyph("lifepreserver", colors: gradient(0x007AFF, 0x5AC8FA))
                } trailing: {
                    Image(systemName: "arrow.up.forward").font(.system(size: 15))
                }
            }
            SettingsSection(title: "THANKS") {
                SettingsRow(title: "Thank you, dddevid", subtitle: "Author of Musly") {
                    SettingsGlyph("hands.clap.fill", colors: gradient(0x5856D6, 0xAF52DE))
                }
                .accessibilityElement(children: .combine)
            }
            SettingsSection(title: "YEAR IN REVIEW") {
                SettingsRow(
                    title: "Navinx Playback",
                    subtitle: "Your annual Year in Review and listening insights",
                    action: { openWindow(id: RecapWindow.id) }
                ) {
                    tintedIcon("calendar", color: Palette.accentRed)
                } trailing: {
                    Image(systemName: "chevron.forward").font(.system(size: 13, weight: .semibold))
                }
            }
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short) (\(build))"
    }

    private func tintedIcon(_ systemImage: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(color.opacity(0.15))
            .frame(width: 32, height: 32)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)
    }
}
