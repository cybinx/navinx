@testable import AppCore
import Foundation
import Testing
@testable import Navinx

/// N126: the downloader itself, given a session of its own whose answers are made here: what it says a whole answer's
/// length is, and that a short one leaves no file.
@Suite struct DownloadAnswerTests {
    @Test(.timeLimit(.minutes(1))) func aWholeAnswerGivesItsLengthAndAShortOneIsRefused() async throws {
        let relay = Relay()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Answers.self]
        let session = URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
        let downloader = BackgroundDownloader(session: session)
        relay.downloader = downloader
        downloader.start()
        let folder = FileManager.default.temporaryDirectory.appending(path: "answers-\(UUID().uuidString)/songs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

        let whole = folder.appending(path: "whole.mp3")
        let length = try await downloader.download(
            from: URL(string: "http://music.invalid/rest/download?says=70000&sends=70000")!, to: whole, wifiOnly: false, progress: { _ in }
        )
        #expect(length == 70_000 && DownloadStore.fileSize(whole) == 70_000)

        let short = folder.appending(path: "short.mp3")
        await #expect(throws: (any Error).self) {
            try await downloader.download(
                from: URL(string: "http://music.invalid/rest/download?says=90000&sends=80000")!, to: short, wifiOnly: false, progress: { _ in }
            )
        }
        #expect(!FileManager.default.fileExists(atPath: short.path))
        session.invalidateAndCancel()
    }
}

/// The session's delegate, as the session is made before the downloader.
private final class Relay: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var downloader: BackgroundDownloader?

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        downloader?.urlSession(session, downloadTask: downloadTask, didFinishDownloadingTo: location)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        downloader?.urlSession(session, task: task, didCompleteWithError: error)
    }
}

/// Answers with `sends` bytes after a `Content-Length` of `says`.
private final class Answers: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        func number(_ name: String) -> Int { items.first { $0.name == name }?.value.flatMap { Int($0) } ?? 0 }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "audio/mpeg", "Content-Length": "\(number("says"))"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(count: number("sends")))
        client?.urlProtocolDidFinishLoading(self)
    }
}
