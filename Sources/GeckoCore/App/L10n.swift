import Foundation

public extension Notification.Name {
    static let geckoLanguageDidChange = Notification.Name("com.gecko.languageDidChange")
}

/// Fast runtime localization state (`简体中文` <-> `English`) allowing instantaneous UI language switching
/// across SwiftUI views, AppKit menus, windows, toolbars, and HUDs without restarting Gecko.
public enum L10n {
    public nonisolated(unsafe) static var currentLanguage: AppDisplayLanguage = .zhHans

    @inline(__always)
    public static var isEnglish: Bool {
        currentLanguage == .en
    }
}

/// Runtime string selector returning Simplified Chinese (`zh-Hans`) or English (`en`).
@inline(__always)
public func tr(_ zh: String, _ en: String) -> String {
    L10n.currentLanguage == .en ? en : zh
}
