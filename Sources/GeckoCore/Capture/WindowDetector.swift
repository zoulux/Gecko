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
    public struct WindowCandidate: Equatable {
        public let rect: NSRect
        public let ownerName: String
        public let title: String
        public let bundleID: String
        public let pid: pid_t
        public let layer: Int

        public init(
            rect: NSRect,
            ownerName: String,
            title: String,
            bundleID: String = "",
            pid: pid_t = 0,
            layer: Int = 0
        ) {
            self.rect = rect
            self.ownerName = ownerName
            self.title = title
            self.bundleID = bundleID
            self.pid = pid
            self.layer = layer
        }
    }

    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.screencaptureui",
        "com.apple.dock",
        "com.apple.wallpaper.agent",
        "com.apple.WindowManager",
        "com.apple.CursorUIViewService",
        "com.apple.TextInputMenuAgent",
        "com.apple.TextInputSwitcher",
        "com.apple.universalAccessAuthWarn"
    ]

    private static let ignoredOwnerNames: Set<String> = [
        "截屏",
        "Screenshot",
        "screencaptureui",
        "程序坞",
        "Dock",
        "墙纸",
        "Wallpaper",
        "WindowManager",
        "CursorUIViewService",
        "TextInputMenuAgent",
        "TextInputSwitcher"
    ]

    private let windows: [WindowCandidate]
    private let screenFrames: [NSRect]
    private let primaryHeight: CGFloat
    private var dockPID: pid_t?
    private var preparedAXApps: [pid_t: AXUIElement] = [:]
    private var activatedManualAXPIDs: Set<pid_t> = []
    private struct HierarchyQueryCacheKey: Equatable {
        let qx: Int
        let qy: Int
        let screenFrame: NSRect
        let detectWindows: Bool
        let detectUIElements: Bool
    }
    private var lastHierarchyKey: HierarchyQueryCacheKey?
    private var lastHierarchyResult: [DetectedRegion] = []
    private var cachedWindowAXSubtrees: [String: [DetectedRegion]] = [:]

    public var windowCount: Int { windows.count }

    /// Deterministic filter rejecting invisible full-screen system daemon overlays (e.g. `截屏` layer=24, `程序坞` layer=20,
    /// `Wallpaper`, `WindowManager`, and any `layer > 0` full-screen backdrop/watermark overlay) while keeping all normal
    /// `layer == 0` app windows, floating panels/popovers/menus, and thin system Menu Bar strips.
    public static func shouldIncludeWindow(
        ownerName: String,
        title: String,
        bundleID: String,
        layer: Int,
        alpha: Double,
        appKitRect: NSRect,
        screenFrames: [NSRect]
    ) -> Bool {
        guard alpha > 0.02, appKitRect.width >= 16, appKitRect.height >= 16 else {
            return false
        }
        guard layer >= 0 && layer <= 105 else {
            return false
        }
        if !bundleID.isEmpty && ignoredBundleIDs.contains(bundleID) {
            return false
        }
        if !ownerName.isEmpty && ignoredOwnerNames.contains(ownerName) {
            return false
        }
        if ownerName == "Window Server" {
            // Keep only thin top Menu Bar strips; reject full-screen desktop/backdrop surfaces.
            return title == "Menubar" || appKitRect.height <= 48
        }
        if layer > 0 && isFullScreenOverlayRect(appKitRect, screenFrames: screenFrames) {
            return false
        }
        return true
    }

    public static func isFullScreenOverlayRect(_ rect: NSRect, screenFrames: [NSRect]) -> Bool {
        screenFrames.contains { screen in
            guard screen.width > 0, screen.height > 0 else { return false }
            let inter = rect.intersection(screen)
            guard !inter.isNull else { return false }
            return inter.width >= screen.width * 0.94 && inter.height >= screen.height * 0.94
        }
    }

    /// Testable initializer with pre-built window candidates.
    public init(
        candidates: [WindowCandidate],
        screenFrames: [NSRect],
        primaryHeight: CGFloat = 900.0
    ) {
        self.windows = candidates
        self.screenFrames = screenFrames
        self.primaryHeight = primaryHeight
        self.dockPID = nil
    }

    public init(
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        includedOwnWindowIDs: Set<CGWindowID> = [],
        warmUpAccessibility: Bool = false
    ) {
        let screens = NSScreen.screens.map(\.frame)
        self.screenFrames = screens
        self.primaryHeight = CoordinateConverter.primaryScreenHeight

        var bundleCache: [pid_t: String] = [:]
        var entries: [WindowCandidate] = []
        var detectedDockPID: pid_t?

        if let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            for info in infoList {
                let winNum = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
                let isIncludedOwnPin = (winNum > 0 && includedOwnWindowIDs.contains(winNum))

                guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                      (pid != excludingPID || isIncludedOwnPin) else { continue }

                let owner = isIncludedOwnPin
                    ? tr("贴图", "Pinned Image")
                    : ((info[kCGWindowOwnerName as String] as? String) ?? "")
                let title = isIncludedOwnPin
                    ? ""
                    : ((info[kCGWindowName as String] as? String) ?? "")
                let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
                let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0

                let bundleID: String
                if isIncludedOwnPin {
                    bundleID = ""
                } else if let cached = bundleCache[pid] {
                    bundleID = cached
                } else {
                    let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                    bundleCache[pid] = resolved
                    bundleID = resolved
                }

                if !isIncludedOwnPin && (bundleID == "com.apple.dock" || owner == "程序坞" || owner == "Dock") {
                    detectedDockPID = pid
                }

                guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let cgRect = CGRect(dictionaryRepresentation: boundsDict) else { continue }

                let appKitRect = CoordinateConverter.cgRectToAppKit(cgRect, primaryHeight: primaryHeight)

                if isIncludedOwnPin {
                    guard alpha > 0.02, appKitRect.width >= 12, appKitRect.height >= 12 else { continue }
                    // Store `pid: 0` so Accessibility element probing never sends synchronous self-IPC to Gecko's own MainActor!
                    entries.append(
                        WindowCandidate(
                            rect: appKitRect,
                            ownerName: owner,
                            title: title,
                            bundleID: "",
                            pid: 0,
                            layer: layer
                        )
                    )
                    continue
                }

                guard Self.shouldIncludeWindow(
                    ownerName: owner,
                    title: title,
                    bundleID: bundleID,
                    layer: layer,
                    alpha: alpha,
                    appKitRect: appKitRect,
                    screenFrames: screens
                ) else {
                    continue
                }

                entries.append(
                    WindowCandidate(
                        rect: appKitRect,
                        ownerName: owner,
                        title: title,
                        bundleID: bundleID,
                        pid: pid,
                        layer: layer
                    )
                )
            }
        }

        self.windows = entries
        self.dockPID = detectedDockPID

        // Wake up dormant Chromium / Electron Accessibility trees (`Orca`, `Chrome`, `如流`, `VS Code`, etc.)
        // while ScreenCaptureKit is taking the display snapshot so inner UI controls are ready on frame 1!
        if warmUpAccessibility && AXIsProcessTrusted() {
            var warmedCount = 0
            for entry in entries where entry.layer == 0 && entry.pid > 0 {
                if !activatedManualAXPIDs.contains(entry.pid) {
                    _ = preparedAXApplication(for: entry.pid, activateManualAX: true)
                    warmedCount += 1
                    if warmedCount >= 6 { break }
                }
            }
        }
    }

    private func preparedAXApplication(for pid: pid_t, activateManualAX: Bool) -> AXUIElement {
        let appAX: AXUIElement
        if let existing = preparedAXApps[pid] {
            appAX = existing
        } else {
            let created = AXUIElementCreateApplication(pid)
            // Prevent any busy/hung background app from ever stalling mouse movement on MainActor!
            AXUIElementSetMessagingTimeout(created, 0.06)
            preparedAXApps[pid] = created
            appAX = created
        }

        if activateManualAX && !activatedManualAXPIDs.contains(pid) {
            activatedManualAXPIDs.insert(pid)
            AXUIElementSetAttributeValue(appAX, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appAX, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        return appAX
    }

    /// Respects `截屏 -> 行为`: `autoDetectWindows` and `autoDetectUIElements`.
    /// Returns fine-to-coarse regions `[innermost UI control, ..., parent panel, top window, enclosing window, full screen]`.
    public func hierarchy(
        at globalAppKitPoint: NSPoint,
        on screenFrame: NSRect,
        detectWindows: Bool = true,
        detectUIElements: Bool = false
    ) -> [DetectedRegion] {
        guard detectWindows else {
            return [DetectedRegion(rect: screenFrame, label: "全屏")]
        }

        // Quantize to 2pt cell so 120Hz micro-jitter never issues redundant synchronous AX IPC calls
        let cacheKey = HierarchyQueryCacheKey(
            qx: Int(floor(globalAppKitPoint.x * 0.5)),
            qy: Int(floor(globalAppKitPoint.y * 0.5)),
            screenFrame: screenFrame,
            detectWindows: detectWindows,
            detectUIElements: detectUIElements
        )
        if lastHierarchyKey == cacheKey, !lastHierarchyResult.isEmpty {
            return lastHierarchyResult
        }

        var regions: [DetectedRegion] = []
        let matchingWindows = windows.filter { $0.rect.contains(globalAppKitPoint) }
        let topWindow = matchingWindows.first

        if let win = topWindow {
            let winClipped = win.rect.intersection(screenFrame)
            if !winClipped.isNull, winClipped.width >= 12, winClipped.height >= 12 {
                if detectUIElements && AXIsProcessTrusted() && win.pid > 0 {
                    let axRegions = detectAXElements(
                        in: win,
                        winClipped: winClipped,
                        at: globalAppKitPoint
                    )
                    for item in axRegions {
                        appendUniqueRegion(item, into: &regions)
                    }
                }

                let winLabel = Self.windowDisplayLabel(ownerName: win.ownerName, title: win.title)
                appendUniqueRegion(
                    DetectedRegion(rect: winClipped.integral, label: winLabel),
                    into: &regions
                )

                // Include strictly larger enclosing windows behind `topWindow` for smooth mouse-wheel outward stepping
                for backWin in matchingWindows.dropFirst() {
                    let backClipped = backWin.rect.intersection(screenFrame)
                    guard !backClipped.isNull, backClipped.width >= 16, backClipped.height >= 16 else { continue }
                    let lastArea = (regions.last?.rect.width ?? 0) * (regions.last?.rect.height ?? 0)
                    let backArea = backClipped.width * backClipped.height
                    if backArea > lastArea + 600 {
                        let backLabel = Self.windowDisplayLabel(ownerName: backWin.ownerName, title: backWin.title)
                        appendUniqueRegion(
                            DetectedRegion(rect: backClipped.integral, label: backLabel),
                            into: &regions
                        )
                    }
                }
            }
        } else if AXIsProcessTrusted(), let dockPID = self.dockPID {
            // Cursor is over bare desktop or exposed Dock strip where Dock's full-screen CGWindow was filtered out.
            let dockRegions = detectDockElements(
                dockPID: dockPID,
                at: globalAppKitPoint,
                on: screenFrame
            )
            for item in dockRegions {
                appendUniqueRegion(item, into: &regions)
            }
        }

        let fullScreenRegion = DetectedRegion(rect: screenFrame, label: "全屏")
        appendUniqueRegion(fullScreenRegion, into: &regions)
        lastHierarchyKey = cacheKey
        lastHierarchyResult = regions
        return regions
    }

    // MARK: - Accessibility UI Element Hit-Testing

    private func detectAXElements(
        in win: WindowCandidate,
        winClipped: NSRect,
        at globalAppKitPoint: NSPoint
    ) -> [DetectedRegion] {
        let appAX = preparedAXApplication(for: win.pid, activateManualAX: true)
        let cgPoint = CoordinateConverter.appKitPointToCG(globalAppKitPoint, primaryHeight: primaryHeight)
        var candidates: [DetectedRegion] = []

        // 1. Primary hit-test via `AXUIElementCopyElementAtPosition` + ancestor chain walk
        var hitElement: AXUIElement?
        if AXUIElementCopyElementAtPosition(appAX, Float(cgPoint.x), Float(cgPoint.y), &hitElement) == .success,
           let startElem = hitElement {
            var current: AXUIElement? = startElem
            var depth = 0
            while let elem = current, depth < 24 {
                let rawRole = Self.axRawRole(elem)
                if rawRole == (kAXApplicationRole as String) {
                    break
                }
                if let axRect = Self.axElementAppKitRect(elem, primaryHeight: primaryHeight) {
                    let clipped = axRect.intersection(winClipped)
                    if !clipped.isNull,
                       clipped.contains(globalAppKitPoint),
                       clipped.width >= 8,
                       clipped.height >= 8,
                       !Self.nearlyEqual(clipped.integral, winClipped.integral, tolerance: 4.0) {
                        let role = Self.axRoleDisplay(elem) ?? "UI 元素"
                        let label = win.ownerName.isEmpty ? role : "\(win.ownerName) · \(role)"
                        candidates.append(DetectedRegion(rect: clipped.integral, label: label))
                    }
                }
                if rawRole == (kAXWindowRole as String) {
                    break
                }
                current = Self.axParent(elem)
                depth += 1
            }
        }

        // 2. Spatially-pruned `kAXWindowsAttribute` tree fallback if position hit-test returned no inner controls
        //    (e.g. when target app is inactive underneath Gecko's full-screen snip overlay).
        //    Since the snip snapshot is frozen, cache each window's extracted AX controls once per session!
        if candidates.isEmpty {
            let winKey = "\(win.pid)_\(Int(win.rect.minX))_\(Int(win.rect.minY))_\(Int(win.rect.width))_\(Int(win.rect.height))"
            let allControls: [DetectedRegion]
            if let cached = cachedWindowAXSubtrees[winKey] {
                allControls = cached
            } else {
                let fetched = collectAllAXTreeControls(appAX: appAX, win: win, winClipped: winClipped)
                cachedWindowAXSubtrees[winKey] = fetched
                allControls = fetched
            }
            candidates = allControls.filter { $0.rect.contains(globalAppKitPoint) }
        }

        // Sort strictly from finest control to coarsest container
        candidates.sort { ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height) }

        var deduplicated: [DetectedRegion] = []
        for item in candidates {
            appendUniqueRegion(item, into: &deduplicated)
        }
        return deduplicated
    }

    private func collectAllAXTreeControls(
        appAX: AXUIElement,
        win: WindowCandidate,
        winClipped: NSRect
    ) -> [DetectedRegion] {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appAX, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement],
              !axWindows.isEmpty else {
            return []
        }

        let targetAXWindow: AXUIElement? = axWindows.first(where: { elem in
            guard let r = Self.axElementAppKitRect(elem, primaryHeight: primaryHeight) else { return false }
            return Self.nearlyEqual(r, win.rect, tolerance: 16.0)
        }) ?? axWindows.first(where: { elem in
            guard let r = Self.axElementAppKitRect(elem, primaryHeight: primaryHeight) else { return false }
            return !r.intersection(winClipped).isNull
        })

        guard let rootWindow = targetAXWindow else { return [] }

        var collected: [DetectedRegion] = []
        var visited = 0
        let maxVisited = 240

        func visit(_ element: AXUIElement, depth: Int) {
            guard visited < maxVisited, depth <= 16 else { return }
            visited += 1

            if let r = Self.axElementAppKitRect(element, primaryHeight: primaryHeight) {
                let clipped = r.intersection(winClipped)
                guard !clipped.isNull else { return }
                if depth > 0,
                   clipped.width >= 8,
                   clipped.height >= 8,
                   !Self.nearlyEqual(clipped.integral, winClipped.integral, tolerance: 4.0) {
                    let role = Self.axRoleDisplay(element) ?? "UI 元素"
                    let label = win.ownerName.isEmpty ? role : "\(win.ownerName) · \(role)"
                    collected.append(DetectedRegion(rect: clipped.integral, label: label))
                }
            }

            let children = Self.axChildren(of: element)
            for child in children {
                if visited >= maxVisited { break }
                visit(child, depth: depth + 1)
            }
        }

        visit(rootWindow, depth: 0)
        return collected
    }

    private func detectDockElements(
        dockPID: pid_t,
        at globalAppKitPoint: NSPoint,
        on screenFrame: NSRect
    ) -> [DetectedRegion] {
        let dockAX = preparedAXApplication(for: dockPID, activateManualAX: false)
        let cgPoint = CoordinateConverter.appKitPointToCG(globalAppKitPoint, primaryHeight: primaryHeight)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(dockAX, Float(cgPoint.x), Float(cgPoint.y), &hitElement) == .success,
              let startElem = hitElement else {
            return []
        }

        var items: [DetectedRegion] = []
        var current: AXUIElement? = startElem
        var depth = 0
        while let elem = current, depth < 10 {
            let rawRole = Self.axRawRole(elem)
            if rawRole == (kAXApplicationRole as String) { break }
            if let axRect = Self.axElementAppKitRect(elem, primaryHeight: primaryHeight) {
                let clipped = axRect.intersection(screenFrame)
                if !clipped.isNull,
                   clipped.contains(globalAppKitPoint),
                   clipped.width >= 12,
                   clipped.height >= 12,
                   !Self.isFullScreenOverlayRect(clipped, screenFrames: [screenFrame]) {
                    let title = Self.axTitle(elem)
                    let role = Self.axRoleDisplay(elem) ?? "程序坞"
                    let label = (title != nil && !title!.isEmpty) ? "程序坞 — \(title!)" : "程序坞 · \(role)"
                    items.append(DetectedRegion(rect: clipped.integral, label: label))
                }
            }
            current = Self.axParent(elem)
            depth += 1
        }
        items.sort { ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height) }
        return items
    }

    // MARK: - Utilities

    private func appendUniqueRegion(_ candidate: DetectedRegion, into list: inout [DetectedRegion]) {
        if !list.contains(where: { Self.nearlyEqual($0.rect, candidate.rect) }) {
            list.append(candidate)
        }
    }

    private static func windowDisplayLabel(ownerName: String, title: String) -> String {
        if title.isEmpty {
            return ownerName.isEmpty ? "窗口" : ownerName
        }
        if ownerName.isEmpty || ownerName == title {
            return title
        }
        return "\(ownerName) — \(title)"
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

    private static func axChildren(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXVisibleChildrenAttribute as CFString, &value) == .success,
           let visible = value as? [AXUIElement], !visible.isEmpty {
            return visible
        }
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
           let all = value as? [AXUIElement] {
            return all
        }
        return []
    }

    private static func axRawRole(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success,
           let role = value as? String, !role.isEmpty {
            return role
        }
        return nil
    }

    private static func axTitle(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value) == .success,
           let title = value as? String, !title.isEmpty {
            return title
        }
        return nil
    }

    private static func axRoleDisplay(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleDescriptionAttribute as CFString, &value) == .success,
           let desc = value as? String, !desc.isEmpty {
            return desc
        }
        return axRawRole(element)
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
