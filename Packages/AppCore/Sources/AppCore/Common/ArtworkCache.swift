import DeviceIdentity
import Foundation
import ImageIO
import SubsonicKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The image cache: a large on-disk `URLCache` under a small in-memory cache of decoded images,
/// so grids scroll without decoding full-size covers (Flutter: `CachedNetworkImage`). A server's
/// cover is kept under its address without the login (`cacheKey`), and only once it decodes. The server's
/// stand-in for a cover is kept as that alone and asked for again (`CoverStandIn`, N110).
public nonisolated final class ArtworkCache: @unchecked Sendable {
    public static let shared = ArtworkCache()

    private let memory = NSCache<NSString, PlatformImage>()
    private let urlCache: URLCache
    private let sessions: RenewableSession
    /// For the signed-in profile's main address when it holds a device certificate there: TLS 1.3 at least
    /// (D288). `sessions` (TLS 1.2 at least) takes every other address, other hosts' pictures included.
    private let deviceSessions: RenewableSession
    private let standIns: StandInCovers
    private let lock = NSLock()
    /// Each server's cover address without the login, by profile, so offline the keys can be formed.
    private var addresses: [String: String]
    /// The server and login `remember` saw last, so the same again returns at once.
    private var remembered: String?
    private static let addressesKey = "artwork_cover_addresses"

    /// The app uses `shared`; a test makes its own, in its own folder.
    init(
        directory: URL = AppFolders.caches.appending(path: "Artwork", directoryHint: .isDirectory),
        standIns: StandInCovers = StandInCovers()
    ) {
        self.standIns = standIns
        memory.totalCostLimit = 256 * 1024 * 1024
        urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 1024 * 1024 * 1024, directory: directory)
        // A server that asks for the device's certificate gets it (C45), and a new session whenever that
        // certificate changes, so no connection opened before goes on with the old one (or none).
        sessions = RenewableSession { Self.makeSession(floor: .TLSv12) }
        deviceSessions = RenewableSession { Self.makeSession(floor: DeviceCertificates.shared.tlsFloor()) }
        addresses = UserDefaults.standard.dictionary(forKey: Self.addressesKey) as? [String: String] ?? [:]
    }

    private static func makeSession(floor: tls_protocol_version_t) -> URLSession {
        let configuration = URLSessionConfiguration.default
        // Kept by hand (`image`): only what decodes, and under a key without the login.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Pictures can come from other hosts than the server: none of them keeps a cookie here.
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.tlsMinimumSupportedProtocolVersion = floor
        return URLSession(configuration: configuration, delegate: DeviceChallengeAnswer.shared, delegateQueue: nil)
    }

    public func cached(url: URL, maxPixel: Int) -> PlatformImage? {
        memory.object(forKey: Self.key(url, maxPixel))
    }

    /// A downloaded cover (a file URL) or the server's. `cacheOnly` (offline): only what the cache has,
    /// with no request.
    @concurrent
    public func image(url: URL, maxPixel: Int, cacheOnly: Bool = false) async -> PlatformImage? {
        let cover = Self.coverKey(url)
        if let hit = cached(url: url, maxPixel: maxPixel), cacheOnly || cover.map(standIns.isDue) != true { return hit }
        let image: PlatformImage
        if url.isFileURL {
            guard let file = try? Data(contentsOf: url), let decoded = Self.decode(file, maxPixel: maxPixel) else { return nil }
            image = decoded
        } else {
            let key = Self.cacheKey(url)
            let kept = urlCache.cachedResponse(for: URLRequest(url: key))
            let standIn = cover != nil ? kept.flatMap { Self.isStandIn($0) ? $0.data : nil } : nil
            if let kept, standIn == nil, let decoded = Self.decode(kept.data, maxPixel: maxPixel) {
                image = decoded
            } else if let cover, let standIn, standIns.holds(cover, key),
                      let shown = otherSize(key, maxPixel: maxPixel) ?? Self.decode(standIn, maxPixel: maxPixel) {
                image = shown
            } else if !cacheOnly, let answer = await fetch(url, key: key, cover: cover),
                      let decoded = Self.decode(answer.body, maxPixel: maxPixel) {
                image = (answer.isStandIn ? otherSize(key, maxPixel: maxPixel) : nil) ?? decoded
            } else {
                // Offline or no answer: a stand-in from before still shows, as a cover would, but not from
                // memory, so the server is asked as soon as it can be.
                guard let standIn else { return nil }
                return otherSize(key, maxPixel: maxPixel) ?? Self.decode(standIn, maxPixel: maxPixel)
            }
        }
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        let name = Self.key(url, maxPixel)
        memory.setObject(image, forKey: name, cost: cost)
        if let cover { standIns.keeps(name as String, for: cover) }
        return image
    }

    /// The server's picture, kept: as the cover, or marked as a stand-in and asked for again later. A cover
    /// that comes after a stand-in drops what was kept in its place at every size, and says so.
    private func fetch(_ url: URL, key: URL, cover: String?) async -> (body: Data, isStandIn: Bool)? {
        // Kept only as a picture: a server answers an error, and a portal its page, with HTTP 200 too.
        guard let (body, http) = await download(url), !Task.isCancelled, Self.isPicture(body) else { return nil }
        let isStandIn = cover != nil && CoverStandIn.isOne(body, http)
        if let cover, !isStandIn, let old = standIns.arrived(cover) {
            for address in old.addresses { urlCache.removeCachedResponse(for: URLRequest(url: address)) }
            for picture in old.pictures { memory.removeObject(forKey: picture as NSString) }
            if let id = Self.coverID(url) { Task { @MainActor in CoverArrivals.shared.note(id) } }
        }
        var headers = ["Content-Type": http.value(forHTTPHeaderField: "Content-Type") ?? "image/jpeg"]
        if isStandIn { headers[CoverStandIn.mark] = "1" }
        if let response = HTTPURLResponse(url: key, statusCode: 200, httpVersion: nil, headerFields: headers) {
            urlCache.storeCachedResponse(CachedURLResponse(response: response, data: body), for: URLRequest(url: key))
        }
        if let cover, isStandIn {
            standIns.note(cover, address: key) { [weak self] in
                guard let self, let answer = await fetch(url, key: key, cover: cover) else { return false }
                return !answer.isStandIn
            }
        }
        return (body, isStandIn)
    }

    /// The same cover already kept at another size the app asks for.
    private func otherSize(_ key: URL, maxPixel: Int) -> PlatformImage? {
        guard var components = URLComponents(url: key, resolvingAgainstBaseURL: false), let items = components.queryItems else { return nil }
        for size in ["1000", "800", "600"] {
            components.queryItems = items.map { $0.name == "size" ? URLQueryItem(name: "size", value: size) : $0 }
            guard let other = components.url, other != key,
                  let kept = urlCache.cachedResponse(for: URLRequest(url: other)), !Self.isStandIn(kept),
                  let decoded = Self.decode(kept.data, maxPixel: maxPixel) else { continue }
            return decoded
        }
        return nil
    }

    private static func isStandIn(_ kept: CachedURLResponse) -> Bool {
        guard let response = kept.response as? HTTPURLResponse else { return false }
        return CoverStandIn.isOne(kept.data, response)
    }

    /// Whether what an address gives (as last answered or kept) is the server's stand-in: the widgets keep
    /// their own copies.
    public func isStandIn(url: URL) -> Bool {
        guard Self.coverKey(url) != nil else { return false }
        return urlCache.cachedResponse(for: URLRequest(url: Self.cacheKey(url))).map(Self.isStandIn) ?? false
    }

    /// The longest picture read: far more than any cover. An address (the tab's pictures are the
    /// server's add-on's to name) can't make the phone take in an endless body.
    public static let maxPictureBytes = 25 * 1024 * 1024

    /// A picture's body with an HTTP 200, read up to `maxPictureBytes`: a longer one, stated or as it
    /// comes, is a failed load.
    private func download(_ url: URL) async -> (Data, HTTPURLResponse)? {
        let certificates = DeviceCertificates.shared
        let session = certificates.isDeviceServer(url) ? deviceSessions.session : sessions.session
        var request = URLRequest(url: url)
        if certificates.prepare(&request) { // HTTP/3 first at a device-certificate server (C110)
            await certificates.knock(before: url, on: session) // the session's first HTTP/3 connection (C111)
        }
        guard let (bytes, response) = try? await session.bytes(for: request) else { return nil }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= Int64(Self.maxPictureBytes) else {
            bytes.task.cancel()
            return nil
        }
        var body: [UInt8] = []
        if http.expectedContentLength > 0 { body.reserveCapacity(Int(http.expectedContentLength)) }
        do {
            for try await byte in bytes {
                guard body.count < Self.maxPictureBytes else {
                    bytes.task.cancel()
                    return nil
                }
                body.append(byte)
            }
        } catch {
            return nil
        }
        return (Data(body), http)
    }

    /// A small JPEG of a cover already on the phone (a downloaded file or the cache), with no request
    /// and nothing kept in memory: Spotlight's thumbnails (C39), which must hold no address.
    public func thumbnailData(url: URL, maxPixel: Int) -> Data? {
        let data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url)
        } else {
            data = isStandIn(url: url) ? nil : urlCache.cachedResponse(for: URLRequest(url: Self.cacheKey(url)))?.data
        }
        guard let data, let image = Self.decode(data, maxPixel: maxPixel) else { return nil }
        return image.jpegData(compressionQuality: 0.7)
    }

    /// Bytes on disk (Settings → Storage).
    public var diskUsage: Int64 { Int64(urlCache.currentDiskUsage) }

    /// Empties both caches (on logout, as Flutter does, and from Settings → Storage).
    public func clear() {
        standIns.clear()
        memory.removeAllObjects()
        urlCache.removeAllCachedResponses()
        lock.withLock {
            addresses = [:]
            remembered = nil
        }
        UserDefaults.standard.removeObject(forKey: Self.addressesKey)
    }

    // MARK: Keys

    /// What a Subsonic address carries for the login (and the client), left out of the cache's key.
    private static let loginItems: Set<String> = ["t", "s", "p", "v", "c", "f", "apiKey"]

    /// The cache's key for a cover: a server's address without the login's items, so nothing secret
    /// is kept with it, a changed password keeps the covers, and offline (no client) the same key is
    /// formed from the address `remember` kept. Any other address is its own key.
    public static func cacheKey(_ url: URL) -> URL {
        guard !url.isFileURL, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.hasSuffix("/rest/getCoverArt"), let items = components.queryItems else { return url }
        components.queryItems = items.filter { !loginItems.contains($0.name) }
        return components.url ?? url
    }

    /// One server's cover whatever its size (`cacheKey` without it); nil for any other address.
    private static func coverKey(_ url: URL) -> String? {
        guard !url.isFileURL, url.path.hasSuffix("/rest/getCoverArt"),
              var components = URLComponents(url: cacheKey(url), resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = components.queryItems?.filter { $0.name != "size" }
        return components.string
    }

    private static func coverID(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
    }

    /// Online: keeps where this server's covers are (no login in it), for `offlineURL`.
    public func remember(_ client: SubsonicClient, profileID: String) {
        let identity = "\(profileID)|\(client.baseURL.absoluteString)|\(client.config.username)"
        if lock.withLock({ remembered == identity }) { return }
        guard let sample = client.coverArtURL("_", size: 1),
              var components = URLComponents(url: Self.cacheKey(sample), resolvingAgainstBaseURL: false) else { return }
        components.queryItems = components.queryItems?.filter { $0.name != "id" && $0.name != "size" }
        guard let address = components.url?.absoluteString else { return }
        let changed: [String: String]? = lock.withLock {
            remembered = identity
            guard addresses[profileID] != address else { return nil }
            addresses[profileID] = address
            return addresses
        }
        if let changed { UserDefaults.standard.set(changed, forKey: Self.addressesKey) }
    }

    /// Offline (no client): a cover's key as `cacheKey` makes it online, from the address `remember`
    /// kept for this server. For `image(url:maxPixel:cacheOnly: true)`, never for a request.
    public func offlineURL(_ coverArt: String?, size: Int, profileID: String?) -> URL? {
        guard let coverArt, !coverArt.isEmpty, let profileID else { return nil }
        if coverArt.hasPrefix("http://") || coverArt.hasPrefix("https://") { return URL(string: coverArt) }
        guard let address = lock.withLock({ addresses[profileID] }), var components = URLComponents(string: address) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "id", value: coverArt))
        if size > 0 { items.append(URLQueryItem(name: "size", value: String(size))) }
        components.queryItems = items
        return components.url
    }

    /// Whether the file is a picture ImageIO can read (from its header): a server's error, or a
    /// portal's page, that came with HTTP 200 isn't.
    public static func isImage(at file: URL) -> Bool {
        isPicture(CGImageSourceCreateWithURL(file as CFURL, nil))
    }

    /// Whether a downloaded file is a cover: a picture, and not the server's stand-in for one (N110).
    static func isCover(at file: URL) -> Bool {
        isImage(at: file) && (try? Data(contentsOf: file, options: .mappedIfSafe)).map(CoverStandIn.isKnown) != true
    }

    private static func isPicture(_ data: Data) -> Bool {
        isPicture(CGImageSourceCreateWithData(data as CFData, nil))
    }

    private static func isPicture(_ source: CGImageSource?) -> Bool {
        guard let source, CGImageSourceGetType(source) != nil, CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0
    }

    /// Decodes at no more than `maxPixel` on the long side.
    public static func decode(_ data: Data, maxPixel: Int) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return PlatformImage(decoded: image)
    }

    /// Flutter `AlbumArtwork`'s "normal" resolution: what to ask the server for (at least 600 px,
    /// at most 1000) and what to decode (device pixels, 64–200, for thumbnails of 80 pt or less).
    public static func pixels(size: CGFloat, scale: CGFloat) -> (request: Int, decode: Int) {
        // A size can come from the server (a row's): one that's huge or not a number is kept in range.
        let device = size * scale
        let base = device.isFinite ? Int(min(max(device, 0), 10_000)) : 0
        let request = base > 600 ? min(base, 1000) : 600
        return (request, size <= 80 ? min(max(base, 64), 200) : request)
    }

    private static func key(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(maxPixel)|\(cacheKey(url).absoluteString)" as NSString
    }
}
