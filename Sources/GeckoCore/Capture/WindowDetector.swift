import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct DetectedRegion: Equatable {
    public let rect: NSRect
    public let label: String

    public init(rect: NSRect, label: String) {
        self.rect = rect
        self.label = label
    }
}

public final class WindowDetector {
    private struct WindowEntry {
        let rect: NSRect
        let ownerName: String
        let title: String
        let pid: pid_t
    }

    private let windows: [WindowEntry]
    private let primaryHeight: CGFloat

    public init(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.primaryHeight = CoordinateConverter.primaryScreenHeight

        var entries: [WindowEntry] = []
        if let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            for info in infoList {
                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                      pid != excludingPID else { continue }

                let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                guard layer >= 0 && layer <= 100 else { continue }

                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
                guard alpha > 0.02 else { continue }

                guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                      cgRect.width >= 16, cgRect.height >= 16 else { continue }

                let owner = (info[kCGWindowOwnerName as String] as? String) ?? ""
                let title = (info[kCGWindowName as String] as? String) ?? ""
                let appKitRect = CoordinateConverter.cgRectToAppKit(cgRect, primaryHeight: primaryHeight)

                entries.append(WindowEntry(rect: appKitRect, ownerName: owner, title: title, pid: pid))
            }
        }
        self.windows = entries
    }

    /// Respects `截屏 -> 行为`: `autoDetectWindows` and `autoDetectUIElements`.
    public func hierarchy(
        at globalAppKitPoint: NSPoint,
        on screenFrame: NSRect,
        detectWindows: Bool = true,
        detectUIElements: Bool = false
    ) -> [DetectedRegion] {
        guard detectWindows else {
            return [DetectedRegion(rect: screenFrame, label: "全屏")]
        }

        var regions: [DetectedRegion] = []
        let topWindow = windows.first { $0.rect.contains(globalAppKitPoint) }

        if detectUIElements, AXIsProcessTrusted(), let win = topWindow {
            let cgPoint = CoordinateConverter.appKitPointToCG(globalAppKitPoint, primaryHeight: primaryHeight)
            let appAX = AXUIElementCreateApplication(win.pid)
            var hitElement: AXUIElement?
            if AXUIElementCopyElementAtPosition(appAX, Float(cgPoint.x), Float(cgPoint.y), &hitElement) == .success,
               let startElem = hitElement {
                var current: AXUIElement? = startElem
                var depth = 0
                while let elem = current, depth < 10 {
                    if let axRect = Self.axElementAppKitRect(elem, primaryHeight: primaryHeight) {
                        let clipped = axRect.intersection(win.rect).intersection(screenFrame)
                        if !clipped.isNull, clipped.width >= 10, clipped.height >= 10 {
                            let role = Self.axRole(elem) ?? "UI 元素"
                            let candidate = DetectedRegion(
                                rect: clipped.integral,
                                label: win.ownerName.isEmpty ? role : "\(win.ownerName) · \(role)"
                            )
                            if !regions.contains(where: { Self.nearlyEqual($0.rect, candidate.rect) }) {
                                regions.append(candidate)
                            }
                        }
                    }
                    current = Self.axParent(elem)
                    depth += 1
                }
            }
        }

        if let win = topWindow {
            let clipped = win.rect.intersection(screenFrame)
            if !clipped.isNull, clipped.width >= 12, clipped.height >= 12 {
                let label = win.title.isEmpty ? win.ownerName : "\(win.ownerName) — \(win.title)"
                let winRegion = DetectedRegion(rect: clipped.integral, label: label)
                if !regions.contains(where: { Self.nearlyEqual($0.rect, winRegion.rect) }) {
                    regions.append(winRegion)
                }
            }
        }

        let fullScreenRegion = DetectedRegion(rect: screenFrame, label: "全屏")
        if !regions.contains(where: { Self.nearlyEqual($0.rect, fullScreenRegion.rect) }) {
            regions.append(fullScreenRegion)
        }
        return regions
    }

    private static func nearlyEqual(_ a: NSRect, _ b: NSRect, tolerance: CGFloat = 3.0) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }

    private static func axParent(_ element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let unwrapped = value,
              CFGetTypeID(unwrapped) == AXUIElementGetTypeID() else {
            return nil
        }
        return (unwrapped as! AXUIElement)
    }

    private static func axRole(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleDescriptionAttribute as CFString, &value) == .success,
           let desc = value as? String, !desc.isEmpty {
            return desc
        }
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success,
           let role = value as? String, !role.isEmpty {
            return role
        }
        return nil
    }

    private static func axElementAppKitRect(_ element: AXUIElement, primaryHeight: CGFloat) -> NSRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CoordinateConverter.cgRectToAppKit(CGRect(origin: origin, size: size), primaryHeight: primaryHeight)
    }
}
