@testable import AppCore
import DeviceIdentity
import Foundation
import HubKit
import ImportKit
import Testing

/// D404 on the Mac too (M24; the iPhone's `HubMissingTests` hold the rest): over launches, the Missing Music
/// list goes to the server only when there is something new to say.
@MainActor
@Suite struct MissingSentTests {
    private actor Server: HubAPI {
        private(set) var sent: [HubRequest] = []
        private static let root = HubScreen(id: "main", title: "Tab", tab: HubTab(title: "Tab", symbol: "star"),
                                            sections: [HubSection(id: "missing", parts: [])])

        func probe() async -> HubProbe { .shown(Self.root) }
        func screen(_ id: String) async throws(HubError) -> HubScreen {
            id == "missing" ? HubScreen(id: "missing", title: "Missing", sections: []) : Self.root
        }
        func send(_ request: HubRequest) async throws(HubError) -> HubReply {
            sent.append(request)
            return HubReply(present: .none)
        }
    }

    private func list(_ titles: String...) -> MissingList {
        MissingList(groups: [MissingGroup(kind: .savedSongs, source: .spotifyDataDownload, waits: false,
                                          entries: titles.enumerated().map { MissingEntry(title: $1, artist: "Mara Vell", position: $0) })])
    }

    /// One launch as `MainWindow` does it (a probe, a check, another on coming to the front): what it sent.
    private func launch(_ list: MissingList, _ defaults: UserDefaults, account: String? = "a", at time: TimeInterval = 0) async -> [HubRequest] {
        let server = Server(), hub = HubModel()
        hub.connect = { .ready(server) }
        hub.missingList = { list }
        hub.missingAccount = { account }
        hub.missingSent = MissingSent(defaults: defaults)
        hub.now = { Date(timeIntervalSince1970: time) }
        await hub.probe()
        await hub.checkMissing()
        await hub.probe()
        await hub.checkMissing()
        #expect(hub.offersMissing)
        return await server.sent
    }

    @Test func aLaunchSendsOnlyANewList() async {
        let suite = "missing-sent-tests", defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(await launch(MissingList(), defaults).isEmpty, "never had a list: nothing goes")
        #expect(await launch(list("Nude"), defaults, account: nil).isEmpty, "no account: nothing goes")
        let first = await launch(list("Nude"), defaults)
        #expect(first.count == 1 && first[0].values["device"] == DeviceRecords().installMark)
        #expect(first.first?.values["items"] == #"[["","Nude","Mara Vell","","0"]]"#, "a liked song")
        #expect(await launch(list("Nude"), defaults, at: 86_400).isEmpty, "unchanged: not again on a relaunch")
        #expect(await launch(list("Nude", "Airbag"), defaults, at: 86_400).count == 1, "changed: once")
        #expect(await launch(list("Nude", "Airbag"), defaults, at: 2 * 86_400).isEmpty)
        #expect(await launch(MissingList(), defaults, at: 2 * 86_400).count == 1, "emptied: said once")
        #expect(await launch(MissingList(), defaults, at: 3 * 86_400).isEmpty)
    }
}
