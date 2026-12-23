//
//  IOSDeviceSetupView.swift
//  SodaCleanMac
//
//  Created by zt on 2026/12/22.
//

import SwiftUI

struct IOSDeviceSetupView: View {
    @ObservedObject var model: IOSDeviceSetupModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    steps
                    installerSection
                    deviceSection
                    accountSection
                    actionSection
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(minWidth: 780, minHeight: 720)
        .task {
            await model.refresh()
        }
        .task(id: model.loginPending) {
            await pollLoginIfNeeded()
        }
        .onChange(of: model.appleID) { _, _ in model.persistSettings() }
        .alert(L10n.text("提示"), isPresented: errorBinding) {
            Button(L10n.text("好"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("iOS 设备管理"))
                    .font(.title2.weight(.semibold))
                Text(L10n.text("首次使用或新增设备时运行。已保存的登录状态会自动复用。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(20)
    }

    private var steps: some View {
        HStack(spacing: 16) {
            stepBadge(1, L10n.text("连接设备"), done: model.deviceRows.contains(where: \.connected))
            stepBadge(2, L10n.text("登录 Apple ID"), done: model.isLoggedIn)
            stepBadge(3, L10n.text("安装"), done: model.selectedRow?.connected == true && model.selectedRow?.installState == IOSInstallState.installed)
            Spacer()
        }
    }

    private func stepBadge(_ index: Int, _ title: String, done: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(done ? Color.accentColor : Color.secondary.opacity(0.18))
                    .frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                } else {
                    Text("\(index)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
            }
            Text(title)
                .font(.caption)
                .foregroundStyle(done ? Color.primary : Color.secondary)
        }
    }

    private var installerSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(L10n.text("组件状态"))
                        .font(.headline)
                    Spacer()
                    Button(L10n.text("重新检查")) {
                        Task { await model.refresh() }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }
                HStack {
                    Text(L10n.text("签名组件"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.ciderAvailable ? L10n.text("已就绪") : L10n.text("未就绪"))
                        .foregroundStyle(model.ciderAvailable ? Color.green : Color.orange)
                }
                .font(.callout)
                if let ciderError = model.doctor?.cider.error, !ciderError.isEmpty {
                    Text(ciderError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !model.ciderAvailable {
                    Button {
                        Task { await model.prepareCider() }
                    } label: {
                        if model.isPreparingCider {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label(L10n.text("下载并校验签名组件"), systemImage: "arrow.down.circle")
                        }
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var deviceSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("设备"))
                        .font(.headline)
                    Spacer()
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Label(L10n.text("刷新设备"), systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(model.isBusy)
                }
                if let deviceError = model.doctor?.deviceError, !deviceError.isEmpty {
                    Text(L10n.format("设备枚举失败：%@", deviceError))
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                        .textSelection(.enabled)
                }
                if model.deviceRows.isEmpty {
                    Text(L10n.text("未发现设备。请用数据线连接 iPhone，解锁并点“信任此电脑”。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.deviceRows) { row in
                        deviceRow(row)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private func deviceRow(_ row: IOSDeviceRow) -> some View {
        let selected = model.selectedUDID == row.udid
        return HStack(alignment: .top, spacing: 10) {
            Button {
                model.selectDevice(row.udid)
            } label: {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 16))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(row.name)
                        .font(.body.weight(.medium))
                    if row.connected {
                        Text(L10n.text("已连接"))
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text(L10n.text("离线"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(row.udid)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if row.connected {
                    switch row.installState {
                    case IOSInstallState.installed:
                        if let record = row.record {
                            Text(expiryText(record))
                                .font(.caption)
                                .foregroundStyle(record.isExpired ? Color.red : Color.secondary)
                        } else {
                            Text(L10n.text("已安装"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case IOSInstallState.notInstalled:
                        Text(L10n.text("未安装"))
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    default:
                        Text(L10n.text("无法检测安装状态"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let record = row.record {
                    Text(expiryText(record))
                        .font(.caption)
                        .foregroundStyle(record.isExpired ? Color.red : Color.secondary)
                } else {
                    Text(L10n.text("本机无安装记录"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let record = row.record {
                Button(L10n.text("续签")) {
                    Task { await model.refreshSignature(for: row.udid) }
                }
                .controlSize(.small)
                .disabled(!row.connected || model.isBusy)
                .help(L10n.format("续签 %@", record.name))
            }
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.10) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { model.selectDevice(row.udid) }
    }

    private var accountSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.text("Apple ID"))
                        .font(.headline)
                    Spacer()
                    Text(accountStatusText)
                        .font(.caption)
                        .foregroundStyle(model.isLoggedIn ? Color.green : Color.orange)
                }
                if model.isLoggedIn {
                    if let appleID = model.loggedInAppleID {
                        Text(L10n.format("当前 Apple ID：%@", appleID))
                            .font(.callout.weight(.medium))
                            .textSelection(.enabled)
                    } else {
                        Text(L10n.text("已登录 Apple ID"))
                            .font(.callout.weight(.medium))
                    }
                    HStack {
                        Button(L10n.text("检查登录状态")) {
                            Task { await model.checkLogin() }
                        }
                        .disabled(model.isBusy)
                        Button(L10n.text("退出登录")) {
                            Task { await model.logout() }
                        }
                        .disabled(model.isBusy)
                        if model.isLoggingOut {
                            ProgressView().controlSize(.mini)
                        }
                    }
                } else {
                    if let accountError = model.doctor?.accountError, !accountError.isEmpty {
                        Text(L10n.format("读取失败：%@", accountError))
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                            .textSelection(.enabled)
                    }
                    TextField(L10n.text("Apple ID 邮箱（可选）"), text: $model.appleID)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button(L10n.text("打开终端登录")) {
                            model.openLoginTerminal()
                        }
                        .disabled(model.isBusy)
                        Button(L10n.text("检查登录状态")) {
                            Task { await model.checkLogin() }
                        }
                        .disabled(model.isBusy)
                        if model.loginPending {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
                Text(L10n.text("仅支持一个 Apple ID 账号；密码和验证码只在终端输入，不会保存在本应用。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var accountStatusText: String {
        if model.isLoggedIn {
            return L10n.text("已登录")
        }
        if let error = model.doctor?.accountError, !error.isEmpty {
            return L10n.text("读取失败")
        }
        return L10n.text("未登录")
    }

    private var actionSection: some View {
        HStack(spacing: 12) {
            if let row = model.selectedRow, row.record != nil {
                Button {
                    Task { await model.refreshSignature(for: row.udid) }
                } label: {
                    Label(L10n.text("续签选中设备"), systemImage: "clock.arrow.circlepath")
                }
                .disabled(!row.connected || model.isBusy)
            }

            Button {
                Task { await model.refresh() }
            } label: {
                Label(L10n.text("刷新状态"), systemImage: "arrow.clockwise")
            }
            .disabled(model.isBusy)

            Spacer()
            Text(model.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var canInstall: Bool {
        model.selectedRow?.connected == true
            && !model.isBusy
            && model.isLoggedIn
            && model.ciderAvailable
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                Task { await model.installSelected() }
            } label: {
                Label(L10n.text("安装到选中设备"), systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canInstall)
            if model.isInstalling {
                ProgressView()
                    .controlSize(.mini)
            }
            Text(L10n.text("签名约 7 天有效，到期前可在此续签。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button(L10n.text("稍后")) { dismiss() }
            Button(L10n.text("完成")) { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private func expiryText(_ record: IOSInstallRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        if record.isExpired {
            return L10n.format("已过期 · %@", formatter.string(from: record.expiresAt))
        }
        return L10n.format("已安装 · 到期 %@ · 剩余 %ld 天",
                           formatter.string(from: record.expiresAt),
                           record.remainingDays)
    }

    private func pollLoginIfNeeded() async {
        guard model.loginPending else { return }
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled || !model.loginPending {
                return
            }
            await model.checkLogin()
            if model.isLoggedIn {
                return
            }
        }
    }
}
