import Foundation
import Testing
@testable import HubKit

/// The Admin tab's devices (C115, D294): the add-on's answer as `enroll.Screens.admin_data` writes it, the
/// warning marks, and the actions' bodies as `admin_act` reads them.
struct AdminDevicesTests {
    static let now: Double = 1_794_700_000
    static let day: Double = 86_400

    static func answer(_ devices: String) -> Data {
        Data("""
        {"v":1,"now":\(Int(now)),"devices":[\(devices)],
         "invites":[{"user":"ben","place":"home","to":"b•••@e•••.org","expires":\(Int(now + day))}],
         "log":[{"t":\(Int(now - 60)),"admin":"boss","action":"revoke","target":"ana","email":null,"result":"done"},
                {"t":\(Int(now - 120)),"admin":"boss","action":"something new","target":null,"email":null,"result":"done"},
                {"broken":true}]}
        """.utf8)
    }

    static func device(
        id: String = "r1", user: String = "ana", state: String = "approved", attested: Bool = true,
        seen: Double? = now - day, notAfter: Double = now + 20 * day, label: String = "null"
    ) -> String {
        """
        {"id":"\(id)","user":"\(user)","state":"\(state)","name":"Ana's iPhone","label":\(label),"model":"iPhone17,1",
         "system":"iOS 27.2","app":"1.1.2 (3)","words":["apple","river","stone","moon"],"attested":\(attested),
         "asked":\(Int(now - 40 * day)),"decided":\(Int(now - 39 * day)),"wrong":1,"via":"gateway","where":"home",
         "address":"10.0.0.5","seen":\(seen.map { String(Int($0)) } ?? "null"),"issued":null,"kept":2,
         "certificate":{"serial":"1a2b","fingerprint":"3f9a21c07be4d512","notAfter":\(Int(notAfter)),
                        "renewAt":\(Int(notAfter - 15 * day))}}
        """
    }

    @Test func theAnswerDecodesAndSkipsWhatItCantRead() throws {
        let read = try JSONDecoder().decode(AdminDevices.self, from: Self.answer(
            Self.device(label: #""Work phone""#) + #",{"id":"r2"}"# + "," + Self.device(id: "r3", state: "revoked")
        ))
        #expect(read.now == Date(timeIntervalSince1970: Self.now))
        #expect(read.devices.map(\.id) == ["r1", "r3"], "a record missing its fields is left out")
        let device = read.devices[0]
        #expect(device.shownName == "Work phone" && device.name == "Ana's iPhone")
        #expect(device.place == "home" && device.via == "gateway" && device.wrong == 1)
        #expect(device.issued == nil && device.kept == 2)
        #expect(device.certificate?.shownFingerprint == "3f9a 21c0 7be4 d512")
        #expect(device.certificate?.renewAt == Date(timeIntervalSince1970: Self.now + 5 * Self.day))
        #expect(read.approved(of: "Ana").map(\.id) == ["r1"])
        #expect(read.past.map(\.id) == ["r3"])
        #expect(read.invites.map(\.user) == ["ben"])
        #expect(read.log.count == 2 && read.log[0].actionText == "Revoked a device of")
        #expect(read.log[1].actionText == "something new")
        let other = Data(#"{"v":2,"now":1,"devices":[]}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(AdminDevices.self, from: other) }
    }

    @Test func theWarningMarks() throws {
        let now = Date(timeIntervalSince1970: Self.now)
        func warnings(_ json: String) throws -> [AdminDeviceWarning] {
            try JSONDecoder().decode(AdminDevices.self, from: Self.answer(json)).devices[0].warnings(now: now)
        }
        #expect(try warnings(Self.device()).isEmpty)
        #expect(try warnings(Self.device(seen: Self.now - 29.9 * Self.day)).isEmpty)
        #expect(try warnings(Self.device(seen: Self.now - 30 * Self.day)) == [.notSeen(days: 30)])
        // Never seen since approval: counted from the approval (39 days ago).
        #expect(try warnings(Self.device(seen: nil)) == [.notSeen(days: 39)])
        #expect(try warnings(Self.device(notAfter: Self.now + 3 * Self.day)).isEmpty)
        #expect(try warnings(Self.device(notAfter: Self.now + 2.5 * Self.day)) == [.certificateEnds(days: 3)])
        #expect(try warnings(Self.device(notAfter: Self.now - 1)) == [.certificateEnds(days: 0)])
        #expect(try warnings(Self.device(attested: false)) == [.notAttested])
        #expect(try warnings(Self.device(state: "revoked", attested: false, seen: nil)).isEmpty, "only approved devices")
        #expect(AdminDeviceWarning.certificateEnds(days: 0).text == "Certificate has ended")
        #expect(AdminDeviceWarning.notSeen(days: 31).text == "Not seen for 31 days")
        // A person's marks: each kind once, over their approved devices.
        let read = try JSONDecoder().decode(AdminDevices.self, from: Self.answer(
            Self.device(attested: false) + "," + Self.device(id: "r2", attested: false, seen: Self.now - 40 * Self.day)
        ))
        #expect(read.warnings(of: "ana").map(\.kind) == [.notAttested, .notSeen])
        #expect(read.warnings(of: "ben").isEmpty)
    }

    @Test func theActionsBodies() throws {
        func body(_ action: AdminDeviceAction) throws -> [String: String] {
            try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(action)) as? [String: String])
        }
        #expect(try body(.revoke(id: "r1")) == ["action": "revoke", "id": "r1"])
        #expect(try body(.rename(id: "r1", name: "")) == ["action": "rename", "id": "r1", "name": ""])
        #expect(try body(.revokeUser(username: "ana")) == ["action": "revoke-user", "user": "ana", "why": "remove"])
        #expect(try body(.report(username: "ana", what: .password, done: false))
            == ["action": "report", "user": "ana", "what": "password", "result": "failed"])
        #expect(AdminDevicesClient.dataURL(base: URL(string: "https://music.example/nd")!).absoluteString
            == "https://music.example/nd/panel/a/devices")
    }
}
