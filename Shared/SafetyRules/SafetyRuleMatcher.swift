//
//  SafetyRuleMatcher.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

struct SafetyRuleMatcher {
    let rules: [SafetyRule]
    let now: Date
    private let regexes: [String: PathRegex]

    init(rules: [SafetyRule], now: Date = Date()) {
        self.rules = rules
        self.now = now
        var compiled: [String: PathRegex] = [:]
        for rule in rules where rule.match == .regex {
            if let regex = try? PathRegex(pattern: rule.path) {
                compiled[rule.id] = regex
            }
        }
        self.regexes = compiled
    }

    func matches(_ rule: SafetyRule, relativePath: String) -> Bool {
        ruleMatches(rule, path: normalize(relativePath))
    }

    func assessment(relativePath: String,
                    protectedFiles: Int,
                    genericAllowed: Bool) -> SafetyAssessment {
        let path = normalize(relativePath)
        guard !path.isEmpty else {
            return SafetyAssessment(decision: .review, source: .none, reason: "invalid-path")
        }

        let allowRules = rules.filter { $0.action == .allow }
        let denyRules = rules.filter { $0.action == .deny }
        let reviewRules = rules.filter { $0.action == .review }

        let matchingDeny = denyRules.first { ruleMatchesOrIsAncestor($0, path: path) }
        if let rule = matchingDeny {
            return SafetyAssessment(decision: .deny,
                                    source: .remote,
                                    ruleId: rule.id,
                                    category: rule.category,
                                    confidence: rule.confidence,
                                    reason: "rule-deny",
                                    sourceName: rule.sourceName,
                                    sourceId: rule.sourceId)
        }

        let containsDeniedDescendant = denyRules.contains { ruleMatchesDescendant($0, of: path) }

        let matchingAllow = allowRules
            .filter { ruleMatches($0, path: path) }
            .max { specificity($0) < specificity($1) }
        let matchingReview = reviewRules
            .filter { ruleMatches($0, path: path) }
            .max { specificity($0) < specificity($1) }

        if let review = matchingReview,
           matchingAllow == nil || specificity(review) >= specificity(matchingAllow!) {
            return SafetyAssessment(decision: .review,
                                    source: .remote,
                                    ruleId: review.id,
                                    category: review.category,
                                    confidence: review.confidence,
                                    reason: "rule-review",
                                    containsDeniedDescendant: containsDeniedDescendant,
                                    sourceName: review.sourceName,
                                    sourceId: review.sourceId)
        }

        if let allow = matchingAllow {
            let confidence = allow.confidence ?? 0.5
            if SafetyRuleDate.isExpired(allow.expiresAt, now: now) {
                return weakAllow(allow, reason: "rule-expired", genericAllowed: genericAllowed, containsDeniedDescendant: containsDeniedDescendant)
            }
            if confidence < 0.8 {
                return weakAllow(allow, reason: "low-confidence", genericAllowed: genericAllowed, containsDeniedDescendant: containsDeniedDescendant)
            }
            if protectedFiles > 0 {
                return SafetyAssessment(decision: .review,
                                        source: .remote,
                                        ruleId: allow.id,
                                        category: allow.category,
                                        confidence: allow.confidence,
                                        reason: "contains-database-files",
                                        containsDeniedDescendant: containsDeniedDescendant,
                                        sourceName: allow.sourceName,
                                        sourceId: allow.sourceId)
            }
            if containsDeniedDescendant {
                return SafetyAssessment(decision: .review,
                                        source: .remote,
                                        ruleId: allow.id,
                                        category: allow.category,
                                        confidence: allow.confidence,
                                        reason: "contains-denied-descendant",
                                        containsDeniedDescendant: true,
                                        sourceName: allow.sourceName,
                                        sourceId: allow.sourceId)
            }
            return SafetyAssessment(decision: .allow,
                                    source: .remote,
                                    ruleId: allow.id,
                                    category: allow.category,
                                    confidence: allow.confidence,
                                    reason: "rule-allow",
                                    containsDeniedDescendant: false,
                                    sourceName: allow.sourceName,
                                    sourceId: allow.sourceId)
        }

        if genericAllowed {
            if containsDeniedDescendant {
                return SafetyAssessment(decision: .review,
                                        source: .generic,
                                        reason: "contains-denied-descendant",
                                        containsDeniedDescendant: true)
            }
            return SafetyAssessment(decision: .allow,
                                    source: .generic,
                                    reason: protectedFiles > 0 ? "contains-database-files" : "generic-allow",
                                    containsDeniedDescendant: false)
        }

        return SafetyAssessment(decision: .review,
                                source: .none,
                                reason: "no-rule-match",
                                containsDeniedDescendant: containsDeniedDescendant)
    }

