//
//  L10n.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import Foundation

/// Central localization helper shared by both apps and their test targets.
/// Keys are the Chinese source copy; `en.lproj` and `zh-Hans.lproj` provide
/// explicit tables so unsupported system languages fall back to English.
enum L10n {
    private final class BundleToken {}

    static let bundle: Bundle = {
        let candidate = Bundle(for: BundleToken.self)
        if candidate.path(forResource: "en", ofType: "lproj") != nil
            || candidate.path(forResource: "zh-Hans", ofType: "lproj") != nil {
            return candidate
        }
        return Bundle.main
    }()

    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: bundle, value: key, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: arguments)
    }

    /// Returns the raw localized string table for a language, used by tests to
    /// verify that both language tables stay in sync.
    static func table(language: String) -> [String: String] {
        guard let url = bundle.url(forResource: "Localizable",
                                   withExtension: "strings",
                                   subdirectory: nil,
                                   localization: language),
              let entries = NSDictionary(contentsOf: url) as? [String: String] else {
            return [:]
        }
        return entries
    }

    static func text(_ key: String, language: String) -> String? {
        table(language: language)[key]
    }
}

/// Maps stable bridge/ObjC error tokens to localized user-facing text while
/// leaving unknown diagnostics untouched for troubleshooting.
enum UserFacingErrorText {
    static func localized(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return L10n.text("未知错误") }
        switch value {
        case "invalid-root", "root is not a real directory":
            return L10n.text("容器根目录无效或不可访问")
        case "invalid path":
            return L10n.text("路径无效")
        case "path is outside allowed container roots":
            return L10n.text("路径不在允许的容器根目录内")
        case "path contains symlink component":
            return L10n.text("路径包含符号链接，已拒绝操作")
        case "not a regular file", "target is not a regular file":
            return L10n.text("目标不是普通文件")
        case "target already exists":
            return L10n.text("目标已存在")
        case "target is a directory":
            return L10n.text("目标是目录")
        case "NSXPCConnection absent", "could not create NSXPCConnection":
            return L10n.text("无法建立系统连接")
        case "harness control did not reply", "no reply within 8s":
            return L10n.text("系统服务未响应，请重试")
        case "no scope token in reply":
            return L10n.text("系统服务未返回授权凭据")
        case "not implemented", "unsupported":
            return L10n.text("操作不受支持")
        case "modify_permission_denied":
            return L10n.text("该 Mac 未获得修改授权，请重新连接并在 iPhone 上允许")
        case "authorization_unavailable":
            return L10n.text("请解锁 iPhone 并保持苏打清理在前台，然后重试")
        case "modify_denied":
            return L10n.text("iPhone 拒绝了本次修改授权")
        case "pairing_denied":
            return L10n.text("iPhone 拒绝了配对请求")
        case "bridge_auth_failed":
            return L10n.text("安全握手失败，请重新连接")
        case "bridge_pairing_required":
            return L10n.text("设备尚未授权，请在 iPhone 上确认配对")
        case "bridge_identity_changed":
            return L10n.text("设备身份已变化，请撤销旧授权后重新配对")
        case "authorization_busy":
            return L10n.text("授权请求繁忙，请稍后重试")
        default:
            if value.hasPrefix("lstat failed") {
                return L10n.text("无法读取路径信息")
            }
            return value
        }
    }
}
