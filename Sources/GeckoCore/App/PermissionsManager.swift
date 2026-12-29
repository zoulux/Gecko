import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import Foundation
import UserNotifications

public enum PermissionsManager {
    // MARK: - 1. Screen & System Audio Recording

    public static var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 2. Accessibility (UI Element Detection & Auto-Scroll)

    public static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func requestAccessibilityPermission(prompt: Bool = true) -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 3. Microphone (Optional Voiceover During Video Recording)

    public static var hasMicrophonePermission: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func enableMicrophonePermission() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted {
                openMicrophoneSettings()
            }
            return granted
        case .denied, .restricted:
            openMicrophoneSettings()
            return false
        @unknown default:
            openMicrophoneSettings()
            return false
        }
    }

    // MARK: - 4. System Notifications (Quick Save Banner Notification)

    public static func checkNotificationPermission() async -> Bool {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
            return false
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    public static func openNotificationSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @MainActor
    public static func enableNotificationPermission() async -> Bool {
        guard Bundle.main.bundleURL.pathExtension.lowercased() == "app" else {
            openNotificationSettings()
            return false
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            if !granted {
                openNotificationSettings()
            }
            return granted
        case .denied:
            openNotificationSettings()
            return false
        @unknown default:
            openNotificationSettings()
            return false
        }
    }
}

/// Live observable monitor for all 4 macOS permissions used by Gecko,
/// automatically refreshing when the app regains focus or while the `关于` (About) tab is open.
@MainActor
public final class PermissionsMonitor: ObservableObject {
    public static let shared = PermissionsMonitor()

    @Published public private(set) var screenRecordingEnabled: Bool = PermissionsManager.hasScreenRecordingPermission
    @Published public private(set) var accessibilityEnabled: Bool = PermissionsManager.hasAccessibilityPermission
    @Published public private(set) var microphoneEnabled: Bool = PermissionsManager.hasMicrophonePermission
    @Published public private(set) var notificationsEnabled: Bool = false

    private var pollTask: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
        refreshAll()
    }

    public func refreshAll() {
        screenRecordingEnabled = PermissionsManager.hasScreenRecordingPermission
        accessibilityEnabled = PermissionsManager.hasAccessibilityPermission
        microphoneEnabled = PermissionsManager.hasMicrophonePermission
        Task { @MainActor in
            let notif = await PermissionsManager.checkNotificationPermission()
            if self.notificationsEnabled != notif {
                self.notificationsEnabled = notif
            }
        }
    }

    public func startLivePolling() {
        stopLivePolling()
        refreshAll()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard let self = self, !Task.isCancelled else { return }
                self.refreshAll()
            }
        }
    }

    public func stopLivePolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}
