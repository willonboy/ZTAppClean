//
//  SafetyScanEnricher.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Foundation

enum SafetyScanEnricher {
    /// Adds safety assessments, rule-matched candidates and keep recommendations
    /// to a raw scan payload. Generic candidate names are provided by the caller
    /// so the shared module does not depend on the Objective-C policy layer.
    static func enrich(raw: [String: Any],
                       bundleId: String?,
                       loaded: LoadedSafetyRules,
                       fileMatches: [RuleMatchItem] = [],
                       isGenericCandidateName: (String) -> Bool) -> [String: Any] {
        guard let rawDirectories = raw["directories"] as? [[String: Any]] else {
            var result = raw
            result["ruleset"] = loaded.info.dictionary
            return result
        }

        let matcher = SafetyRuleMatcher(rules: loaded.rules)
        var assessments: [String: SafetyAssessment] = [:]
        var nodesByPath: [String: DirectoryNode] = [:]

        for dict in rawDirectories {
            let node = ModelParser.directory(dict)
            nodesByPath[node.path] = node
            // Tree roots (such as an App Group section wrapper) have no
            // relative path and are not rule targets themselves.
            if node.relativePath.isEmpty { continue }
            let generic = node.cleanable && isGenericCandidateName(node.name)
            assessments[node.path] = matcher.assessment(relativePath: node.relativePath,
                                                        protectedFiles: node.protectedFiles,
                                                        genericAllowed: generic)
        }

        let enrichedDirectories = rawDirectories.map { dict -> [String: Any] in
            var copy = dict
            if let path = copy["path"] as? String, let assessment = assessments[path] {
                copy["safety"] = assessment.dictionary
            }
            return copy
        }

        var candidatesByPath: [String: [String: Any]] = [:]
        for dict in (raw["candidates"] as? [[String: Any]] ?? []) {
            guard let path = dict["path"] as? String else { continue }
            guard assessments[path]?.decision != .deny else { continue }
            var copy = dict
            if let assessment = assessments[path] {
                copy["safety"] = assessment.dictionary
            }
            candidatesByPath[path] = copy
        }

        for dict in enrichedDirectories {
            guard let path = dict["path"] as? String,
                  let assessment = assessments[path],
                  assessment.source == .remote,
                  assessment.decision == .allow || assessment.decision == .review,
                  (dict["cleanable"] as? Bool) == true else { continue }
            guard candidatesByPath[path] == nil else { continue }
            candidatesByPath[path] = dict
        }

        let candidates = candidatesByPath.values.sorted { lhs, rhs in
            let leftBytes = ModelParser.uint64(lhs, "bytes")
            let rightBytes = ModelParser.uint64(rhs, "bytes")
            if leftBytes != rightBytes { return leftBytes > rightBytes }
            return ModelParser.string(lhs, "relativePath")
                .localizedCaseInsensitiveCompare(ModelParser.string(rhs, "relativePath")) == .orderedAscending
        }

        let kept = enrichedDirectories
            .filter { dict in
                guard let path = dict["path"] as? String else { return false }
                return assessments[path]?.decision == .deny
            }
            .sorted { lhs, rhs in
                let leftBytes = ModelParser.uint64(lhs, "bytes")
                let rightBytes = ModelParser.uint64(rhs, "bytes")
                if leftBytes != rightBytes { return leftBytes > rightBytes }
                return ModelParser.string(lhs, "relativePath")
                    .localizedCaseInsensitiveCompare(ModelParser.string(rhs, "relativePath")) == .orderedAscending
            }

        let candidatePaths = Set(candidates.compactMap { $0["path"] as? String })
        var matchesByPath: [String: RuleMatchItem] = [:]
        for (path, node) in nodesByPath {
            guard let assessment = assessments[path] else { continue }
            let isCandidate = candidatePaths.contains(path) || assessment.decision == .deny
            let isRemoteMatch = assessment.source == .remote &&
                (assessment.decision == .deny || node.cleanable)
            guard isCandidate || isRemoteMatch else { continue }
            matchesByPath[path] = RuleMatchItem(path: node.path,
                                                relativePath: node.relativePath,
                                                name: node.name,
                                                isDirectory: true,
                                                bytes: node.bytes,
                                                fileCount: node.fileCount,
                                                dirCount: node.dirCount,
                                                protectedFiles: node.protectedFiles,
                                                safety: assessment)
        }
        for item in fileMatches {
            matchesByPath[item.path] = item
        }
        let ruleMatches = matchesByPath.values.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }

        let cleanableBytes = candidates.reduce(UInt64(0)) { partial, dict in
            partial + ModelParser.uint64(dict, "bytes")
        }

        var result = raw
        result["directories"] = enrichedDirectories
        result["candidates"] = candidates
        result["kept"] = kept
        result["ruleMatches"] = ruleMatches.map { item in
            var dict: [String: Any] = [
                "path": item.path,
                "relativePath": item.relativePath,
                "name": item.name,
                "isDirectory": item.isDirectory,
                "bytes": NSNumber(value: item.bytes),
                "fileCount": item.fileCount,
                "dirCount": item.dirCount,
                "protectedFiles": item.protectedFiles
            ]
            if let safety = item.safety { dict["safety"] = safety.dictionary }
            return dict
        }
        result["cleanableBytes"] = NSNumber(value: cleanableBytes)
        result["ruleset"] = loaded.info.dictionary
        return result
    }
}
