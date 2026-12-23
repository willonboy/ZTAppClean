//
//  SafetyRuleModels.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

enum SafetyRuleSource: String, Codable, Hashable {
    case remote
    case generic
    case none
}

enum SafetyRuleAction: String, Codable, Hashable {
    case allow
    case deny
    case review
}

enum SafetyRuleMatch: String, Codable, Hashable {
    case exact
    case prefix
    case glob
    case regex
}

enum SafetyRuleCategory: String, Codable, Hashable {
    case cache
    case temp
    case log
    case thumbnail
    case media
    case database
    case other
}

struct SafetyRule: Codable, Hashable {
    let id: String
    let path: String
    let match: SafetyRuleMatch
    let action: SafetyRuleAction
    let category: SafetyRuleCategory?
    let confidence: Double?
    let verifiedAt: String?
    let expiresAt: String?
    let source: String?
    var sourceName: String?
    var sourceId: String?

    func withSource(id: String, name: String) -> SafetyRule {
        var copy = self
        copy.sourceId = id
        copy.sourceName = name
        return copy
    }

    func namespaced(prefix: String, sourceId: String, sourceName: String) -> SafetyRule {
        SafetyRule(id: "\(prefix).\(id)",
                   path: path,
                   match: match,
                   action: action,
                   category: category,
                   confidence: confidence,
                   verifiedAt: verifiedAt,
                   expiresAt: expiresAt,
                   source: source,
                   sourceName: sourceName,
                   sourceId: sourceId)
    }
}

struct SafetyRuleFile: Codable {
    let schemaVersion: Int
    let bundleId: String
    let updatedAt: String
    let source: String?
    let rules: [SafetyRule]
}

struct SafetyAssessment: Hashable {
    let decision: SafetyRuleAction
    let source: SafetyRuleSource
    let ruleId: String?
    let category: SafetyRuleCategory?
    let confidence: Double?
    let reason: String?
    let containsDeniedDescendant: Bool
    let sourceName: String?
    let sourceId: String?

    init(decision: SafetyRuleAction,
         source: SafetyRuleSource,
         ruleId: String? = nil,
         category: SafetyRuleCategory? = nil,
         confidence: Double? = nil,
         reason: String? = nil,
         containsDeniedDescendant: Bool = false,
         sourceName: String? = nil,
         sourceId: String? = nil) {
        self.decision = decision
        self.source = source
        self.ruleId = ruleId
        self.category = category
        self.confidence = confidence
        self.reason = reason
        self.containsDeniedDescendant = containsDeniedDescendant
        self.sourceName = sourceName
        self.sourceId = sourceId
    }

    init?(dictionary: [String: Any]) {
        guard let decisionValue = dictionary["decision"] as? String,
              let decision = SafetyRuleAction(rawValue: decisionValue),
              let sourceValue = dictionary["source"] as? String,
              let source = SafetyRuleSource(rawValue: sourceValue) else { return nil }
        self.decision = decision
        self.source = source
        self.ruleId = dictionary["ruleId"] as? String
        self.category = (dictionary["category"] as? String).flatMap(SafetyRuleCategory.init(rawValue:))
        if let number = dictionary["confidence"] as? NSNumber {
            self.confidence = number.doubleValue
        } else {
            self.confidence = nil
        }
        self.reason = dictionary["reason"] as? String
        if let number = dictionary["containsDeniedDescendant"] as? NSNumber {
            self.containsDeniedDescendant = number.boolValue
        } else {
            self.containsDeniedDescendant = false
        }
        self.sourceName = dictionary["sourceName"] as? String
        self.sourceId = dictionary["sourceId"] as? String
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = [
            "decision": decision.rawValue,
            "source": source.rawValue,
            "containsDeniedDescendant": containsDeniedDescendant
        ]
        if let ruleId { result["ruleId"] = ruleId }
        if let category { result["category"] = category.rawValue }
        if let confidence { result["confidence"] = confidence }
        if let reason { result["reason"] = reason }
        if let sourceName { result["sourceName"] = sourceName }
        if let sourceId { result["sourceId"] = sourceId }
        return result
    }
}

enum SafetyReasonText {
    static func localized(_ reason: String) -> String {
        switch reason {
        case "contains-database-files": return L10n.text("包含数据库文件，需单独确认")
        case "contains-denied-descendant": return L10n.text("包含建议保留的子目录，需单独处理")
        case "rule-expired": return L10n.text("规则已过期，需重新确认")
        case "low-confidence": return L10n.text("规则置信度不足，需重新确认")
        case "rule-deny": return L10n.text("规则建议保留此路径")
        case "rule-review": return L10n.text("规则要求人工确认")
        case "rule-allow": return L10n.text("规则标记为可清理")
        case "generic-allow": return L10n.text("目录名匹配通用清理规则")
        case "invalid-path": return L10n.text("路径无效，无法评估")
        case "no-rule-match": return L10n.text("未匹配规则")
        default: return reason
        }
    }
}

