import Foundation

/// Where the models keep their files (M2). On the iPhone, the app container's own folders, as before. On the
/// Mac, a folder named for the app inside them: a sandboxed Mac app's container is its own already, but a
/// build or a test run without the sandbox would otherwise reach the person's own folders
/// (`~/Library/Application Support/Downloads`, which `DownloadStore.removeEverything()` deletes).
public nonisolated enum AppFolders {
    /// `Library/Application Support` (the Mac: its `com.cybinx.navinx.app` folder).
    public static var applicationSupport: URL { own(URL.applicationSupportDirectory) }
    /// `Library/Caches` (the Mac: its `com.cybinx.navinx.app` folder).
    public static var caches: URL { own(URL.cachesDirectory) }

    private static func own(_ folder: URL) -> URL {
        #if os(macOS)
        folder.appending(path: "com.cybinx.navinx.app", directoryHint: .isDirectory)
        #else
        folder
        #endif
    }
}
