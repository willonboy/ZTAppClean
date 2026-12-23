//
//  DeviceAuthorizationView.swift
//  SodaClean
//
//  Created by zt on 2026/12/22.
//

import SwiftUI

/// Presents pairing and modify-approval requests as an in-app overlay. An
/// overlay is used instead of a system alert/sheet so the request is shown
/// reliably when the main screen and the Advanced Tools sheet are both in the
/// hierarchy.
struct AuthorizationPromptModifier: ViewModifier {
    @ObservedObject var server: CommandServer
    var isEnabled: Bool = true

    func body(content: Content) -> some View {
        if isEnabled {
            content.overlay {
                AuthorizationOverlay(server: server)
            }
        } else {
            content
        }
    }
}

extension View {
    func authorizationPrompts(server: CommandServer, isEnabled: Bool = true) -> some View {
        modifier(AuthorizationPromptModifier(server: server, isEnabled: isEnabled))
    }
}

private struct AuthorizationOverlay: View {
    @ObservedObject var server: CommandServer

    var body: some View {
        Group {
            if let prompt = server.pairingPrompt {
                dimmed {
                    PairingApprovalCard(prompt: prompt,
                                        onAllow: server.approvePairing,
                                        onDeny: server.denyPairing)
                }
            }
        }
    }

    private func dimmed<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.32)
                .ignoresSafeArea()
            content()
                .padding(20)
                .frame(maxWidth: 460)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
        }
        .transition(.opacity)
    }
}

private struct PairingApprovalCard: View {
    let prompt: BridgePairingPrompt
    let onAllow: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("新 Mac 连接请求"))
                .font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.format("Mac：%@", prompt.clientName))
                Text(L10n.format("地址：%@", prompt.address))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Text(L10n.text("确认这是你的 Mac 后点击允许。授权后这台 Mac 可以读取、修改和删除本机的应用容器。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L10n.text("拒绝"), role: .cancel, action: onDeny)
                Button(L10n.text("允许"), action: onAllow)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

