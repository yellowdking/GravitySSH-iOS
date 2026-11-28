import SwiftUI

enum SyncScreenTab: Int, Hashable {
    case paired = 0
    case send = 1
    case receive = 2
}

struct SyncScreenView: View {
    @ObservedObject var vm: AppViewModel
    @State private var userSelectedTab: SyncScreenTab?

    private var effectiveTab: SyncScreenTab {
        if let userSelectedTab {
            return userSelectedTab
        }
        if !vm.syncOverview.pairedDevices.isEmpty || !vm.syncInbox.isEmpty {
            return .paired
        }
        return .send
    }

    private var showSASInput: Bool {
        vm.activeSyncFlow?.state == "awaiting_sas_input"
    }

    private var showSASConfirm: Bool {
        vm.activeSyncFlow?.state == "awaiting_sas_confirm"
    }

    private var showPreviewSheet: Bool {
        vm.pendingSyncPreview != nil || vm.pendingInboxItemForPreview != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            tabHeaderBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 12) {
                    SyncRelayCardView(vm: vm)

                    statusBannerView

                    switch effectiveTab {
                    case .paired:
                        SyncPairedAndInboxView(vm: vm)
                    case .send:
                        SyncSendTabView(vm: vm)
                    case .receive:
                        SyncReceiveTabView(vm: vm)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
        }
        .background(AgPalette.bg.ignoresSafeArea())
        .navigationTitle("多端同步")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await vm.refreshSync()
            let _: Bool? = try? await GravityCoreBridge.shared.callEmpty("startWatchSyncInbox")
        }
        .onDisappear {
            Task {
                let _: Bool? = try? await GravityCoreBridge.shared.callEmpty("stopWatchSyncInbox")
            }
            if let state = vm.activeSyncFlow?.state,
               ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm"].contains(state) {
                Task { await vm.cancelSyncFlow() }
            }
        }
        .sheet(isPresented: Binding(
            get: { showSASInput },
            set: { _ in }
        )) {
            if let flow = vm.activeSyncFlow {
                SyncSASInputSheet(
                    attemptsRemaining: max(1, flow.sasAttemptsRemaining),
                    errorMessage: SyncFormatters.redactFragment(flow.message),
                    onSubmit: { code in
                        Task { await vm.submitSAS(code) }
                    },
                    onCancel: {
                        Task { await vm.cancelSyncFlow() }
                    }
                )
                .presentationDetents([.height(290)])
                .interactiveDismissDisabled(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { showSASConfirm },
            set: { _ in }
        )) {
            if let flow = vm.activeSyncFlow {
                SyncSASConfirmSheet(
                    sasCode: flow.sas,
                    onApprove: {
                        Task { await vm.confirmSAS(true) }
                    },
                    onReject: {
                        Task { await vm.confirmSAS(false) }
                    }
                )
                .presentationDetents([.height(300)])
                .interactiveDismissDisabled(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { showPreviewSheet },
            set: { if !$0 { dismissPreviewState() } }
        )) {
            SyncPreviewSheet(vm: vm)
                .presentationDetents([.medium])
        }
    }

    private var tabHeaderBar: some View {
        HStack(spacing: 4) {
            syncTabButton(
                tab: .paired,
                title: "已配对设备",
                badge: vm.syncInbox.isEmpty ? nil : "\(vm.syncInbox.count)"
            )
            syncTabButton(tab: .send, title: "发送", badge: nil)
            syncTabButton(tab: .receive, title: "接收", badge: nil)
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AgPalette.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AgPalette.border, lineWidth: 1)
        )
    }

    private func syncTabButton(tab: SyncScreenTab, title: String, badge: String?) -> some View {
        let isSelected = effectiveTab == tab
        return Button {
            guard effectiveTab != tab else { return }
            AgHaptics.selectionTick()
            withAnimation(.easeInOut(duration: 0.16)) {
                userSelectedTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : AgPalette.textSecondary)
                    .lineLimit(1)
                if let badge, !badge.isEmpty {
                    AgBadge(text: badge, color: isSelected ? .white : AgPalette.cyan)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? AgPalette.indigo : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var statusBannerView: some View {
        if let flow = vm.activeSyncFlow {
            let cleanMsg = SyncFormatters.redactFragment(flow.message)
            if flow.state == "error", !cleanMsg.isEmpty {
                AgBanner(text: cleanMsg, color: AgPalette.red)
            } else if flow.state == "completed", !cleanMsg.isEmpty {
                AgBanner(text: cleanMsg, color: AgPalette.green)
            }
        }
    }

    private func dismissPreviewState() {
        if vm.pendingSyncPreview != nil {
            vm.discardPreview()
        }
        if vm.pendingInboxItemForPreview != nil {
            vm.pendingInboxItemForPreview = nil
        }
    }
}
