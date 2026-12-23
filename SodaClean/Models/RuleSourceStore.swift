//
//  RuleSourceStore.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import Combine
import Foundation

enum RuleSourceStoreError: LocalizedError {
    case invalidName
    case invalidURL
    case duplicateURL
    case builtInURL

    var errorDescription: String? {
        switch self {
        case .invalidName: return L10n.text("请输入规则源名称")
        case .invalidURL: return L10n.text("请输入有效的 HTTPS 规则地址")
        case .duplicateURL: return L10n.text("该规则地址已存在")
        case .builtInURL: return L10n.text("内置规则已启用，请直接替换为你的规则地址")
        }
    }
}

@MainActor
final class RuleSourceStore: ObservableObject {
    @Published private(set) var sources: [RuleSource] = []

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("SodaClean", isDirectory: true)
                .appendingPathComponent("rule-sources.json")
        }
        load()
    }

    @discardableResult
    func add(name: String, url: String, enabled: Bool = true) throws -> RuleSource {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RuleSourceValidation.isValidURL(trimmedURL) else { throw RuleSourceStoreError.invalidURL }
        guard trimmedURL != RuleSourceDefaults.builtInTemplate else {
            throw RuleSourceStoreError.builtInURL
        }
        guard !sources.contains(where: { $0.urlTemplate == trimmedURL }) else {
            throw RuleSourceStoreError.duplicateURL
        }
        let resolvedName = trimmedName.isEmpty
            ? (URL(string: trimmedURL)?.host ?? L10n.text("自定义规则源"))
            : trimmedName
        let source = RuleSource(id: UUID(),
                                name: resolvedName,
                                urlTemplate: trimmedURL,
                                enabled: enabled,
                                addedAt: Date(),
                                lastFetchedAt: nil,
                                lastError: nil)
        sources.append(source)
        save()
        return source
    }

    func remove(_ source: RuleSource) {
        sources.removeAll { $0.id == source.id }
        save()
    }

    func replaceAll(_ newSources: [RuleSource]) {
        sources = newSources
        save()
    }

    func setEnabled(_ enabled: Bool, for source: RuleSource) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].enabled = enabled
        save()
    }

    func updateStatus(for sourceID: UUID, error: String?, fetchedAt: Date?) {
        guard let index = sources.firstIndex(where: { $0.id == sourceID }) else { return }
        if let error {
            sources[index].lastError = error
        } else {
            sources[index].lastError = nil
        }
        if let fetchedAt {
            sources[index].lastFetchedAt = fetchedAt
        }
        save()
    }

    private func load() {
        do {
            let data = try Data(contentsOf: fileURL)
            sources = try JSONDecoder().decode([RuleSource].self, from: data)
        } catch {
            sources = []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(sources)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // The source list is user configuration; a failed write is non-fatal
            // and will be retried on the next change.
        }
    }
}
