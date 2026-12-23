//
//  SafetyRuleValidation.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

enum SafetyRuleValidation {
    static let fixedSandboxDirectoryNames: Set<String> = [
        "documents", "library", "tmp", "systemdata"
    ]

    static let protectedBaseNames: Set<String> = [
        "wcdb.dat",
        "keychain-2.db", "keychain-3.db",
        "tcc.db",
        "mm.sqlite", "mm.sqlite-wal", "mm.sqlite-shm"
    ]

    static let protectedExtensions: Set<String> = [
        "sqlite", "sqlite3", "sqlite-wal", "sqlite-shm", "sqlite-journal",
        "db", "db-wal", "db-shm", "db-journal",
        "realm", "realm-wal", "realm-shm", "realm-lock",
        "mmkv", "wal", "shm", "journal"
    ]

    static func isBundleIdentifier(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty, normalized.count <= 255 else { return false }
        guard normalized.contains(".") else { return false }
        guard UUID(uuidString: normalized) == nil else { return false }
        let pattern = "^[a-z0-9][a-z0-9.-]*$"
        return normalized.range(of: pattern, options: .regularExpression) != nil
    }

    static func lookupKeys(for bundleId: String) -> [String] {
        let normalized = bundleId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        var keys = [normalized]
        if normalized.hasPrefix("group.") {
            keys.append(String(normalized.dropFirst("group.".count)))
        }
        var seen = Set<String>()
        return keys.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func validateRawKeys(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "invalid-json"
        }
        let allowedTopLevel: Set<String> = [
            "schemaVersion", "bundleId", "updatedAt", "source", "rules"
        ]
        guard Set(object.keys).isSubset(of: allowedTopLevel) else {
            return "unknown-field"
        }
        guard let rules = object["rules"] as? [[String: Any]] else {
            return "invalid-rules"
        }
        let allowedRuleKeys: Set<String> = [
            "id", "path", "match", "action", "category", "confidence",
            "verifiedAt", "expiresAt", "source"
        ]
        for rule in rules {
            guard Set(rule.keys).isSubset(of: allowedRuleKeys) else {
                return "unknown-field"
            }
        }
        return nil
    }

    static func validate(file: SafetyRuleFile, expectedBundleId: String) -> String? {
        guard file.schemaVersion == 1 else { return "unsupported-schema-version" }
        let expected = expectedBundleId.lowercased()
        guard file.bundleId.lowercased() == expected else { return "bundle-id-mismatch" }
        guard SafetyRuleDate.date(file.updatedAt) != nil else { return "invalid-updated-at" }
        guard !file.rules.isEmpty, file.rules.count <= 512 else { return "invalid-rule-count" }
        guard (file.source?.count ?? 0) <= 1000 else { return "invalid-source-length" }

        var ids = Set<String>()
        for rule in file.rules {
            guard !rule.id.isEmpty, rule.id.count <= 128,
                  rule.id.range(of: "^[a-z0-9][a-z0-9._-]*$", options: .regularExpression) != nil,
                  ids.insert(rule.id).inserted else { return "duplicate-rule-id" }
            guard isValidPath(rule.path, match: rule.match) else { return "invalid-path" }
            guard (rule.source?.count ?? 0) <= 1000 else { return "invalid-source-length" }
            if let confidence = rule.confidence, !(0...1).contains(confidence) {
                return "invalid-confidence"
            }
            if let verifiedAt = rule.verifiedAt, SafetyRuleDate.date(verifiedAt) == nil {
                return "invalid-verified-at"
            }
            if let expiresAt = rule.expiresAt, SafetyRuleDate.date(expiresAt) == nil {
                return "invalid-expires-at"
            }
            if let verifiedAt = SafetyRuleDate.date(rule.verifiedAt),
               let expiresAt = SafetyRuleDate.date(rule.expiresAt),
               expiresAt < verifiedAt {
                return "invalid-date-order"
            }
            if rule.action == .allow, isDangerousAllowPath(rule.path, match: rule.match) {
                return "dangerous-allow-path"
            }
        }
        return nil
    }

    static func isValidPath(_ path: String, match: SafetyRuleMatch) -> Bool {
        guard !path.isEmpty, path.count <= 512 else { return false }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return false }
        if match == .regex {
            guard !path.contains("//") else { return false }
            guard path.split(separator: "/", omittingEmptySubsequences: false).contains("..") == false else { return false }
            return (try? PathRegex(pattern: path)) != nil
        }
        guard !path.contains("\\"), !path.contains("//") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            guard !component.isEmpty, component != ".", component != ".." else { return false }
            guard component.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
            if match == .glob {
                guard isValidGlobComponent(String(component)) else { return false }
            } else if component.contains("*") {
                return false
            }
        }
        return true
    }

    static func isValidGlobComponent(_ component: String) -> Bool {
        guard !component.isEmpty else { return false }
        // Only the component-level wildcard is supported. `**` must be the
        // whole component; a mixed form such as `cache**` is rejected.
        if component == "**" { return true }
        if component.contains("**") { return false }
        let forbidden: Set<Character> = ["?", "[", "]", "{", "}", "(", ")", "|", "+", "^", "$", "\\"]
        if component.contains(where: { forbidden.contains($0) }) { return false }
        return true
    }

    static let dangerousAllowCorpus: [String] = [
        "Documents",
        "Documents/anything",
        "Library",
        "Library/Preferences/com.example.app.plist",
        "Library/Application Support/com.example.app/data.sqlite",
        "Library/Caches/com.example.app/data.sqlite",
        "Library/Caches/data.sqlite",
        "Library/Caches/cache-data.sqlite",
        "tmp",
        "tmp/anything",
        "SystemData",
        "SystemData/anything",
        "WCDB.dat",
        "MM.sqlite",
        "keychain-2.db",
        "tcc.db"
    ]

    static func isDangerousAllowPath(_ path: String, match: SafetyRuleMatch) -> Bool {
        if match == .regex {
            guard let regex = try? PathRegex(pattern: path) else { return true }
            return dangerousAllowCorpus.contains { regex.matches($0) }
        }

        let components = path.split(separator: "/").map(String.init)
        guard let last = components.last else { return true }
        let lower = last.lowercased()
        if components.count == 1, fixedSandboxDirectoryNames.contains(lower) {
            return true
        }
        if protectedBaseNames.contains(lower) {
            return true
        }
        if protectedExtensions.contains((lower as NSString).pathExtension) {
            return true
        }
        if match == .glob {
            let fixedComponents = components.prefix { !$0.contains("*") }
            // Allow broad globs only under a concrete, sufficiently deep prefix
            // such as Library/Caches/**; reject **, */foo and Library/**.
            if fixedComponents.count < 2 {
                return true
            }
            if let lastComponent = components.last,
               lastComponent.contains("*"),
               lastComponent != "**" {
                let rule = SafetyRule(id: "validation",
                                      path: path,
                                      match: .glob,
                                      action: .allow,
                                      category: nil,
                                      confidence: 1,
                                      verifiedAt: nil,
                                      expiresAt: nil,
                                      source: nil,
                                      sourceName: nil,
                                      sourceId: nil)
                let matcher = SafetyRuleMatcher(rules: [rule])
                if dangerousAllowCorpus.contains(where: { matcher.matches(rule, relativePath: $0) }) {
                    return true
                }
            }
        }
        return false
    }
}
