import ImportKit
import Observation
import SubsonicKit
import SwiftUI

/// The import's one-time offer (C75, D254): after an account's first sign-in on this phone, once, a
/// sheet over the app (never over the sign-in or the device approval's screens). "Not now" is
/// remembered for that account; the import stays in Settings → Servers. Not in the Flutter app.
@Observable
final class ImportOffer {
    /// The account it's for (`AccountKey.login`: a hash of the address and username).
    private(set) var pending: String?
    @ObservationIgnored private let memory = ImportOfferMemory()

    /// From `AccountModel.onFirstSignIn`.
    func signedInFirstTime(_ profile: ServerProfile) {
        let account = profile.accountKey.login
        guard memory.shouldOffer(account: account, isFirstSignIn: true, isSuppressed: Self.isSuppressed) else { return }
        pending = account
    }

    /// Answered either way (or swiped away): not offered again for this account.
    func answered() {
        if let pending { memory.settle(pending) }
        pending = nil
    }

    /// The import was used for this account: no offer for it later.
    static func used(by profile: ServerProfile?) {
        guard let profile else { return }
        ImportOfferMemory().settle(profile.accountKey.login)
    }

    #if DEBUG
    /// `-UITestImportOffer`: offered for the signed-in account at once, as after its first sign-in (C75's
    /// look on a clone of the signed-in simulator, which signs in to nothing new).
    func offerIfAsked(account: String?) {
        guard let account, ProcessInfo.processInfo.arguments.contains("-UITestImportOffer") else { return }
        pending = account
    }
    #endif

    /// UI tests and the store's pictures sign in afresh: no offer unless the run asks for it
    /// (`-UITestImportOffer`). Release builds take no test arguments.
    private static var isSuppressed: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return !arguments.contains("-UITestImportOffer") && arguments.contains { $0.hasPrefix("-UITest") }
        #else
        false
        #endif
    }
}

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

/// The quiet note after a library sync (C75, D255): "5 missing songs are on your server now", when the
/// Missing Music list's sure arrivals are above zero and not the number last said. Nothing is added: the
/// user opens Missing Music and checks again. The last number said is kept per account.
enum MissingArrivalToast {
    static let key = "import_missing_note_counts"

    /// The note's text, or nil when there's nothing new to say.
    static func text(account: String, songs: [Song], albums: [Album], artists: [Artist]) async -> String? {
        let list = MissingMusicModel.store.load(account: account)
        let last = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[account]
        guard !list.isEmpty else {
            if last != nil { remember(nil, account: account) }
            return nil
        }
        let index = await ImportCatalog.index(songs: songs, albums: albums, artists: artists)
        let note = MissingArrivalNote(list, index: index)
        guard MissingArrivalNote.shouldShow(note.total, lastShown: last) else {
            if note.total == 0, last != nil { remember(nil, account: account) }
            return nil
        }
        remember(note.total, account: account)
        return note.text
    }

    private static func remember(_ count: Int?, account: String) {
        var counts = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
        counts[account] = count
        UserDefaults.standard.set(counts, forKey: key)
    }
}
