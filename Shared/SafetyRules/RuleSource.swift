//
//  RuleSource.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

struct RuleSource: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var urlTemplate: String
    var enabled: Bool
    var addedAt: Date
    var lastFetchedAt: Date?
    var lastError: String?

    var isBuiltIn: Bool { id == RuleSourceDefaults.builtInID }

    func resolvedURL(for bundleId: String) -> URL? {
        let key = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        let value = urlTemplate.replacingOccurrences(of: "{bundleId}", with: encoded)
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              url.host != nil else { return nil }
        return url
    }
}

enum RuleSourceDefaults {
    static let builtInID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let builtInTemplate = "https://raw.githubusercontent.com/willonboy/SodaClean/master/rules/{bundleId}.json"

    static var builtInName: String {
        L10n.text("内置规则")
    }

    static var builtIn: RuleSource {
        RuleSource(id: builtInID,
                   name: builtInName,
                   urlTemplate: builtInTemplate,
                   enabled: true,
                   addedAt: Date(timeIntervalSince1970: 0),
                   lastFetchedAt: nil,
                   lastError: nil)
    }
}

enum RuleSourceValidation {
    static func isValidURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048 else { return false }
        guard !trimmed.contains(" "), !trimmed.contains("\n"), !trimmed.contains("\t") else { return false }
        let validatedValue = trimmed.replacingOccurrences(of: "{bundleId}", with: "com.example.app")
        guard let url = URL(string: validatedValue),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host,
              !host.isEmpty,
              url.user == nil,
              url.password == nil else { return false }
        return true
    }
}
