import AppCore
import ImportKit
import Observation
import SubsonicKit
import SwiftUI

/// The offer's sheet: what the import does, and its two answers.
private struct ImportOfferSheet: View {
    let onImport: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            SettingsGlyph("square.and.arrow.down", colors: gradient(0x5856D6, 0x7B68EE))
                .scaleEffect(1.6)
                .padding(.top, 8)
                .padding(.bottom, 4)
            Text("Bring your music over")
                .font(.system(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Import your playlists, liked songs, albums and artists. Nothing on your server is changed until you confirm.")
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                Button(action: onImport) {
                    Text("Import Music…")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accent)
                .accessibilityIdentifier("importOfferImport")
                Button("Not now", action: onNotNow)
                    .font(.system(size: 16))
                    .tint(Palette.accent)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("importOfferNotNow")
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #if DEBUG
        // `-UITestOpenImport` (with `-UITestImportOffer`): the offer answers itself, so the import's page
        // opens with nothing tapped (a look at its states, `SpotifyKeyCheck`'s stand-ins).
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-UITestOpenImport") else { return }
            try? await Task.sleep(for: .seconds(1))
            onImport()
        }
        #endif
    }
}

extension View {
    /// Shows the offer over the app for `account` (the signed-in one), while nothing else asks first.
    /// `open` opens the import's page once the sheet has gone.
    func importOfferSheet(_ offer: ImportOffer, account: String?, isBlocked: Bool, open: @escaping () -> Void) -> some View {
        modifier(ImportOfferPresenter(offer: offer, account: account, isBlocked: isBlocked, open: open))
    }
}

private struct ImportOfferPresenter: ViewModifier {
    let offer: ImportOffer
    let account: String?
    let isBlocked: Bool
    let open: () -> Void
    @State private var opens = false

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { offer.pending != nil && offer.pending == account && !isBlocked },
                set: { if !$0 { offer.answered() } }
            ),
            onDismiss: {
                if opens {
                    opens = false
                    open()
                }
            }
        ) {
            ImportOfferSheet(
                onImport: {
                    opens = true
                    offer.answered()
                },
                onNotNow: { offer.answered() }
            )
        }
    }
}

