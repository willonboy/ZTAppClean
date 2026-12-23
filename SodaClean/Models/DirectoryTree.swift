//
//  DirectoryTree.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import Foundation

struct RemoteEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymlink: Bool
    let isRegular: Bool
    let bytes: UInt64
    let protected: Bool
    let cleanable: Bool
    let linkTarget: String
    let createdAt: Date?
    let modifiedAt: Date?

    var id: String { path }

    var timestampText: String {
        FileTimestamp.summary(createdAt: createdAt, modifiedAt: modifiedAt)
    }
}

extension RuleMatchItem {
    var remoteEntry: RemoteEntry {
        RemoteEntry(name: name,
                    path: path,
                    isDirectory: false,
                    isSymlink: false,
                    isRegular: true,
                    bytes: bytes,
                    protected: false,
                    cleanable: true,
                    linkTarget: "",
                    createdAt: nil,
                    modifiedAt: nil)
    }
}

struct DirectoryTreeNode: Identifiable, Hashable {
    let node: DirectoryNode
    let children: [DirectoryTreeNode]?

    var id: String { node.path }
}

struct DirectoryTreeRow: Identifiable {
    enum Content {
        case directory(DirectoryNode)
        case file(RemoteEntry)
        case status(String)
    }

    let id: String
    let depth: Int
    let content: Content
}

struct FilePreviewItem: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let tempDirectory: URL
}

struct QuickDeleteTarget: Identifiable {
    enum Content {
        case directory(DirectoryNode)
        case file(RemoteEntry)
    }

    let content: Content
    let path: String
    let displayName: String
    let bytes: UInt64
    let isDirectory: Bool
    let isSystemApp: Bool

    var id: String { path }

    init(directory node: DirectoryNode, isSystemApp: Bool = false) {
        content = .directory(node)
        path = node.path
        displayName = node.relativePath.isEmpty ? node.name : node.relativePath
        bytes = node.bytes
        isDirectory = true
        self.isSystemApp = isSystemApp
    }

    init(file entry: RemoteEntry, isSystemApp: Bool = false) {
        content = .file(entry)
        path = entry.path
        displayName = entry.name
        bytes = entry.bytes
        isDirectory = false
        self.isSystemApp = isSystemApp
    }

    var title: String {
        if isSystemApp { return L10n.text("高风险操作：确认删除系统应用内容？") }
        return isDirectory ? L10n.text("确认快速删除该目录？") : L10n.text("确认快速删除该文件？")
    }

    var message: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
        let base: String
        if isDirectory {
            base = L10n.format("将删除 %@（%@）及其中的全部文件（包括数据库文件）。仅沙盒固定目录本身受保护；删除不可逆，请确认已有备份。", displayName, size)
        } else {
            base = L10n.format("将删除文件 %@（%@）。删除不可逆，请确认已有备份。", displayName, size)
        }
        guard isSystemApp else { return base }
        return L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。") + "\n\n" + base
    }
}

enum DirectoryTreeBuilder {
    static func build(_ directories: [DirectoryNode]) -> [DirectoryTreeNode] {
        guard !directories.isEmpty else { return [] }
        // Group by actual path so multiple roots (app container + App Group
        // containers) can coexist even when their relative paths collide.
        let paths = Set(directories.map(\.path))
        var childrenByParent: [String: [DirectoryNode]] = [:]
        var roots: [DirectoryNode] = []
        for node in directories {
            let parent = (node.path as NSString).deletingLastPathComponent
            if paths.contains(parent) && parent != node.path {
                childrenByParent[parent, default: []].append(node)
            } else {
                roots.append(node)
            }
        }
        func build(_ nodes: [DirectoryNode], depth: Int) -> [DirectoryTreeNode] {
            guard depth < 64 else { return [] }
            let sorted = nodes.sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return sorted.map { node in
                let children = build(childrenByParent[node.path] ?? [], depth: depth + 1)
                return DirectoryTreeNode(node: node, children: children.isEmpty ? nil : children)
            }
        }
        return build(roots, depth: 0)
    }

