import Foundation
import ImportKit
import Observation
import SubsonicKit

/// The import after the reading (C75 part A): choose, match, the close matches, the Missing step, the
/// writes. Nothing is written before the one confirm.
@Observable
final class ImportFlowModel {
    enum Step: Equatable {
        case choose
        case matching
        case close
        case review
        case writing
        case done
    }

    let library: ImportedLibrary
    var selection: ImportSelection
    private(set) var step: Step = .choose
    /// The matching's and the writes' progress.
    private(set) var progress: (done: Int, total: Int) = (0, 0)
    /// While the saved library is still loading, before the matching proper.
    private(set) var isReadingLibrary = false
    var review: ImportReview? {
        didSet { refresh() }
    }
    /// The Missing step's choices: none until the user makes one (D255).
    var choices: [ImportGroup: MissingChoice] = [:] {
        didSet { plan = review?.plan(choices: choices, ownedPlaylistNames: ownedPlaylistNames) }
    }
    /// Each chosen part's counts and missing music, after the close answers.
    private(set) var parts: [ImportReview.Part] = []
    private(set) var songTotals: (total: Int, found: Int) = (0, 0)
    /// Exactly what the confirm writes and remembers, for the choices so far.
    private(set) var plan: ImportPlan?
    private(set) var ownedPlaylistNames: [String] = []
    private(set) var outcome: ImportOutcome?
    private(set) var rememberedCount = 0
    /// The Done page's heading: in, most of it in, or nothing made yet.
    private(set) var doneHeading: ImportDoneHeading?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(library: ImportedLibrary) {
        self.library = library
        selection = ImportSelection(everythingIn: library)
    }

    var isBusy: Bool { step == .matching || step == .writing }

    // MARK: - Matching

    func startMatching(client: SubsonicClient, library savedLibrary: LibraryModel) {
        step = .matching
        progress = (0, 0)
        let work = selection.work(in: library)
        task = Task {
            isReadingLibrary = true
            await savedLibrary.loadLibraryIfNeeded()
            let index = await ImportCatalog.index(songs: savedLibrary.allSongs, albums: savedLibrary.allAlbums, artists: savedLibrary.artists)
            isReadingLibrary = false
            guard !Task.isCancelled else { return }
            let link = ImportServerLink(client: client)
            ownedPlaylistNames = (try? await link.ownedPlaylistNames()) ?? savedLibrary.playlists.map(\.name)
            let report = await ImportMatching.run(work, savedLibrary: index, search: link) { [weak self] done, total in
                await self?.setProgress(done, total)
            }
            guard !Task.isCancelled else { return }
            let review = ImportReview(library: library, selection: selection, report: report)
            choices = [:]
            self.review = review
            step = review.closeItems.isEmpty ? .review : .close
        }
    }

    func cancelMatching() {
        task?.cancel()
        task = nil
        isReadingLibrary = false
        step = .choose
    }

    private func setProgress(_ done: Int, _ total: Int) {
        progress = (done, total)
    }

    func closeMatchesDone() {
        step = .review
    }

    func backToCloseMatches() {
        step = .close
    }

    // MARK: - The Missing step

    private func refresh() {
        parts = review?.parts ?? []
        songTotals = review?.songTotals ?? (0, 0)
        plan = review?.plan(choices: choices, ownedPlaylistNames: ownedPlaylistNames)
    }

    var isReady: Bool {
        guard let plan else { return false }
        return needingChoice.allSatisfy { choices[$0] != nil } && !plan.isEmpty
    }

    /// The parts with missing music, which each need a choice.
    var needingChoice: [ImportGroup] { parts.filter(\.hasMissing).map(\.id) }

    func chooseForAll(_ choice: MissingChoice) {
        var all = choices
        for part in needingChoice { all[part] = choice }
        choices = all
    }

    // MARK: - The writes

    func write(client: SubsonicClient, missing: MissingMusicModel, library savedLibrary: LibraryModel, profile: ServerProfile?) {
        guard isReady, let plan else { return }
        // Used: the one-time offer isn't shown for this account later (D254).
        ImportOffer.used(by: profile)
        step = .writing
        progress = (0, 0)
        task = Task {
            let (outcome, remember) = await ImportWriting.run(plan, writer: ImportServerLink(client: client)) { [weak self] done, total in
                await self?.setProgress(done, total)
            }
            missing.add(remember)
            rememberedCount = remember.reduce(0) { $0 + $1.missing.count }
            doneHeading = ImportDoneHeading(outcome: outcome, remembered: remember)
            self.outcome = outcome
            step = .done
            await savedLibrary.refreshPlaylists()
        }
    }
}