    private func weakAllow(_ rule: SafetyRule,
                           reason: String,
                           genericAllowed: Bool,
                           containsDeniedDescendant: Bool) -> SafetyAssessment {
        if genericAllowed && !containsDeniedDescendant {
            return SafetyAssessment(decision: .allow,
                                    source: .generic,
                                    reason: reason,
                                    containsDeniedDescendant: false)
        }
        return SafetyAssessment(decision: .review,
                                source: .remote,
                                ruleId: rule.id,
                                category: rule.category,
                                confidence: rule.confidence,
                                reason: reason,
                                containsDeniedDescendant: containsDeniedDescendant,
                                sourceName: rule.sourceName,
                                sourceId: rule.sourceId)
    }

    private func normalize(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("/") { value.removeFirst() }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private func specificity(_ rule: SafetyRule) -> Int {
        let depth = rule.path.split(separator: "/").count
        switch rule.match {
        case .exact: return 1000 + depth
        case .prefix: return 500 + depth
        case .glob: return 100 + depth
        case .regex: return 100 + literalPrefix(for: rule).split(separator: "/").count
        }
    }

    private func ruleMatches(_ rule: SafetyRule, path: String) -> Bool {
        let rulePath = normalize(rule.path)
        guard !rulePath.isEmpty else { return false }
        switch rule.match {
        case .exact:
            return path == rulePath
        case .prefix:
            return path == rulePath || path.hasPrefix(rulePath + "/")
        case .glob:
            return globMatches(pattern: rulePath, path: path)
        case .regex:
            return regexes[rule.id]?.matches(path) ?? false
        }
    }

    private func literalPrefix(for rule: SafetyRule) -> String {
        guard rule.match == .regex else { return rule.path }
        return regexes[rule.id]?.literalPrefix.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
    }

    private func ruleMatchesOrIsAncestor(_ rule: SafetyRule, path: String) -> Bool {
        if ruleMatches(rule, path: path) { return true }
        guard rule.match == .prefix else { return false }
        let rulePath = normalize(rule.path)
        return path.hasPrefix(rulePath + "/")
    }

    private func ruleMatchesDescendant(_ rule: SafetyRule, of path: String) -> Bool {
        let rulePath = normalize(rule.path)
        guard !rulePath.isEmpty else { return false }
        switch rule.match {
        case .exact:
            return rulePath.hasPrefix(path + "/")
        case .prefix:
            return rulePath.hasPrefix(path + "/")
        case .glob:
            let fixed = fixedPrefix(of: rulePath)
            if fixed.isEmpty { return true }
            return fixed == path || fixed.hasPrefix(path + "/")
        case .regex:
            let fixed = literalPrefix(for: rule)
            if fixed.isEmpty { return true }
            return fixed == path || fixed.hasPrefix(path + "/")
        }
    }

    private func fixedPrefix(of pattern: String) -> String {
        var parts: [String] = []
        for component in pattern.split(separator: "/").map(String.init) {
            if component.contains("*") { break }
            parts.append(component)
        }
        return parts.joined(separator: "/")
    }

    private func componentMatches(_ pattern: String, _ value: String) -> Bool {
        if pattern == "*" { return !value.isEmpty }
        if !pattern.contains("*") { return pattern == value }
        let patternChars = Array(pattern)
        let valueChars = Array(value)
        guard !patternChars.isEmpty, !valueChars.isEmpty else { return false }
        var dp = Array(repeating: Array(repeating: false, count: valueChars.count + 1),
                       count: patternChars.count + 1)
        dp[0][0] = true
        for patternIndex in 1...patternChars.count where patternChars[patternIndex - 1] == "*" {
            dp[patternIndex][0] = dp[patternIndex - 1][0]
        }
        guard !patternChars.isEmpty, !valueChars.isEmpty else {
            return dp[patternChars.count][valueChars.count]
        }
        for patternIndex in 1...patternChars.count {
            for valueIndex in 1...valueChars.count {
                if patternChars[patternIndex - 1] == "*" {
                    dp[patternIndex][valueIndex] =
                        dp[patternIndex - 1][valueIndex] || dp[patternIndex][valueIndex - 1]
                } else {
                    dp[patternIndex][valueIndex] =
                        dp[patternIndex - 1][valueIndex - 1] &&
                        patternChars[patternIndex - 1] == valueChars[valueIndex - 1]
                }
            }
        }
        return dp[patternChars.count][valueChars.count]
    }

    private func globMatches(pattern: String, path: String) -> Bool {
        let patternParts = pattern.split(separator: "/").map(String.init)
        let pathParts = path.split(separator: "/").map(String.init)
        var memo: [String: Bool] = [:]

        func match(_ patternIndex: Int, _ pathIndex: Int) -> Bool {
            let key = "\(patternIndex):\(pathIndex)"
            if let cached = memo[key] { return cached }
            let result: Bool
            if patternIndex == patternParts.count {
                result = pathIndex == pathParts.count
            } else if patternParts[patternIndex] == "**" {
                result = match(patternIndex + 1, pathIndex) ||
                    (pathIndex < pathParts.count && match(patternIndex, pathIndex + 1))
            } else if pathIndex < pathParts.count {
                result = componentMatches(patternParts[patternIndex], pathParts[pathIndex]) &&
                    match(patternIndex + 1, pathIndex + 1)
            } else {
                result = false
            }
            memo[key] = result
            return result
        }

        return match(0, 0)
    }
}