    static func flattenedRows(_ nodes: [DirectoryTreeNode],
                              expanded: Set<String>,
                              entriesByDirectory: [String: [RemoteEntry]],
                              loadingPaths: Set<String>,
                              errors: [String: String],
                              depth: Int = 0) -> [DirectoryTreeRow] {
        var rows: [DirectoryTreeRow] = []
        for item in nodes {
            rows.append(DirectoryTreeRow(id: item.id, depth: depth, content: .directory(item.node)))
            guard expanded.contains(item.id) else { continue }
            let children = item.children ?? []
            if !children.isEmpty {
                rows.append(contentsOf: flattenedRows(children,
                                                      expanded: expanded,
                                                      entriesByDirectory: entriesByDirectory,
                                                      loadingPaths: loadingPaths,
                                                      errors: errors,
                                                      depth: depth + 1))
            }
            let path = item.node.path
            if let entries = entriesByDirectory[path] {
                let files = entries.filter { !$0.isDirectory }.sorted { lhs, rhs in
                    if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                if files.isEmpty {
                    if children.isEmpty {
                        rows.append(DirectoryTreeRow(id: "\(item.id)|empty",
                                                     depth: depth + 1,
                                                     content: .status(L10n.text("（空目录）"))))
                    }
                } else {
                    for file in files {
                        rows.append(DirectoryTreeRow(id: file.id, depth: depth + 1, content: .file(file)))
                    }
                }
            } else if let message = errors[path] {
                rows.append(DirectoryTreeRow(id: "\(item.id)|error",
                                             depth: depth + 1,
                                             content: .status(L10n.format("读取文件失败：%@", message))))
            } else {
                rows.append(DirectoryTreeRow(id: "\(item.id)|loading",
                                             depth: depth + 1,
                                             content: .status(L10n.text("正在读取文件..."))))
            }
        }
        return rows
    }

    static func parseRemoteEntries(_ rawEntries: [[String: Any]]) -> [RemoteEntry] {
        rawEntries.map { dict in
            RemoteEntry(
                name: ModelParser.string(dict, "name"),
                path: ModelParser.string(dict, "path"),
                isDirectory: ModelParser.bool(dict, "isDirectory"),
                isSymlink: ModelParser.bool(dict, "isSymlink"),
                isRegular: ModelParser.bool(dict, "isRegular"),
                bytes: ModelParser.uint64(dict, "bytes"),
                protected: ModelParser.bool(dict, "protected"),
                cleanable: ModelParser.bool(dict, "cleanable"),
                linkTarget: ModelParser.string(dict, "linkTarget"),
                createdAt: FileTimestamp.date(dict, "createdAt"),
                modifiedAt: FileTimestamp.date(dict, "modifiedAt")
            )
        }
    }
}

enum FilePreviewSupport {
    static let tempDirectoryName = "SodaClean/Previews"
    static let chunkBytes: UInt = 4 * 1024 * 1024
    static let maxPreviewBytes: UInt64 = 512 * 1024 * 1024

    static func sanitizedFileName(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        var name = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." {
            return "preview"
        }
        if name.utf8.count > 180 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let suffix = ext.isEmpty ? "" : "." + ext
            let maxStem = max(1, 180 - suffix.utf8.count)
            name = String(stem.prefix(maxStem)) + suffix
        }
        return name
    }
}

struct TreeDeleteSelection {
    let directories: [DirectoryNode]
    let files: [RemoteEntry]
    let root: String

    static let empty = TreeDeleteSelection(directories: [], files: [], root: "")

