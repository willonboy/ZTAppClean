//
//  ContentView.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = CleanerViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAdvancedTools = false

    var body: some View {
        NavigationStack {
            AppListHomeView(viewModel: viewModel) {
                showAdvancedTools = true
            }
            .navigationDestination(for: InstalledContainer.self) { container in
                ContainerDetailView(viewModel: viewModel, container: container)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.handleAppBecameActive()
            }
        }
        .sheet(isPresented: $showAdvancedTools) {
            AdvancedToolsView(viewModel: viewModel)
        }
        .sheet(item: $viewModel.previewItem, onDismiss: {
            viewModel.cleanupPreviewCache()
        }) { item in
            FilePreviewSheet(item: item) {
                viewModel.cleanupPreviewCache()
            }
        }
        .sheet(item: $viewModel.shareItem) { item in
            ActivityView(items: [item.url])
        }
        .alert(L10n.text("提示"), isPresented: errorBinding) {
            Button(L10n.text("好"), role: .cancel) { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .authorizationPrompts(server: viewModel.commandServer, isEnabled: !showAdvancedTools)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}

struct AppListHomeView: View {
    @ObservedObject var viewModel: CleanerViewModel
    @ObservedObject var sizesStore: ContainerSizeStore
    let onOpenAdvanced: () -> Void

    @State private var query = ""

    init(viewModel: CleanerViewModel, onOpenAdvanced: @escaping () -> Void) {
        self.viewModel = viewModel
        _sizesStore = ObservedObject(wrappedValue: viewModel.containerSizesStore)
        self.onOpenAdvanced = onOpenAdvanced
    }

    private var sizes: [String: UInt64] {
        sizesStore.sizes
    }

    private var filteredContainers: [InstalledContainer] {
        viewModel.containers.filtered(matching: query).sortedByDiskSize(sizes)
    }

    var body: some View {
        Group {
            if viewModel.containers.isEmpty {
                emptyState
            } else {
                containerList
            }
        }
        .navigationTitle(L10n.text("应用列表"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onOpenAdvanced) {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(L10n.text("更多工具"))
            }
        }
    }

    private var containerList: some View {
        List {
            Section {
                ForEach(filteredContainers) { container in
                    NavigationLink(value: container) {
                        AppContainerRow(container: container,
                                        size: sizes[container.id],
                                        deletionStats: viewModel.deletionStats(for: container))
                    }
                }
            } header: {
                HStack {
                    Text(L10n.format("共 %ld 个应用", filteredContainers.count))
                    Spacer()
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            } footer: {
                Text(L10n.text("按占用空间从大到小排列；点击应用查看目录明细与清理入口。"))
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: Text(L10n.text("搜索应用名称或标识")))
        .overlay {
            if filteredContainers.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("没有匹配的应用"), systemImage: "magnifyingglass")
                } description: {
                    Text(L10n.text("试试其他关键词。"))
                }
            }
        }
    }

    private var emptyState: some View {
        Group {
            if viewModel.autoSetupFailed {
                ContentUnavailableView {
                    Label(L10n.text("暂时无法读取应用列表"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(L10n.text("请确认设备环境正常后重试。你可以在右上角“更多”中查看连接状态与运行日志。"))
                } actions: {
                    Button {
                        viewModel.startAutomaticSetup()
                    } label: {
                        Label(L10n.text("重新尝试"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)

                    Button(action: onOpenAdvanced) {
                        Label(L10n.text("更多工具"), systemImage: "ellipsis.circle")
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(L10n.text("正在准备应用列表"), systemImage: "square.stack.3d.up")
                } description: {
                    if viewModel.autoSetupAttempt > 0 {
                        Text(L10n.format("正在连接设备并读取应用列表（第 %ld/%ld 次）",
                                         viewModel.autoSetupAttempt,
                                         AutomaticRetryPolicy.maxAttempts))
                    } else {
                        Text(L10n.text("正在连接设备并读取应用列表..."))
                    }
                } actions: {
                    ProgressView()
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
