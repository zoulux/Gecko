import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

public enum OutputNaming {
    /// Expands Snipaste `$pattern$` date tokens (e.g. `Gecko_$yyyy-MM-dd_HH-mm-ss$.png`).
    public static func expandPattern(_ template: String, date: Date = Date()) -> String {
        guard template.contains("$") else { return template }
        var result = ""
        let parts = template.split(separator: "$", omittingEmptySubsequences: false)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")

        for (index, part) in parts.enumerated() {
            if index % 2 == 1 {
                // Inside $...$
                let token = String(part)
                if token.isEmpty {
                    result += "$"
                } else {
                    formatter.dateFormat = token
                    result += formatter.string(from: date)
                }
            } else {
                result += String(part)
            }
        }
        return result
    }

    public static var namingRulesDescription: String {
        tr(
            """
            支持在 $...$ 中使用日期与时间占位符（与 Snipaste 完全一致）：
            • yyyy : 四位年份 (如 2026)
            • yy   : 两位年份 (如 26)
            • MM   : 两位月份 (01 ~ 12)
            • dd   : 两位日期 (01 ~ 31)
            • HH   : 24 小时制小时 (00 ~ 23)
            • mm   : 两位分钟 (00 ~ 59)
            • ss   : 两位秒数 (00 ~ 59)

            示例：Gecko_$yyyy-MM-dd_HH-mm-ss$.png
            """,
            """
            Use date & time placeholders inside $...$ (1:1 compatible with Snipaste):
            • yyyy : 4-digit year (e.g. 2026)
            • yy   : 2-digit year (e.g. 26)
            • MM   : 2-digit month (01 ~ 12)
            • dd   : 2-digit day (01 ~ 31)
            • HH   : 24-hour clock hour (00 ~ 23)
            • mm   : 2-digit minute (00 ~ 59)
            • ss   : 2-digit second (00 ~ 59)

            Example: Gecko_$yyyy-MM-dd_HH-mm-ss$.png
            """
        )
    }

    public static func encodeImage(_ cgImage: CGImage, fileExtension: String, quality: Int) -> Data? {
        let ext = fileExtension.lowercased()
        let utType: UTType
        switch ext {
        case "jpg", "jpeg": utType = .jpeg
        case "tif", "tiff": utType = .tiff
        default: utType = .png
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var options: [CFString: Any] = [:]
        if quality >= 0 && quality <= 100 && utType == .jpeg {
            options[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100.0
        }
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    @discardableResult
    public static func saveImageToTemplatePath(
        _ cgImage: CGImage,
        pathTemplate: String,
        quality: Int
    ) throws -> URL {
        let expanded = (expandPattern(pathTemplate) as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        guard let data = encodeImage(cgImage, fileExtension: ext, quality: quality) else {
            throw NSError(domain: "GeckoOutput", code: 1, userInfo: [NSLocalizedDescriptionKey: "图像编码失败"])
        }
        try data.write(to: url, options: .atomic)
        GeckoLogger.shared.log("Saved image to \(url.path)")
        return url
    }

    public static func postSaveNotificationIfNeeded(url: URL) {
        // Post lightweight banner notification when running inside a signed .app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = tr("Gecko 快捷保存成功", "Gecko Quick Save Succeeded")
            content.body = url.lastPathComponent
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(req)
        }
    }
}
