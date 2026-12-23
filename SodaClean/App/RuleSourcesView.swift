//
//  RuleSourcesView.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import SwiftUI

struct RuleSourcesView: View {
    @ObservedObject var store: RuleSourceStore
    let bundleId: String
    var showsCloseButton: Bool = true
    @Environment(\.dismiss) private var dismiss
    @State private var showAdd = false

    var body: some View {
        List {
            Section(L10n.text("内置规则")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(RuleSourceDefaults.builtInName)
                    Text(RuleSourceDefaults.builtInTemplate)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text(L10n.text("仓库内置规则，始终启用。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section(L10n.text("自定义规则源")) {
                if store.sources.isEmpty {
                    Text(L10n.text("尚未添加自定义规则源"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(store.sources) { source in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(source.name)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { source.enabled },
                                set: { store.setEnabled($0, for: source) }
                            ))
                            .labelsHidden()
                        }
                        Text(source.urlTemplate)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let error = source.lastError, !error.isEmpty {
                            Text(SafetyRuleErrorText.localized(error))
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                        HStack {
                            if let fetchedAt = source.lastFetchedAt {
                                Text(L10n.format("最近获取：%@", FileTimestamp.format(fetchedAt)))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                store.remove(source)
                            } label: {
                                Text(L10n.text("删除"))
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 2)
                }
                Button {
                    showAdd = true
                } label: {
                    Label(L10n.text("添加规则源"), systemImage: "plus")
                }
            }

            Section(L10n.text("说明")) {
                Text(L10n.text("规则源会决定哪些文件和目录被标记为可清理。请只添加你信任的来源。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(L10n.text("如果规则地址包含 {bundleId}，该服务器会知道你安装了哪些应用。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(L10n.text("规则源"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("关闭")) { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            AddRuleSourceView(store: store, bundleId: bundleId)
        }
    }
}

struct AddRuleSourceView: View {
    @ObservedObject var store: RuleSourceStore
    let bundleId: String
    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var url: String = RuleSourceDefaults.builtInTemplate
    @State private var errorMessage: String?
    @State private var validationMessage: String?
    @State private var validationError: String?
    @State private var isValidating = false
    @State private var validationPassed = false
    @State private var showScanner = false

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.text("规则源")) {
                    TextField(L10n.text("名称"), text: $name)
                    TextField(L10n.text("规则地址"), text: $url, axis: .vertical)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button {
                            showScanner = true
                        } label: {
                            Label(L10n.text("扫描二维码"), systemImage: "qrcode.viewfinder")
                        }
                        Spacer()
                        Button(L10n.text("恢复默认地址")) {
                            url = RuleSourceDefaults.builtInTemplate
                        }
                    }
                    Button {
                        testSource()
                    } label: {
                        Label(L10n.text("测试规则源"), systemImage: "checkmark.shield")
                    }
                    .disabled(isValidating || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if isValidating {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(L10n.text("正在校验规则源..."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let validationMessage {
                        Text(validationMessage)
                            .font(.caption)
                            .foregroundStyle(validationPassed ? .green : .red)
                    }
                    if validationError != nil, !validationPassed {
                        Button(L10n.text("保存但禁用")) {
                            saveDisabled()
                        }
                        .font(.caption)
                    }
                    Text(L10n.text("默认地址已填入项目内置规则；可以直接删除并填写你自己找到的规则 URL，也可以扫描规则二维码。保存前需要先测试规则格式。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.text("未选择应用容器，无法校验规则格式"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                Section(L10n.text("安全提示")) {
                    Text(L10n.text("规则源可以标记哪些文件和目录可清理。请只添加你信任的来源，并在删除前完成备份。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("地址包含 {bundleId} 时，该服务器会知道你安装了哪些应用。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(L10n.text("添加规则源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("取消")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("保存")) { save() }
                        .disabled(isValidating ||
                                  !validationPassed ||
                                  url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onChange(of: url) { _ in
                validationPassed = false
                validationMessage = nil
                validationError = nil
            }
            .sheet(isPresented: $showScanner) {
                QrCodeScannerView { code in
                    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard RuleSourceValidation.isValidURL(trimmed) else {
                        errorMessage = L10n.text("二维码不是有效的 HTTPS 规则地址")
                        return
                    }
                    url = trimmed
                    errorMessage = nil
                    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let host = URL(string: trimmed)?.host,
                       !host.isEmpty {
                        name = host
                    }
                }
            }
        }
    }

    private func testSource() {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            validationPassed = false
            validationError = L10n.text("未选择应用容器，无法校验规则格式")
            validationMessage = validationError
            return
        }
        guard trimmed != RuleSourceDefaults.builtInTemplate else {
            validationPassed = false
            validationError = L10n.text("内置规则已启用，请直接替换为你的规则地址")
            validationMessage = validationError
            return
        }
        guard RuleSourceValidation.isValidURL(trimmed) else {
            validationPassed = false
            validationError = L10n.text("请输入有效的 HTTPS 规则地址")
            validationMessage = validationError
            return
        }
        isValidating = true
        validationPassed = false
        validationError = nil
        validationMessage = nil
        Task {
            let result = await SafetyRuleRepository.shared.validateSource(urlTemplate: trimmed,
                                                                          bundleId: bundleId)
            isValidating = false
            if let error = result.error {
                validationError = error
                validationMessage = L10n.format("规则源校验失败：%@", SafetyRuleErrorText.localized(error))
            } else {
                validationError = nil
                validationMessage = L10n.format("规则格式有效：%ld 条规则", result.ruleCount)
                validationPassed = true
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let host = URL(string: trimmed)?.host,
                   !host.isEmpty {
                    name = host
                }
            }
        }
    }

    private func save() {
        guard validationPassed else {
            validationMessage = L10n.text("请先测试规则源格式")
            return
        }
        do {
            let source = try store.add(name: name, url: url)
            store.updateStatus(for: source.id, error: nil, fetchedAt: Date())
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveDisabled() {
        do {
            let source = try store.add(name: name, url: url, enabled: false)
            store.updateStatus(for: source.id, error: validationError, fetchedAt: nil)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
