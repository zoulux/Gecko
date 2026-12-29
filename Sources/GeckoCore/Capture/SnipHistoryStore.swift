import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Spools historical full-screen screenshots asynchronously to a per-process temporary file on disk
/// and immediately drops the in-memory `CGImage` (`24~60 MB` each), reducing idle RAM of 20 history
/// records from `~480 MB` to `0 bytes` while keeping `,` / `.` replay instant.
public final class SnipHistoryImageStorage: @unchecked Sendable {
    private static let ioQueue = DispatchQueue(label: "com.gecko.snip.history.io", qos: .utility)

    private static let sessionDirectory: URL = {
        let baseTmp = FileManager.default.temporaryDirectory
        // Sweep any leftover history directories from exited processes
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: baseTmp.path) {
            for name in entries where name.hasPrefix("gecko_snip_history_") {
                let pidStr = name.replacingOccurrences(of: "gecko_snip_history_", with: "")
                if let oldPID = pid_t(pidStr), oldPID != ProcessInfo.processInfo.processIdentifier {
                    if kill(oldPID, 0) != 0 && errno == ESRCH {
                        try? FileManager.default.removeItem(at: baseTmp.appendingPathComponent(name))
                    }
                }
            }
        }
        let dir = baseTmp.appendingPathComponent("gecko_snip_history_\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private final class CancellationToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled: Bool = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var transientInMemoryImage: CGImage?
    private let cancelToken = CancellationToken()

    public var hasReleasedInMemoryImage: Bool {
        lock.lock()
        defer { lock.unlock() }
        return transientInMemoryImage == nil
    }

    public init(id: UUID, cgImage: CGImage) {
        let url = Self.sessionDirectory.appendingPathComponent("\(id.uuidString).png")
        let token = self.cancelToken
        self.fileURL = url
        self.transientInMemoryImage = cgImage

        Self.ioQueue.async { [weak self] in
            // Skip encoding altogether if this history record was already evicted/cleared under rapid snip spam!
            guard !token.isCancelled, self != nil else { return }
            if Self.writePNG(cgImage, to: url) {
                if token.isCancelled {
                    try? FileManager.default.removeItem(at: url)
                } else {
                    self?.releaseTransientMemory()
                }
            }
        }
    }

    private func releaseTransientMemory() {
        lock.lock()
        transientInMemoryImage = nil
        lock.unlock()
    }

    public func loadCGImage() -> CGImage? {
        lock.lock()
        if let inMem = transientInMemoryImage {
            lock.unlock()
            return inMem
        }
        lock.unlock()

        guard FileManager.default.fileExists(atPath: fileURL.path),
              let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    public static func flushPendingWrites() {
        ioQueue.sync {}
    }

    private static func writePNG(_ cgImage: CGImage, to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        return CGImageDestinationFinalize(dest)
    }

    deinit {
        let url = fileURL
        cancelToken.cancel()
        // Dispatch cleanup onto the same serial `ioQueue` so deletion strictly follows any in-flight write!
        Self.ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

public struct SnipHistoryRecord {
    public let id: UUID
    public let timestamp: Date
    public let displayID: CGDirectDisplayID
    public let screenFrame: NSRect
    public let scaleFactor: CGFloat
    public let imageStorage: SnipHistoryImageStorage
    public let selectionGlobalRect: NSRect
    public let annotations: [AnnotationItem]

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        displayID: CGDirectDisplayID,
        screenFrame: NSRect,
        scaleFactor: CGFloat,
        fullScreenCGImage: CGImage,
        selectionGlobalRect: NSRect,
        annotations: [AnnotationItem]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.scaleFactor = scaleFactor
        self.imageStorage = SnipHistoryImageStorage(id: id, cgImage: fullScreenCGImage)
        self.selectionGlobalRect = selectionGlobalRect
        self.annotations = annotations
    }

    public func loadFullScreenCGImage() -> CGImage? {
        imageStorage.loadCGImage()
    }
}

/// Manages Snipaste's `,` / `.` snip history records (up to `maxHistoryRecords`)
/// and historical selection rectangles (up to `maxHistoryRegions` with optional loop).
public final class SnipHistoryStore {
    public static let shared = SnipHistoryStore()

    public private(set) var records: [SnipHistoryRecord] = []
    public private(set) var regions: [NSRect] = []
    private var regionCursor: Int = -1

    public init() {}

    public func pushRecord(_ record: SnipHistoryRecord, maxRecords: Int) {
        guard maxRecords > 0 else {
            records.removeAll()
            return
        }
        records.append(record)
        if records.count > maxRecords {
            records.removeFirst(records.count - maxRecords)
        }
    }

    public func pushRegion(_ rect: NSRect, maxRegions: Int) {
        guard maxRegions > 0, rect.width >= 2, rect.height >= 2 else { return }
        if let last = regions.last, last.equalTo(rect) {
            regionCursor = regions.count - 1
            return
        }
        regions.append(rect)
        if regions.count > maxRegions {
            regions.removeFirst(regions.count - maxRegions)
        }
        regionCursor = regions.count - 1
    }

    public var latestRegion: NSRect? {
        regions.last
    }

    public func clearAll() {
        records.removeAll()
        regions.removeAll()
        regionCursor = -1
    }

    public func stepRegion(backward: Bool, loop: Bool) -> NSRect? {
        guard !regions.isEmpty else { return nil }
        if regionCursor < 0 || regionCursor >= regions.count {
            regionCursor = regions.count - 1
            return regions[regionCursor]
        }
        if backward {
            if regionCursor > 0 {
                regionCursor -= 1
            } else if loop {
                regionCursor = regions.count - 1
            }
        } else {
            if regionCursor + 1 < regions.count {
                regionCursor += 1
            } else if loop {
                regionCursor = 0
            }
        }
        return regions[regionCursor]
    }
}
