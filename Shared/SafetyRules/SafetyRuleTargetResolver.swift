//
//  SafetyRuleTargetResolver.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Darwin
import Foundation

/// Resolves file-targeted rules by checking concrete paths and enumerating
/// bounded file-glob prefixes. Directory targets are already present in the
/// scan tree and are not resolved here.
enum SafetyRuleTargetResolver {
    private struct FileInfo {
        let isDirectory: Bool
        let isRegular: Bool
        let isSymlink: Bool
        let size: UInt64
    }

    static func resolve(root: String,
                        extraRoots: [String] = [],
                        directories: [DirectoryNode],
                        loaded: LoadedSafetyRules,
                        maxItems: Int = 2000,
                        maxVisited: Int = 20_000) -> [RuleMatchItem] {
        guard loaded.source == .remote else { return [] }
        func normalizedRoot(_ raw: String) -> String {
            var value = raw
            while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
            return value
        }
        let roots = ([root] + extraRoots).map(normalizedRoot).filter { !$0.isEmpty }
        guard !roots.isEmpty else { return [] }

        let matcher = SafetyRuleMatcher(rules: loaded.rules)
        var results: [RuleMatchItem] = []
        var seen = Set<String>()
        var visited = 0

        for rootPath in roots {
            if results.count >= maxItems || visited >= maxVisited { break }
            for rule in loaded.rules {
                if results.count >= maxItems || visited >= maxVisited { break }
                let pathHasWildcard = rule.path.contains("*")
                if !pathHasWildcard {
                    let relative = normalizeRelative(rule.path)
                    guard !relative.isEmpty else { continue }
                    let full = rootPath + "/" + relative
                    guard let info = fileInfo(full), info.isRegular, !info.isSymlink else { continue }
                    append(rule: rule,
                           path: full,
                           relativePath: relative,
                           bytes: info.size,
                           matcher: matcher,
                           results: &results,
                           seen: &seen)
                    continue
                }

                guard isFilePattern(rule) else { continue }
                let fixed = fixedPrefix(for: rule)
                let trimmed = fixed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard trimmed.split(separator: "/").count >= 2 else { continue }
                let startFull = rootPath + "/" + trimmed
                guard let info = fileInfo(startFull), info.isDirectory, !info.isSymlink else { continue }
                walk(directory: startFull,
                     relative: trimmed,
                     depth: 0,
                     rule: rule,
                     matcher: matcher,
                     results: &results,
                     seen: &seen,
                     visited: &visited,
                     maxItems: maxItems,
                     maxVisited: maxVisited)
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
    }

    private static func walk(directory: String,
                             relative: String,
                             depth: Int,
                             rule: SafetyRule,
                             matcher: SafetyRuleMatcher,
                             results: inout [RuleMatchItem],
                             seen: inout Set<String>,
                             visited: inout Int,
                             maxItems: Int,
                             maxVisited: Int) {
        guard depth <= 16, results.count < maxItems, visited < maxVisited else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        for name in names {
            guard results.count < maxItems, visited < maxVisited else { return }
            visited += 1
            let full = directory + "/" + name
            let childRelative = relative + "/" + name
            guard let info = fileInfo(full), !info.isSymlink else { continue }
            if info.isRegular {
                if matcher.matches(rule, relativePath: childRelative) {
                    append(rule: rule,
                           path: full,
                           relativePath: childRelative,
                           bytes: info.size,
                           matcher: matcher,
                           results: &results,
                           seen: &seen)
                }
            } else if info.isDirectory {
                walk(directory: full,
                     relative: childRelative,
                     depth: depth + 1,
                     rule: rule,
                     matcher: matcher,
                     results: &results,
                     seen: &seen,
                     visited: &visited,
                     maxItems: maxItems,
                     maxVisited: maxVisited)
            }
        }
    }

    private static func append(rule: SafetyRule,
                               path: String,
                               relativePath: String,
                               bytes: UInt64,
                               matcher: SafetyRuleMatcher,
                               results: inout [RuleMatchItem],
                               seen: inout Set<String>) {
        guard seen.insert(path).inserted else { return }
        let assessment = matcher.assessment(relativePath: relativePath,
                                            protectedFiles: 0,
                                            genericAllowed: false)
        let name = relativePath.split(separator: "/").last.map(String.init) ?? relativePath
        results.append(RuleMatchItem(path: path,
                                     relativePath: relativePath,
                                     name: name,
                                     isDirectory: false,
                                     bytes: bytes,
                                     fileCount: 1,
                                     dirCount: 0,
                                     protectedFiles: 0,
                                     safety: assessment))
    }

    private static func isFilePattern(_ rule: SafetyRule) -> Bool {
        let last = rule.path.split(separator: "/").last.map(String.init) ?? ""
        guard last.contains("*") else { return false }
        return last.contains(".") || last.contains("\\.")
    }

    private static func fixedPrefix(for rule: SafetyRule) -> String {
        if rule.match == .regex {
            return (try? PathRegex(pattern: rule.path))?.literalPrefix ?? ""
        }
        var parts: [String] = []
        for component in rule.path.split(separator: "/").map(String.init) {
            if component.contains("*") { break }
            parts.append(component)
        }
        return parts.joined(separator: "/")
    }

    private static func normalizeRelative(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix("/") { result.removeFirst() }
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func fileInfo(_ path: String) -> FileInfo? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        return FileInfo(isDirectory: mode == S_IFDIR,
                        isRegular: mode == S_IFREG,
                        isSymlink: mode == S_IFLNK,
                        size: UInt64(st.st_size))
    }
}
