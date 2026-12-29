import AppKit
import Foundation

/// Automatically moves `Gecko.app` into `/Applications/Gecko.app` (or `~/Applications/Gecko.app` if `/Applications`
/// is not writable) whenever launched from another folder (such as `~/Downloads`, `~/Desktop`, or `dist/`),
/// then seamlessly relaunches from `/Applications/Gecko.app`.
public enum AppRelocator {
    private static let relocatedEnvFlag = "GECKO_RELOCATED_ONCE"

    public static func isInApplicationsFolder(_ bundleURL: URL) -> Bool {
        let standardized = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rawPath = bundleURL.standardizedFileURL.path
        let userApps = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path

        for candidate in [standardized, rawPath] {
            if candidate.hasPrefix("/Applications/") ||
               candidate.hasPrefix("/System/Volumes/Data/Applications/") ||
               candidate.hasPrefix(userApps + "/") ||
               candidate.contains("/Caskroom/") ||
               candidate.contains("/Cellar/") {
                return true
            }
        }
        return false
    }

    /// Returns `true` if relocation was triggered (caller should immediately return; process is exiting to relaunch).
    @MainActor
    public static func relocateToApplicationsIfNeeded() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env[relocatedEnvFlag] == "1" || env["GECKO_DISABLE_AUTO_MOVE"] == "1" {
            return false
        }

        let bundleURL = Bundle.main.bundleURL
        // Only relocate actual `.app` bundles (never CLI test runners or helper binaries)
        guard bundleURL.pathExtension.lowercased() == "app" else {
            return false
        }
        guard !isInApplicationsFolder(bundleURL) else {
            return false
        }

        let fm = FileManager.default
        let appBundleName = bundleURL.lastPathComponent // "Gecko.app"
        let systemAppsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let targetDir: URL
        if fm.isWritableFile(atPath: systemAppsDir.path) {
            targetDir = systemAppsDir
        } else {
            let userAppsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try? fm.createDirectory(at: userAppsDir, withIntermediateDirectories: true)
            targetDir = userAppsDir
        }

        let destURL = targetDir.appendingPathComponent(appBundleName, isDirectory: true)

        do {
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }

            // Move when source directory is writable (Downloads / Desktop / dist); copy when on read-only DMG.
            let parentDir = bundleURL.deletingLastPathComponent().path
            if fm.isWritableFile(atPath: parentDir) {
                try fm.moveItem(at: bundleURL, to: destURL)
            } else {
                try fm.copyItem(at: bundleURL, to: destURL)
            }

            // Strip macOS quarantine attribute if present so relaunch never stalls
            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-dr", "com.apple.quarantine", destURL.path]
            try? xattr.run()
            xattr.waitUntilExit()

            GeckoLogger.shared.log(
                "已自动将应用移动至应用程序目录: \(bundleURL.path) -> \(destURL.path)",
                level: .normal,
                category: "App"
            )

            // Spawn detached watcher that waits for current PID to exit, then opens `/Applications/Gecko.app`
            let pid = ProcessInfo.processInfo.processIdentifier
            let relauncher = Process()
            relauncher.executableURL = URL(fileURLWithPath: "/bin/sh")
            relauncher.arguments = [
                "-c",
                "while kill -0 \(pid) 2>/dev/null; do sleep 0.05; done; GECKO_RELOCATED_ONCE=1 /usr/bin/open \"$1\"",
                "gecko-relocate",
                destURL.path
            ]
            try relauncher.run()
            exit(0)
        } catch {
            GeckoLogger.shared.log(
                "自动移动到应用程序目录失败，继续原位运行: \(error.localizedDescription)",
                level: .normal,
                category: "App"
            )
            return false
        }
    }
}
