//
//  DirectoryViews.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import QuickLook
import SwiftUI
import UIKit

struct CandidateRow: View {
    let node: DirectoryNode
    let selected: Bool
    let onToggle: () -> Void
    let onExport: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(selected ? L10n.text("取消选择") : L10n.text("选择"))

            VStack(alignment: .leading, spacing: 3) {
                Text(node.relativePath)
                    .font(.footnote.monospaced())
                    .lineLimit(2)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(CleanerViewModel.formatBytes(node.bytes))
                    Text(L10n.format("%ld 文件", node.fileCount))
                    if node.protectedFiles > 0 {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                    }
                    if node.unreadable {
                        Text(L10n.text("不可读")).foregroundStyle(.red)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button(L10n.text("导出"), action: onExport)
                .font(.caption)
                .buttonStyle(.bordered)
        }
    }
}

struct DirectoryRow: View {
    let node: DirectoryNode

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(node.relativePath)
                    .font(.caption.monospaced())
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(CleanerViewModel.formatBytes(node.bytes))
                    Text(L10n.format("%ld 文件", node.fileCount))
                    if node.cleanable {
                        Text(L10n.text("可删除")).foregroundStyle(Color.accentColor)
                    }
                    if node.protectedFiles > 0 {
                        Text(L10n.text("有风险")).foregroundStyle(.orange)
                    }
                    if node.unreadable {
                        Text(L10n.text("不可读")).foregroundStyle(.red)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

struct AppIconBadge: View {
    let container: InstalledContainer
    var size: CGFloat = 46

    private var initial: String {
        let trimmed = container.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "?" }
        return String(first).uppercased()
    }

    private var hue: Double {
        let source = container.identifier.isEmpty ? container.displayName : container.identifier
        let sum = source.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 360 }
        return Double(sum) / 360.0
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.55, brightness: 0.9),
                        Color(hue: hue, saturation: 0.68, brightness: 0.72),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay {
                Text(initial)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

struct AppContainerRow: View {
    let container: InstalledContainer
    let size: UInt64?
    let deletionStats: DeletionStats

    var body: some View {
        HStack(spacing: 12) {
            AppIconBadge(container: container)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(container.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let size {
                        Text(CleanerViewModel.formatBytes(size))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.text("计算大小..."))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                if !container.identifier.isEmpty {
                    Text(container.identifier)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if container.isSystemApp {
                    Text(L10n.text("系统应用 · 高风险"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
                if deletionStats.bytes > 0 {
                    Text(L10n.format("本机已删 %@", CleanerViewModel.formatBytes(deletionStats.bytes)))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct AppPickerView: View {
    @Environment(\.dismiss) private var dismiss

    let containers: [InstalledContainer]
    @ObservedObject var sizesStore: ContainerSizeStore
    let deletionStats: [String: DeletionStats]
    let onSelect: (InstalledContainer) -> Void
    @State private var query: String = ""

    private var sizes: [String: UInt64] {
        sizesStore.sizes
    }

    private var filtered: [InstalledContainer] {
        containers.filtered(matching: query).sortedByDiskSize(sizes)
    }

    var body: some View {
        NavigationStack {
            List(filtered) { container in
                Button {
                    onSelect(container)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(container.displayName)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(L10n.text(container.kind))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Spacer()
                            if let size = sizes[container.id] {
                                Text(CleanerViewModel.formatBytes(size))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.primary)
                            } else {
                                Text(L10n.text("计算大小..."))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if container.isSystemApp {
                            Text(L10n.text("系统应用 · 高风险"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                        if let deleted = deletionStats[container.path], deleted.bytes > 0 {
                            Text(L10n.format("本机已删 %@", CleanerViewModel.formatBytes(deleted.bytes)))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.orange)
                        }
                        Text(container.path)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $query, prompt: Text(L10n.text("搜索名称")))
            .navigationTitle(L10n.text("选择应用容器"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("关闭")) { dismiss() }
                }
            }
            .overlay {
                if filtered.isEmpty {
                    ContentUnavailableView(L10n.text("没有匹配的容器"), systemImage: "tray")
                }
            }
        }
    }
}

struct SafetyBadge: View {
    let assessment: SafetyAssessment?

    var body: some View {
        if let assessment {
            Text(label(for: assessment))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color(for: assessment))
        }
    }

    private func label(for assessment: SafetyAssessment) -> String {
        switch assessment.decision {
        case .allow:
            if assessment.source == .remote {
                return assessment.sourceName ?? L10n.text("远程规则")
            }
            return L10n.text("通用规则")
        case .deny:
            return L10n.text("建议保留")
        case .review:
            return L10n.text("有风险")
        }
    }

    private func color(for assessment: SafetyAssessment) -> Color {
        switch assessment.decision {
        case .allow: return .green
        case .deny: return .red
        case .review: return .orange
        }
    }
}

struct RuleMatchRow: View {
    let node: DirectoryNode
    let selected: Bool
    let selectable: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .opacity(selectable ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!selectable)
            .accessibilityLabel(selected ? L10n.text("取消选择") : L10n.text("选择"))

            VStack(alignment: .leading, spacing: 3) {
                Text(node.relativePath)
                    .font(.footnote.monospaced())
                    .lineLimit(2)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(CleanerViewModel.formatBytes(node.bytes))
                    Text(L10n.format("%ld 文件", node.fileCount))
                    SafetyBadge(assessment: node.safety)
                    if node.protectedFiles > 0, node.safety?.decision != .review {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let assessment = node.safety,
                   assessment.decision != .allow,
                   let reason = assessment.reason,
                   !reason.isEmpty {
                    Text(SafetyReasonText.localized(reason))
                        .font(.caption2)
                        .foregroundStyle(assessment.decision == .deny ? .red : .secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }

}

struct RuleMatchItemRow: View {
    let item: RuleMatchItem
    let selected: Bool
    let selectable: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .opacity(selectable ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!selectable)
            .accessibilityLabel(selected ? L10n.text("取消选择") : L10n.text("选择"))

            Image(systemName: item.isDirectory ? "folder" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.relativePath)
                    .font(.footnote.monospaced())
                    .lineLimit(2)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Text(CleanerViewModel.formatBytes(item.bytes))
                    if item.isDirectory {
                        Text(L10n.format("%ld 文件", item.fileCount))
                    }
                    SafetyBadge(assessment: item.safety)
                    if item.protectedFiles > 0, item.safety?.decision != .review {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if let assessment = item.safety,
                   assessment.decision != .allow,
                   let reason = assessment.reason,
                   !reason.isEmpty {
                    Text(SafetyReasonText.localized(reason))
                        .font(.caption2)
                        .foregroundStyle(assessment.decision == .deny ? .red : .secondary)
                }
            }

            Spacer(minLength: 0)
        }
    }

}

struct DirectoryTreeRowView: View {
    let row: DirectoryTreeRow
    let expanded: Bool
    let isLoadingPreview: Bool
    let canQuickDelete: Bool
    let isSelected: Bool
    let isSelectable: Bool
    let onToggleSelection: (() -> Void)?
    let onToggleDirectory: (DirectoryNode) -> Void
    let onPreviewFile: (RemoteEntry) -> Void
    let onQuickDeleteDirectory: (DirectoryNode) -> Void
    let onQuickDeleteFile: (RemoteEntry) -> Void
    let onExportDirectory: ((DirectoryNode) -> Void)?

    var body: some View {
        switch row.content {
        case .directory(let node):
            HStack(alignment: .top, spacing: 8) {
                selectionControl(label: node.name.isEmpty ? node.relativePath : node.name)
                Button {
                    onToggleDirectory(node)
                } label: {
                    directoryLabel(node)
                }
                .buttonStyle(.plain)
                if node.cleanable, let onExportDirectory {
                    exportButton(label: node.name.isEmpty ? node.relativePath : node.name) {
                        onExportDirectory(node)
                    }
                }
                if canQuickDelete {
                    quickDeleteButton(label: L10n.format("快速删除 %@", node.name.isEmpty ? node.relativePath : node.name)) {
                        onQuickDeleteDirectory(node)
                    }
                }
            }
            .padding(.leading, CGFloat(row.depth) * 14)
        case .file(let entry):
            HStack(alignment: .top, spacing: 8) {
                selectionControl(label: entry.name)
                Button {
                    onPreviewFile(entry)
                } label: {
                    fileLabel(entry)
                }
                .buttonStyle(.plain)
                .disabled(isLoadingPreview)
                if canQuickDelete {
                    quickDeleteButton(label: L10n.format("快速删除 %@", entry.name)) {
                        onQuickDeleteFile(entry)
                    }
                    .disabled(isLoadingPreview)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 14)
        case .status(let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, CGFloat(row.depth) * 14 + (onToggleSelection == nil ? 0 : 32))
        }
    }

    @ViewBuilder
    private func selectionControl(label: String) -> some View {
        if let onToggleSelection {
            Button(action: onToggleSelection) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .opacity(isSelectable ? 1 : 0.35)
                    .frame(width: 24, height: 28, alignment: .top)
            }
            .buttonStyle(.plain)
            .disabled(!isSelectable)
            .accessibilityLabel(selectionAccessibilityLabel(label: label))
        }
    }

    private func selectionAccessibilityLabel(label: String) -> String {
        guard isSelectable else { return L10n.text("沙盒固定目录不可选择") }
        return isSelected ? L10n.format("取消选择 %@", label) : L10n.format("选择 %@", label)
    }

    private func exportButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "square.and.arrow.up")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.format("导出 %@", label))
    }

    private func quickDeleteButton(label: String, action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            Image(systemName: "trash")
                .font(.caption)
                .foregroundStyle(.red)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func directoryLabel(_ node: DirectoryNode) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.name.isEmpty ? node.relativePath : node.name)
                    .font(.footnote.monospaced())
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(CleanerViewModel.formatBytes(node.bytes))
                        .lineLimit(1)
                    Text(L10n.format("%ld 文件", node.fileCount))
                        .lineLimit(1)
                    if node.protectedFiles > 0, node.safety?.decision != .review {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    if node.unreadable {
                        Text(L10n.text("不可读"))
                            .foregroundStyle(.red)
                            .lineLimit(1)
                    }
                    if let assessment = node.safety, assessment.decision != .allow {
                        SafetyBadge(assessment: assessment)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func fileLabel(_ entry: RemoteEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: fileIcon(entry))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.footnote.monospaced())
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                HStack(spacing: 6) {
                    Text(CleanerViewModel.formatBytes(entry.bytes))
                    if entry.isSymlink {
                        Text(L10n.text("符号链接")).foregroundStyle(.secondary)
                    }
                    if entry.protected {
                        Text(L10n.text("有风险")).foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                if !entry.timestampText.isEmpty {
                    Text(entry.timestampText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isLoadingPreview {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "eye")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func fileIcon(_ entry: RemoteEntry) -> String {
        if entry.isSymlink { return "link" }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff":
            return "photo"
        case "mp4", "mov", "m4v", "avi", "mkv", "webm":
            return "film"
        case "mp3", "wav", "m4a", "aac", "flac":
            return "music.note"
        case "txt", "log", "md", "json", "xml", "plist", "csv", "html", "htm", "js", "css", "swift", "m", "h":
            return "doc.text"
        case "pdf":
            return "doc.richtext"
        case "db", "sqlite", "sqlite3":
            return "cylinder"
        default:
            return "doc"
        }
    }
}

struct FilePreviewSheet: View {
    let item: FilePreviewItem
    let onClose: () -> Void
    @State private var showOpenIn = false

    private var isPreviewable: Bool {
        QLPreviewController.canPreview(item.url as NSURL)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(item.name)
                    .font(.footnote.monospaced())
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 132)
                HStack(spacing: 10) {
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("关闭预览"))
                    Spacer(minLength: 8)
                    Button {
                        showOpenIn = true
                    } label: {
                        Label(L10n.text("用其他 App 打开"), systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if isPreviewable {
                QuickLookPreview(url: item.url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                unavailableView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $showOpenIn) {
            ActivityView(items: [item.url])
        }
    }

    private var unavailableView: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(L10n.text("该文件类型无法在应用内预览"))
                .font(.headline)
            Text(item.name)
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Button {
                showOpenIn = true
            } label: {
                Label(L10n.text("用其他 App 打开"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }
}

struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController,
                               previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
}
