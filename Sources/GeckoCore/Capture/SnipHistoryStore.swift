import AppKit
import CoreGraphics
import Foundation

public struct SnipHistoryRecord {
    public let id: UUID
    public let timestamp: Date
    public let displayID: CGDirectDisplayID
    public let screenFrame: NSRect
    public let scaleFactor: CGFloat
    public let fullScreenCGImage: CGImage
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
        self.fullScreenCGImage = fullScreenCGImage
        self.selectionGlobalRect = selectionGlobalRect
        self.annotations = annotations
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
