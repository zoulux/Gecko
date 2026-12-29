import AppKit
import Foundation

public enum GeckoLogLevel: String, CaseIterable, Codable, Sendable {
    case off = "off"
    case normal = "normal"
    case verbose = "verbose"
    case debug = "debug"

    public var displayName: String {
        switch self {
        case .off: return tr("关闭", "Off")
        case .normal: return tr("普通", "Normal")
        case .verbose: return tr("详细", "Verbose")
        case .debug: return tr("调试", "Debug")
        }
    }

    private var rank: Int {
        switch self {
        case .off: return 0
        case .normal: return 1
        case .verbose: return 2
        case .debug: return 3
        }
    }

    public func allows(_ messageLevel: GeckoLogLevel) -> Bool {
        guard self != .off else { return false }
        return self.rank >= messageLevel.rank
    }
}

public final class GeckoLogger: @unchecked Sendable {
    public static let shared = GeckoLogger()

    private let queue = DispatchQueue(label: "com.gecko.logger", qos: .utility)
    private let maxLogFileBytes: UInt64 = 5 * 1024 * 1024
    public var currentLevel: GeckoLogLevel = .normal

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return df
    }()

    public var baseDirectoryURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".gecko", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var logFileURL: URL {
        baseDirectoryURL.appendingPathComponent("gecko.log")
    }

    private init() {
        let url = logFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            try? "=== Gecko Log Initialized ===\n".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    public func setLevel(_ newLevel: GeckoLogLevel) {
        let oldLevel = currentLevel
        if oldLevel != newLevel {
            writeRawLine(
                "日志级别变更为: \(newLevel.displayName) (\(newLevel.rawValue))",
                levelTag: "INFO",
                category: "Config"
            )
        }
        currentLevel = newLevel
    }

    public func log(_ message: String, level: GeckoLogLevel = .normal, category: String = "App") {
        guard currentLevel.allows(level) else { return }
        writeRawLine(message, levelTag: level.rawValue.uppercased(), category: category)
    }

    private func writeRawLine(_ message: String, levelTag: String, category: String) {
        let url = logFileURL
        let maxBytes = maxLogFileBytes
        let now = Date()
        queue.async { [dateFormatter] in
            let ts = dateFormatter.string(from: now)
            let line = "[\(ts)] [\(levelTag)] [\(category)] \(message)\n"

            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = (attrs[.size] as? NSNumber)?.uint64Value,
               size > maxBytes {
                let backup = url.deletingLastPathComponent().appendingPathComponent("gecko.prev.log")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.moveItem(at: url, to: backup)
            }

            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                if let data = line.data(using: .utf8) {
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    public func flushAndOpenLogFile() {
        let url = logFileURL
        queue.sync {
            if !FileManager.default.fileExists(atPath: url.path) {
                try? "=== Gecko Log ===\n".write(to: url, atomically: true, encoding: .utf8)
            }
        }
        NSWorkspace.shared.open(url)
    }

    public func openLogFile() {
        flushAndOpenLogFile()
    }
}
