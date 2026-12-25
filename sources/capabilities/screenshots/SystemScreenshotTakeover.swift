import AppKit
import FairyKit
import Foundation

/// Makes the fairy the only visible result of a screenshot: no floating thumbnail in the corner
/// and no file on the Desktop. macOS keeps writing the file, but into a private folder the fairy
/// purges. The original settings are remembered and put back when the app quits.
@MainActor
final class SystemScreenshotTakeover {
    static let shared = SystemScreenshotTakeover()

    private let domain = "com.apple.screencapture" as CFString
    private let defaults = UserDefaults.standard
    private let savedKey = SystemScreenshotLocation.savedKey          // marker: originals captured
    private let originalLocationKey = SystemScreenshotLocation.originalLocationKey
    private let originalThumbnailKey = "takeover.originalShowThumbnail"
    // macOS 27 saves screenshots where `location-screenshot` says and no longer follows
    // `location`, so both are redirected. Its own marker: installs that captured the originals
    // before this key existed still need to remember it.
    private let savedScreenshotLocationKey = "takeover.savedLocationScreenshot"
    private let originalScreenshotLocationKey = SystemScreenshotLocation.originalScreenshotLocationKey

    let capturesFolder = SystemScreenshotLocation.privateFolder

    /// On while the screenshot capability is: the fairy replaces the corner thumbnail and macOS's
    /// own file (whether screenshots are kept is the fairy's call, see `ScreenshotSettings.keep`).
    func activate() {
        defaults.removeObject(forKey: "takeover.enabled")   // the old on/off switch
        try? FileManager.default.createDirectory(at: capturesFolder, withIntermediateDirectories: true)
        if !defaults.bool(forKey: savedKey) {
            // Remember what the user had so it can be restored exactly (absent keys stay absent).
            defaults.set(read("location"), forKey: originalLocationKey)
            defaults.set(read("show-thumbnail"), forKey: originalThumbnailKey)
            defaults.set(true, forKey: savedKey)
        }
        if !defaults.bool(forKey: savedScreenshotLocationKey) {
            defaults.set(read("location-screenshot"), forKey: originalScreenshotLocationKey)
            defaults.set(true, forKey: savedScreenshotLocationKey)
        }
        write("location", capturesFolder.path as CFString)
        write("location-screenshot", capturesFolder.path as CFString)
        write("show-thumbnail", kCFBooleanFalse)
        purge(olderThan: 0)
    }

    func restore() {
        if defaults.bool(forKey: savedScreenshotLocationKey) {
            write("location-screenshot", defaults.object(forKey: originalScreenshotLocationKey) as CFPropertyList?)
            defaults.removeObject(forKey: savedScreenshotLocationKey)
            defaults.removeObject(forKey: originalScreenshotLocationKey)
        }
        guard defaults.bool(forKey: savedKey) else { return }
        write("location", defaults.object(forKey: originalLocationKey) as CFPropertyList?)
        write("show-thumbnail", defaults.object(forKey: originalThumbnailKey) as CFPropertyList?)
        defaults.removeObject(forKey: savedKey)
        defaults.removeObject(forKey: originalLocationKey)
        defaults.removeObject(forKey: originalThumbnailKey)
        purge(olderThan: 0)
    }

    /// Delete the files macOS wrote into the private folder (it writes them within ~0.5 s of a
    /// capture once the thumbnail is off, so a short delay after each session is enough).
    func purge(olderThan seconds: TimeInterval) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: capturesFolder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for url in items {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if Date().timeIntervalSince(modified) >= seconds { try? fm.removeItem(at: url) }
        }
    }

    /// Names of the files in the private folder now, so the one macOS writes next can be told apart.
    func fileNames() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: capturesFolder.path)) ?? [])
    }

    /// The screenshot macOS writes into the private folder for a capture that just happened: the
    /// first file not in `before` that decodes as an image and has stopped growing. nil when none
    /// arrives within `timeout` (e.g. the shot went to the clipboard).
    func awaitNewImage(notIn before: Set<String>, timeout: TimeInterval, completion: @escaping (CGImage?) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastSize: [String: Int] = [:]
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [capturesFolder] timer in
            MainActor.assumeIsolated {
                for name in self.fileNames().subtracting(before).sorted() where !name.hasPrefix(".") {
                    let url = capturesFolder.appendingPathComponent(name)
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    defer { lastSize[name] = size }
                    guard size > 0, lastSize[name] == size,
                          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          CGImageSourceGetStatus(source) == .statusComplete,
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                    timer.invalidate()
                    completion(image)
                    return
                }
                if Date() >= deadline {
                    timer.invalidate()
                    completion(nil)
                }
            }
        }
    }

    private func read(_ key: String) -> Any? {
        return CFPreferencesCopyAppValue(key as CFString, domain)
    }

    private func write(_ key: String, _ value: CFPropertyList?) {
        CFPreferencesSetAppValue(key as CFString, value, domain)
        CFPreferencesAppSynchronize(domain)
    }
}