enum SafetyRuleErrorText {
    static func localized(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return L10n.text("未知错误") }
        switch value {
        case "not-found", "not-found-cached", "no-rule":
            return L10n.text("未找到匹配规则")
        case "invalid-url":
            return L10n.text("规则地址无效")
        case "invalid-json", "invalid-rules", "unknown-field":
            return L10n.text("规则数据格式无效")
        case "unsupported-schema-version", "bundle-id-mismatch":
            return L10n.text("规则版本或 Bundle ID 不匹配")
        case "invalid-path", "dangerous-allow-path":
            return L10n.text("规则安全校验未通过")
        case "rule-too-large", "too-many-rules", "invalid-rule-count":
            return L10n.text("规则文件过大或数量过多")
        case "invalid-bundle-id":
            return L10n.text("Bundle ID 无效")
        case "not-modified-without-cache":
            return L10n.text("规则缓存不可用")
        case "invalid-remote-rule":
            return L10n.text("远程规则数据无效")
        default:
            break
        }
        if value.hasPrefix("stale-cache") {
            return L10n.text("规则缓存已过期")
        }
        if value.hasPrefix("http-") {
            return L10n.format("服务器返回错误（%@）", value)
        }
        if let range = value.range(of: ": ", options: .backwards) {
            let prefix = String(value[..<range.lowerBound])
            let suffix = String(value[range.upperBound...])
            let localizedSuffix = localized(suffix)
            if localizedSuffix != suffix {
                return "\(prefix): \(localizedSuffix)"
            }
        }
        return value
    }
}

struct SafetyRulesetInfo: Hashable {
    let source: SafetyRuleSource
    let bundleId: String
    let updatedAt: String?
    let ruleCount: Int
    let url: String?
    let error: String?
    let sourceNames: [String]
    let errors: [String]

    init(source: SafetyRuleSource,
         bundleId: String,
         updatedAt: String? = nil,
         ruleCount: Int = 0,
         url: String? = nil,
         error: String? = nil,
         sourceNames: [String] = [],
         errors: [String] = []) {
        self.source = source
        self.bundleId = bundleId
        self.updatedAt = updatedAt
        self.ruleCount = ruleCount
        self.url = url
        self.error = error
        self.sourceNames = sourceNames
        self.errors = errors
    }

    init?(dictionary: [String: Any]) {
        guard let sourceValue = dictionary["source"] as? String,
              let source = SafetyRuleSource(rawValue: sourceValue) else { return nil }
        self.source = source
        self.bundleId = dictionary["bundleId"] as? String ?? ""
        self.updatedAt = dictionary["updatedAt"] as? String
        if let number = dictionary["ruleCount"] as? NSNumber {
            self.ruleCount = number.intValue
        } else {
            self.ruleCount = 0
        }
        self.url = dictionary["url"] as? String
        self.error = dictionary["error"] as? String
        self.sourceNames = dictionary["sourceNames"] as? [String] ?? []
        self.errors = dictionary["errors"] as? [String] ?? []
    }

    var dictionary: [String: Any] {
        var result: [String: Any] = [
            "source": source.rawValue,
            "bundleId": bundleId,
            "ruleCount": ruleCount
        ]
        if let updatedAt { result["updatedAt"] = updatedAt }
        if let url { result["url"] = url }
        if let error { result["error"] = error }
        if !sourceNames.isEmpty { result["sourceNames"] = sourceNames }
        if !errors.isEmpty { result["errors"] = errors }
        return result
    }
}

struct LoadedSafetyRules {
    let bundleId: String
    let source: SafetyRuleSource
    let rules: [SafetyRule]
    let updatedAt: String?
    let url: String?
    let error: String?
    let sourceNames: [String]
    let errors: [String]
    var statuses: [String: String] = [:]
    var fetchedAt: [String: Date] = [:]

    var info: SafetyRulesetInfo {
        SafetyRulesetInfo(source: source,
                          bundleId: bundleId,
                          updatedAt: updatedAt,
                          ruleCount: rules.count,
                          url: url,
                          error: error,
                          sourceNames: sourceNames,
                          errors: errors)
    }
}

enum SafetyRuleDate {
    static func date(_ value: String?) -> Date? {
        guard let value, value.count == 10 else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.date(from: value)
    }

    static func isExpired(_ value: String?, now: Date) -> Bool {
        guard let date = date(value) else { return false }
        return date < Calendar(identifier: .gregorian).startOfDay(for: now)
    }
}
