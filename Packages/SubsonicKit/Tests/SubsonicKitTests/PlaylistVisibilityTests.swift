import Testing
@testable import SubsonicKit

/// Whose playlist it is (C114, D293): the import matches and writes only into the user's own. Every
/// playlist the server gives is listed (D297).
@Suite struct PlaylistVisibilityTests {
    private let ownPrivate = Playlist(id: "1", name: "Mine", owner: "Amy", isPublic: false)
    private let ownPublic = Playlist(id: "2", name: "Mine, shared", owner: "amy", isPublic: true)
    private let otherPublic = Playlist(id: "3", name: "Theirs, shared", owner: "bob", isPublic: true)
    private let otherPrivate = Playlist(id: "4", name: "Their import", owner: "bob", isPublic: false)
    private let noOwner = Playlist(id: "6", name: "Nobody's")
    private let emptyOwner = Playlist(id: "7", name: "Blank", owner: "", isPublic: false)

    private var all: [Playlist] { [ownPrivate, ownPublic, otherPublic, otherPrivate, noOwner, emptyOwner] }

    @Test func eachCase() {
        #expect(ownPrivate.isOwned(by: " AMY "))
        #expect(ownPublic.isOwned(by: "amy"))
        #expect(!otherPublic.isOwned(by: "amy"))
        #expect(!otherPrivate.isOwned(by: "amy"))
        #expect(noOwner.isOwned(by: "amy"))
    }

    /// The import matches and writes only into the user's own, never another user's public one.
    @Test func ownedLeavesOutOthersPublic() {
        #expect(all.owned(by: "Amy").map(\.id) == ["1", "2", "6", "7"])
    }
}
