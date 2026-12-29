import AppKit
import Carbon
import Combine
import Foundation

public enum HotkeyAction: UInt32, CaseIterable {
    case snip = 1
    case snipAndCopy = 2
    case customSnip = 3
    case pin = 4
    case toggleAllPins = 5
    case switchPinGroup = 6
    case toggleClickThrough = 7
}

public final class HotkeyManager: ObservableObject {
    public static let shared = HotkeyManager()

    public var onAction: ((HotkeyAction) -> Void)?
    /// Tracks whether each enabled global hotkey successfully registered with macOS Carbon (drives the green ✅ indicator).
    @Published public private(set) var registrationStatus: [HotkeyAction: Bool] = [:]
    @Published public private(set) var areHotkeysDisabled: Bool = false

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [HotkeyAction: EventHotKeyRef] = [:]
    private var transientEscapeRef: EventHotKeyRef?
    private var onTransientEscape: (() -> Void)?
    private let transientEscapeID: UInt32 = 999

    private var transientLongShotRefs: [UInt32: EventHotKeyRef] = [:]
    private var transientLongShotHandlers: [UInt32: () -> Void] = [:]
    private let signature: OSType = 0x4745434B // 'GECK'

    private init() {
        installCarbonHandlerIfNeeded()
    }

    public func setHotkeysDisabled(_ disabled: Bool, prefs: AppPreferences = .shared) {
        areHotkeysDisabled = disabled
        if disabled {
            unregisterAll()
        } else {
            registerAll(from: prefs)
        }
    }

    public func registerAll(from prefs: AppPreferences = .shared) {
        unregisterAll()
        guard !areHotkeysDisabled else { return }
        let c = prefs.config
        register(action: .snip, binding: c.snipHotkey)
        register(action: .snipAndCopy, binding: c.snipAndCopyHotkey)
        register(action: .customSnip, binding: c.customSnipHotkey)
        register(action: .pin, binding: c.pinHotkey)
        register(action: .toggleAllPins, binding: c.togglePinsHotkey)
        register(action: .switchPinGroup, binding: c.switchPinGroupHotkey)
        register(action: .toggleClickThrough, binding: c.toggleClickThroughHotkey)
    }

    public func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        registrationStatus.removeAll()
        unregisterTransientEscape()
        unregisterTransientLongShotKeys()
    }

    /// Registers a temporary global `Esc` hotkey while the live recording HUD/frame is open,
    /// so pressing `Esc` returns to the normal screenshot page even if another app window was clicked.
    public func registerTransientEscape(handler: @escaping () -> Void) {
        unregisterTransientEscape()
        installCarbonHandlerIfNeeded()
        onTransientEscape = handler
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: signature, id: transientEscapeID)
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            hkID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let validRef = ref {
            transientEscapeRef = validRef
        }
    }

    public func unregisterTransientEscape() {
        if let ref = transientEscapeRef {
            UnregisterEventHotKey(ref)
            transientEscapeRef = nil
        }
        onTransientEscape = nil
    }

    /// Registers temporary PixPin-style Long Screenshot keys (`A` auto-scroll, `Enter` finish, `J`/`K` trim, `L` toggle)
    /// while Long Screenshot mode is active (since mouse events pass through to underlying scrollable windows).
    public func registerTransientLongShotKeys(
        onAutoScroll: @escaping () -> Void,
        onFinishEnter: @escaping () -> Void,
        onTrimStart: @escaping () -> Void,
        onTrimEnd: @escaping () -> Void
    ) {
        unregisterTransientLongShotKeys()
        installCarbonHandlerIfNeeded()

        let specs: [(id: UInt32, keyCode: Int, handler: () -> Void)] = [
            (1001, kVK_ANSI_A, onAutoScroll),
            (1002, kVK_Return, onFinishEnter),
            (1003, kVK_ANSI_KeypadEnter, onFinishEnter),
            (1004, kVK_ANSI_J, onTrimStart),
            (1005, kVK_ANSI_K, onTrimEnd)
        ]

        for spec in specs {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: signature, id: spec.id)
            let st = RegisterEventHotKey(UInt32(spec.keyCode), 0, hkID, GetApplicationEventTarget(), 0, &ref)
            if st == noErr, let valid = ref {
                transientLongShotRefs[spec.id] = valid
                transientLongShotHandlers[spec.id] = spec.handler
            }
        }
    }

    public func unregisterTransientLongShotKeys() {
        for (_, ref) in transientLongShotRefs {
            UnregisterEventHotKey(ref)
        }
        transientLongShotRefs.removeAll()
        transientLongShotHandlers.removeAll()
    }

    private func register(action: HotkeyAction, binding: HotkeyBinding) {
        guard binding.isEnabled else {
            registrationStatus[action] = false
            return
        }
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        let status = RegisterEventHotKey(
            binding.keyCode,
            binding.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if status == noErr, let ref = hotKeyRef {
            hotKeyRefs[action] = ref
            registrationStatus[action] = true
            GeckoLogger.shared.log("注册全局热键成功: \(action) -> \(binding.displayString)", level: .verbose, category: "Hotkey")
        } else {
            registrationStatus[action] = false
            GeckoLogger.shared.log("注册全局热键失败: \(action) (\(binding.displayString)) status=\(status)", level: .normal, category: "Hotkey")
        }
    }

    private func installCarbonHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, userData -> OSStatus in
            guard let event = event, let userData = userData else {
                return OSStatus(eventNotHandledErr)
            }
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if err == noErr {
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let triggeredID = hotKeyID.id
                if triggeredID == manager.transientEscapeID {
                    DispatchQueue.main.async { [weak manager] in
                        guard let manager = manager, manager.transientEscapeRef != nil else { return }
                        manager.onTransientEscape?()
                    }
                    return noErr
                }
                if manager.transientLongShotHandlers[triggeredID] != nil {
                    DispatchQueue.main.async { [weak manager] in
                        guard let manager = manager,
                              manager.transientLongShotRefs[triggeredID] != nil,
                              let currentHandler = manager.transientLongShotHandlers[triggeredID] else { return }
                        currentHandler()
                    }
                    return noErr
                }
                if let action = HotkeyAction(rawValue: triggeredID) {
                    DispatchQueue.main.async { [weak manager] in
                        guard let manager = manager, !manager.areHotkeysDisabled else { return }
                        GeckoLogger.shared.log("触发全局热键动作: \(action)", level: .debug, category: "Hotkey")
                        manager.onAction?(action)
                    }
                    return noErr
                }
            }
            return OSStatus(eventNotHandledErr)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }
}