    var count: Int { directories.count + files.count }
    var isEmpty: Bool { count == 0 }
    var totalBytes: UInt64 {
        directories.reduce(UInt64(0)) { $0 + $1.bytes } + files.reduce(UInt64(0)) { $0 + $1.bytes }
    }
    var paths: [String] { directories.map(\.path) + files.map(\.path) }
    var hasFixedDirectory: Bool {
        directories.contains { QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath) }
    }

    var names: [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let directoryNames = directories.map(\.relativePath)
        let fileNames = files.map { entry -> String in
            guard !prefix.isEmpty, entry.path.hasPrefix(prefix) else { return entry.path }
            return String(entry.path.dropFirst(prefix.count))
        }
        return directoryNames + fileNames
    }

    var countDescription: String {
        if files.isEmpty { return L10n.format("%ld 个目录", directories.count) }
        if directories.isEmpty { return L10n.format("%ld 个文件", files.count) }
        return L10n.format("%ld 个目录和 %ld 个文件", directories.count, files.count)
    }

    var message: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: totalBytes), countStyle: .file)
        let namesText = names.prefix(8).joined(separator: L10n.text("、"))
        let suffix = names.count > 8 ? L10n.text(" 等") : ""
        return L10n.format("将删除选中的 %@（%@）：%@%@。目录将连同其中全部文件（包括数据库文件）一起删除，符号链接仅解除链接本身。删除不可逆，请确认已有备份。", countDescription, size, namesText, suffix)
    }
}

enum TreeSelectionPolicy {
    /// Keeps selection unambiguous: selecting an item clears selected ancestors
    /// and, for directories, selected descendants.
    static func toggle(path: String, selected: Set<String>, directoryPaths: Set<String>) -> Set<String> {
        guard !path.isEmpty else { return selected }
        var next = selected
        if next.remove(path) != nil { return next }
        for directory in next where directoryPaths.contains(directory) && path.hasPrefix(directory + "/") {
            next.remove(directory)
        }
        if directoryPaths.contains(path) {
            next = next.filter { !$0.hasPrefix(path + "/") }
        }
        next.insert(path)
        return next
    }

    static func selection(directories: [DirectoryNode],
                          files: [RemoteEntry],
                          selectedPaths: Set<String>,
                          scanRoot: String,
                          groupRoots: [String] = []) -> TreeDeleteSelection {
        selection(selectedDirectories: directories.filter { selectedPaths.contains($0.path) },
                  selectedFiles: files.filter { selectedPaths.contains($0.path) },
                  scanRoot: scanRoot,
                  groupRoots: groupRoots)
    }

    /// Builds a selection from only the selected nodes. Keeping the input small
    /// avoids filtering the entire scan tree on every selection change.
    static func selection(selectedDirectories: [DirectoryNode],
                          selectedFiles: [RemoteEntry],
                          scanRoot: String,
                          groupRoots: [String] = []) -> TreeDeleteSelection {
        let uniqueDirectories = selectedDirectories.filter {
            QuickDeletePolicy.canDeleteDirectory($0, scanRoot: scanRoot, groupRoots: groupRoots)
        }
        let directoryPaths = Set(uniqueDirectories.map(\.path))
        let topDirectories = uniqueDirectories.filter { node in
            !directoryPaths.contains { $0 != node.path && node.path.hasPrefix($0 + "/") }
        }
        let topDirectoryPaths = Set(topDirectories.map(\.path))
        var seenFiles = Set<String>()
        let topFiles = selectedFiles.filter { entry in
            guard !entry.isDirectory,
                  QuickDeletePolicy.canDeleteFile(entry, scanRoot: scanRoot, groupRoots: groupRoots),
                  !topDirectoryPaths.contains(where: { entry.path.hasPrefix($0 + "/") }),
                  seenFiles.insert(entry.path).inserted else { return false }
            return true
        }.sorted { $0.path < $1.path }
        return TreeDeleteSelection(directories: topDirectories,
                                   files: topFiles,
                                   root: scanRoot)
    }
}

enum AutomaticRetryPolicy {
    static let maxAttempts = 3

    static func shouldRetry(afterAttempt attempt: Int) -> Bool {
        attempt < maxAttempts
    }

    static func delay(afterAttempt attempt: Int) -> TimeInterval {
        switch attempt {
        case ..<1: return 0.5
        case 1: return 0.8
        case 2: return 1.5
        default: return 2.0
        }
    }
}
