//
//  L10n.swift
//  ZTAppClean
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
