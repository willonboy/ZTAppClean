//
//  AppNameConfig.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

struct AppNameConfig: Codable {
    let schemaVersion: Int
    let updatedAt: String
    let source: String?
    let names: [String: String]
}

enum AppNameConfigValidation {
    static let maxBytes = 1_048_576
    static let maxEntries = 5000
    static let maxNameLength = 120

    static func decode(_ data: Data) -> (names: [String: String]?, error: String?) {
        guard data.count <= maxBytes else { return (nil, "config-too-large") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, "invalid-json")
        }
        let allowedTopLevel: Set<String> = ["schemaVersion", "updatedAt", "source", "names"]
        guard Set(object.keys).isSubset(of: allowedTopLevel) else {
            return (nil, "unknown-field")
        }
        guard let config = try? JSONDecoder().decode(AppNameConfig.self, from: data) else {
            return (nil, "invalid-json")
        }
        guard config.schemaVersion == 1 else { return (nil, "unsupported-schema-version") }
        guard config.updatedAt.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil,
              SafetyRuleDate.date(config.updatedAt) != nil else {
            return (nil, "invalid-updated-at")
        }
        guard (config.source?.count ?? 0) <= 1000 else { return (nil, "invalid-source-length") }
        guard !config.names.isEmpty, config.names.count <= maxEntries else {
            return (nil, "invalid-name-count")
        }

        var normalized: [String: String] = [:]
        for (key, value) in config.names {
            guard key == key.trimmingCharacters(in: .whitespacesAndNewlines),
                  key == key.lowercased(),
                  SafetyRuleValidation.isBundleIdentifier(key) else {
                return (nil, "invalid-bundle-id")
            }
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  name.count <= maxNameLength,
                  name.rangeOfCharacter(from: .newlines) == nil,
                  name.rangeOfCharacter(from: .controlCharacters) == nil else {
                return (nil, "invalid-name")
            }
            normalized[key] = name
        }
        return (normalized, nil)
    }
}

enum AppNameLookup {
    static func normalizedIdentifier(_ identifier: String) -> String {
        var value = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix("group.") {
            value.removeFirst("group.".count)
        }
        return value
    }

    static func name(for identifier: String, in names: [String: String]) -> String? {
        let normalized = normalizedIdentifier(identifier)
        guard !normalized.isEmpty, !names.isEmpty else { return nil }
        if let exact = names[normalized], !exact.isEmpty {
            return exact
        }

        var bestKey = ""
        var bestName: String?
        for (key, value) in names {
            let normalizedKey = normalizedIdentifier(key)
            guard !normalizedKey.isEmpty else { continue }
            guard normalized.hasPrefix(normalizedKey + ".") ||
                    normalized.hasPrefix(normalizedKey + "-") else { continue }
            if normalizedKey.count > bestKey.count {
                bestKey = normalizedKey
                bestName = value
            }
        }
        return bestName
    }
}

extension InstalledContainer {
    private var hasResolvedDisplayName: Bool {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.caseInsensitiveCompare(identifier) == .orderedSame { return false }
        if trimmed.caseInsensitiveCompare(uuid) == .orderedSame { return false }
        return true
    }

    func applyingRemoteDisplayName(_ names: [String: String]) -> InstalledContainer {
        guard !hasResolvedDisplayName,
              let name = AppNameLookup.name(for: identifier, in: names),
              !name.isEmpty else {
            return self
        }
        return InstalledContainer(uuid: uuid,
                                  identifier: identifier,
                                  displayName: L10n.text(name),
                                  kind: kind,
                                  path: path,
                                  groupContainerPaths: groupContainerPaths)
    }
}
