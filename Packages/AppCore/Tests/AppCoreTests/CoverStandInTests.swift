#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CoreGraphics
import Foundation
import ImageIO
import Network
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import AppCore

/// N110: a server's stand-in for a cover (Navidrome's disc, HTTP 200) was kept as the cover for good, at the
/// one size it was answered for, so one place showed it and the others the cover.
nonisolated struct CoverStandInTests {
    /// Answers `getCoverArt` over HTTP, by size: a red picture, or a blue stand-in as Navidrome 0.64 sends it.
    private final class CoverServer: Sendable {
        struct State {
            var standInSizes: Set<String> = []
            var asked: [String] = []
        }

        let state = Mutex(State())
        private let listener: NWListener
        private let red = CoverStandInTests.picture(red: 1, blue: 0)
        private let blue = CoverStandInTests.picture(red: 0, blue: 1)

        init() throws { listener = try NWListener(using: .tcp, on: .any) }

        func start() async -> UInt16 {
            listener.newConnectionHandler = { [self] connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
                    let line = data.map { String(decoding: $0, as: UTF8.self) }?.components(separatedBy: "\r\n").first ?? ""
                    let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    let size = URLComponents(string: path)?.queryItems?.first { $0.name == "size" }?.value ?? ""
                    let isStandIn = state.withLock {
                        $0.asked.append(size)
                        return $0.standInSizes.contains(size)
                    }
                    let body = isStandIn ? blue : red
                    let caching = isStandIn ? "Cache-Control: no-store" : "Cache-Control: public, no-cache\r\nETag: \"a\""
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n\(caching)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            return await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { [listener] in
                    if case .ready = $0 {
                        listener.stateUpdateHandler = nil
                        continuation.resume(returning: listener.port?.rawValue ?? 0)
                    }
                }
                listener.start(queue: .global())
            }
        }

        func stop() { listener.cancel() }
    }

    private static func picture(red: CGFloat, blue: CGFloat) -> Data {
        let data = NSMutableData()
        guard let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let file = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        guard let image = context.makeImage() else { return Data() }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
        return data as Data
    }

    private static func isRed(_ image: PlatformImage?) -> Bool? {
        #if os(macOS)
        let drawn = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let drawn = image?.cgImage
        #endif
        guard let image = drawn else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] > pixel[2]
    }

    private func address(_ port: UInt16, _ size: Int, id: String) throws -> URL {
        try #require(URL(string: "http://127.0.0.1:\(port)/rest/getCoverArt?u=a&t=t&s=s&v=1&c=c&id=\(id)&size=\(size)"))
    }

    private func folder() -> URL { URL.temporaryDirectory.appending(path: "CoverStandIn-\(UUID().uuidString)") }

    @Test func aStandInIsReplacedByTheCoverAtThatSize() async throws {
        let server = try CoverServer()
        let port = await server.start()
        defer { server.stop() }
        server.state.withLock { $0.standInSizes = ["800"] }
        let id = "mf-\(UUID().uuidString)"
        let cache = ArtworkCache(directory: folder(), standIns: StandInCovers(delays: [.milliseconds(400)]))
        let big = try address(port, 800, id: id)

        // Nothing else to show: the server's stand-in, as before.
        #expect(Self.isRed(await cache.image(url: big, maxPixel: 40)) == false)
        #expect(cache.isStandIn(url: big))
        // It comes by itself, and says so.
        server.state.withLock { $0.standInSizes = [] }
        for _ in 0..<100 where await CoverArrivals.shared.count(id) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(await CoverArrivals.shared.count(id) == 1)
        #expect(Self.isRed(await cache.image(url: big, maxPixel: 40)) == true)
        #expect(!cache.isStandIn(url: big))
        #expect(server.state.withLock { $0.asked } == ["800", "800"])
    }

    @Test func theCoverAtAnotherSizeShowsInstead() async throws {
        let server = try CoverServer()
        let port = await server.start()
        defer { server.stop() }
        server.state.withLock { $0.standInSizes = ["800"] }
        let id = "mf-\(UUID().uuidString)"
        let cache = ArtworkCache(directory: folder(), standIns: StandInCovers(delays: []))
        #expect(Self.isRed(await cache.image(url: try address(port, 600, id: id), maxPixel: 40)) == true)
        #expect(Self.isRed(await cache.image(url: try address(port, 800, id: id), maxPixel: 40)) == true)
    }

    @Test func anAlbumWithNoCoverSettles() async throws {
        let server = try CoverServer()
        let port = await server.start()
        defer { server.stop() }
        server.state.withLock { $0.standInSizes = ["600"] }
        let folder = folder()
        let url = try address(port, 600, id: "al-\(UUID().uuidString)")
        let cache = ArtworkCache(directory: folder, standIns: StandInCovers(delays: [.milliseconds(50), .milliseconds(50)]))
        for _ in 0..<5 { #expect(Self.isRed(await cache.image(url: url, maxPixel: 40)) == false) }
        try await Task.sleep(for: .seconds(1))
        for size in [40, 20] { #expect(Self.isRed(await cache.image(url: url, maxPixel: size)) == false) }
        // Once, and the two by itself: no more.
        #expect(server.state.withLock { $0.asked.count } == 3)

        // The next launch: offline it still shows; online it's asked for again.
        let next = ArtworkCache(directory: folder, standIns: StandInCovers(delays: []))
        #expect(Self.isRed(await next.image(url: url, maxPixel: 40, cacheOnly: true)) == false)
        server.state.withLock { $0.standInSizes = [] }
        #expect(Self.isRed(await next.image(url: url, maxPixel: 40)) == true)
    }

    @Test func onlyAPlainNoStoreIsAStandIn() throws {
        func isOne(_ headers: [String: String]) throws -> Bool {
            let url = try #require(URL(string: "http://stub.test"))
            return CoverStandIn.isOne(Data([1]), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)))
        }
        #expect(try isOne(["Cache-Control": "no-store"]))
        #expect(try !isOne([:]))
        #expect(try !isOne(["Cache-Control": "public, no-cache", "ETag": "\"a\""]))
        // A proxy that forbids keeping anything, and PHP's own header.
        #expect(try !isOne(["Cache-Control": "no-store", "ETag": "\"a\""]))
        #expect(try !isOne(["Cache-Control": "no-store, no-cache, must-revalidate"]))
    }
}
