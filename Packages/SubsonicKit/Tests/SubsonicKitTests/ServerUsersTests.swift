import Foundation
import Testing
@testable import SubsonicKit

/// Navidrome's own user API (C112), against a stand-in that answers as Navidrome 0.64.2 did when tried
/// locally (a throwaway server on the Mac, its first admin `localadmin`): the sign-in's fields, the list's
/// shape, a taken username's `ra.validation.unique`, a non-admin's 403.
struct ServerUsersTests {
    final class Stub: RequestSending, @unchecked Sendable {
        var answers: [(Int, String)]
        private(set) var sent: [URLRequest] = []
        var fails = false

        init(_ answers: [(Int, String)]) { self.answers = answers }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            sent.append(request)
            if fails { throw URLError(.timedOut) }
            let (status, body) = answers.isEmpty ? (500, "") : answers.removeFirst()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }

        func body(_ index: Int) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: sent[index].httpBody ?? Data())) as? [String: Any] ?? [:]
        }
    }

    static let base = URL(string: "https://music.example/nd")!
    static let signedIn = (200, #"{"id":"a1","isAdmin":true,"name":"Boss","token":"abc","username":"boss"}"#)
    static let notAdmin = (200, #"{"id":"a2","isAdmin":false,"name":"Ana","token":"secret","username":"ana"}"#)

    func users(_ stub: Stub) -> ServerUsers {
        ServerUsers(baseURL: Self.base, username: "boss", password: "pass word", sender: stub)
    }

    @Test func theListSignsInThenAsksWithTheToken() async throws {
        let stub = Stub([Self.signedIn, (200, """
            [{"id":"2","userName":"zed","name":"Zed","email":"","isAdmin":false,"libraries":[]},
             {"id":"1","userName":"Ana","name":"Ana A","email":" ana@example.org ","isAdmin":true}]
            """)])
        let list = try await users(stub).list()
        #expect(list == [
            ServerUser(id: "1", username: "Ana", name: "Ana A", email: "ana@example.org", isAdmin: true),
            ServerUser(id: "2", username: "zed", name: "Zed", email: nil, isAdmin: false),
        ])
        #expect(stub.sent[0].url?.absoluteString == "https://music.example/nd/auth/login")
        #expect(stub.sent[0].httpMethod == "POST")
        #expect(stub.body(0) as? [String: String] == ["username": "boss", "password": "pass word"])
        #expect(stub.sent[0].value(forHTTPHeaderField: "X-ND-Authorization") == nil)
        let asked = try #require(stub.sent[1].url)
        #expect(asked.path == "/nd/api/user" && stub.sent[1].httpMethod == "GET")
        #expect(stub.sent[1].value(forHTTPHeaderField: "X-ND-Authorization") == "Bearer abc")
    }

    @Test func aNewUserIsTheWebUIsFields() async throws {
        let stub = Stub([Self.signedIn, (200, #"{"id":"new1"}"#)])
        let id = try await users(stub).create(NewServerUser(
            username: " newbie ", name: " New Bie", email: "", password: " secret ", isAdmin: false
        ))
        #expect(id == "new1")
        #expect(stub.sent[1].url?.path == "/nd/api/user" && stub.sent[1].httpMethod == "POST")
        #expect(stub.sent[1].value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = stub.body(1)
        #expect(body["userName"] as? String == "newbie" && body["name"] as? String == "New Bie")
        #expect(body["password"] as? String == " secret ", "the password as typed")
        #expect(body["isAdmin"] as? Bool == false && body["email"] == nil, "no email when none was typed")
        #expect(body["libraryIds"] == nil, "Navidrome gives its default libraries itself")
    }

    @Test func refusalsAreToldApart() async {
        let cases: [([(Int, String)], ServerUsersError)] = [
            ([(401, #"{"error":"Invalid username or password"}"#)], .signInRefused),
            ([Self.notAdmin], .notAdmin),
            ([Self.signedIn, (400, #"{"errors":{"userName":"ra.validation.unique"}}"#)], .nameTaken),
            ([Self.signedIn, (403, #"{"error":"Saving user: Permission denied"}"#)], .notAdmin),
            ([Self.signedIn, (400, #"{"errors":{"email":"bad"}}"#)], .refused),
            ([Self.signedIn, (502, "")], .unreachable),
        ]
        for (answers, expected) in cases {
            let stub = Stub(answers)
            await #expect(throws: expected) {
                try await users(stub).create(NewServerUser(username: "x", name: "X", password: "p"))
            }
        }
        let down = Stub([])
        down.fails = true
        await #expect(throws: ServerUsersError.unreachable) { try await users(down).list() }
    }

    /// C115: the account read whole and sent back with the new password, nothing else changed.
    @Test func aPasswordChangeSendsTheWholeAccountBack() async throws {
        let account = #"{"id":"u7","userName":"ana","name":"Ana A","email":"ana@example.org","isAdmin":false,"libraries":[{"id":1}]}"#
        let stub = Stub([Self.signedIn, (200, account), (200, #"{"id":"u7"}"#)])
        try await users(stub).changePassword(userID: "u7", to: " new pass ")
        #expect(stub.sent[1].url?.path == "/nd/api/user/u7" && stub.sent[1].httpMethod == "GET")
        #expect(stub.sent[2].url?.path == "/nd/api/user/u7" && stub.sent[2].httpMethod == "PUT")
        #expect(stub.sent[2].value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(stub.sent[2].value(forHTTPHeaderField: "X-ND-Authorization") == "Bearer abc")
        let body = stub.body(2)
        #expect(body["password"] as? String == " new pass ", "the password as typed")
        #expect(body["userName"] as? String == "ana" && body["name"] as? String == "Ana A")
        #expect(body["email"] as? String == "ana@example.org" && body["isAdmin"] as? Bool == false)
        #expect(body["libraries"] != nil, "everything else sent back as it was")
        // Refused: an empty password (nothing sent), another account's record, a 403.
        let none = Stub([Self.signedIn])
        await #expect(throws: ServerUsersError.refused) { try await users(none).changePassword(userID: "u7", to: "") }
        #expect(none.sent.isEmpty)
        let other = Stub([Self.signedIn, (200, #"{"id":"u8"}"#)])
        await #expect(throws: ServerUsersError.refused) { try await users(other).changePassword(userID: "u7", to: "p") }
        #expect(other.sent.count == 2, "no PUT")
        let denied = Stub([Self.signedIn, (200, account), (403, "")])
        await #expect(throws: ServerUsersError.notAdmin) { try await users(denied).changePassword(userID: "u7", to: "p") }
        #expect(ServerUsersError.refused.message(.changePassword) == "Your server didn't change the password.")
    }

    @Test func removingAUserDeletesItsAccount() async throws {
        let stub = Stub([Self.signedIn, (200, "{}")])
        try await users(stub).remove(userID: "u7")
        #expect(stub.sent[1].url?.path == "/nd/api/user/u7" && stub.sent[1].httpMethod == "DELETE")
        #expect(stub.sent[1].value(forHTTPHeaderField: "X-ND-Authorization") == "Bearer abc")
        let refused = Stub([Self.signedIn, (404, "")])
        await #expect(throws: ServerUsersError.refused) { try await users(refused).remove(userID: "u7") }
        #expect(ServerUsersError.refused.message(.remove) == "Your server didn't remove the user.")
        #expect(ServerUsers.sameName(" Boss ", "boss") && !ServerUsers.sameName("boss", "bossa"))
    }

    @Test func theFormIsCheckedFirstAndNothingIsSent() async {
        #expect(NewServerUser(name: "A", password: "p").problem == "Enter a username.")
        #expect(NewServerUser(username: "a", password: "p").problem == "Enter a name.")
        #expect(NewServerUser(username: "a", name: "A", email: "a@b", password: "p").problem == "That isn't an email address.")
        #expect(NewServerUser(username: "a", name: "A").problem == "Enter a password.")
        #expect(NewServerUser(username: "a", name: "A", email: "a@b.example", password: "p").problem == nil)
        for wrong in ["a", "a@", "@b.example", "a b@c.example", "a@b..e", "a@@b.example"] {
            #expect(!NewServerUser.looksLikeEmail(wrong), "\(wrong)")
        }
        let stub = Stub([Self.signedIn])
        await #expect(throws: ServerUsersError.refused) { try await users(stub).create(NewServerUser(username: "a")) }
        #expect(stub.sent.isEmpty)
    }
}
