import SwiftUI

enum SyncScreenTab: Int, Hashable {
    case paired = 0
    case send = 1
    case receive = 2
}

struct SyncScreenView: View {
    @EnvironmentObject private var sync: SyncStore
    @EnvironmentObject private var app: AppCoordinator
    @State private var userSelectedTab: SyncScreenTab?

    private var effectiveTab: SyncScreenTab {
        if let userSelectedTab {
            return userSelectedTab
        }
        if !sync.syncOverview.pairedDevices.isEmpty || !sync.syncInbox.isEmpty {
            return .paired
        }
        return .send
    }

    private var showSASInput: Bool {
        sync.activeSyncFlow?.state == "awaiting_sas_input"
    }

    private var showSASConfirm: Bool {
        sync.activeSyncFlow?.state == "awaiting_sas_confirm"
    }

    private var showPreviewSheet: Bool {
        sync.pendingSyncPreview != nil || sync.pendingInboxItemForPreview != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            tabHeaderBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 12) {
                    SyncRelayCardView()

                    statusBannerView

                    switch effectiveTab {
                    case .paired:
                        SyncPairedAndInboxView()
                    case .send:
                        SyncSendTabView()
                    case .receive:
                        SyncReceiveTabView()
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
            await sync.refreshSync()
            let _: Bool? = try? await GravityCoreBridge.shared.callEmpty("startWatchSyncInbox")
        }
        .onDisappear {
            if let state = sync.activeSyncFlow?.state,
               ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm"].contains(state) {
                Task { await sync.cancelSyncFlow() }
            }
        }
        .sheet(isPresented: Binding(
            get: { showSASInput },
            set: { _ in }
        )) {
            if let flow = sync.activeSyncFlow {
                SyncSASInputSheet(
                    attemptsRemaining: max(1, flow.sasAttemptsRemaining),
                    errorMessage: SyncFormatters.redactFragment(flow.message),
                    onSubmit: { code in
                        Task { await sync.submitSAS(code) }
                    },
                    onCancel: {
                        Task { await sync.cancelSyncFlow() }
                    }
                )
                .presentationDetents([.height(320), .medium, .large])
                .interactiveDismissDisabled(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { showSASConfirm },
            set: { _ in }
        )) {
            if let flow = sync.activeSyncFlow {
                SyncSASConfirmSheet(
                    sasCode: flow.sas,
                    onApprove: {
                        Task { await sync.confirmSAS(true) }
                    },
                    onReject: {
                        Task { await sync.confirmSAS(false) }
                    }
                )
                .presentationDetents([.height(320), .medium])
                .interactiveDismissDisabled(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { showPreviewSheet },
            set: { if !$0 { dismissPreviewState() } }
        )) {
            SyncPreviewSheet()
                .injectStores(app)
                .presentationDetents([.medium, .large])
        }
    }

    private var tabHeaderBar: some View {
        HStack(spacing: 4) {
            syncTabButton(
                tab: .paired,
                title: "已配对设备",
                badge: sync.syncInbox.isEmpty ? nil : "\(sync.syncInbox.count)"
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
        if let flow = sync.activeSyncFlow {
            let cleanMsg = SyncFormatters.redactFragment(flow.message)
            if flow.state == "error", !cleanMsg.isEmpty {
                AgBanner(text: cleanMsg, color: AgPalette.red)
            } else if flow.state == "completed", !cleanMsg.isEmpty {
                AgBanner(text: cleanMsg, color: AgPalette.green)
            }
        }
    }

    private func dismissPreviewState() {
        if sync.pendingSyncPreview != nil {
            sync.discardPreview()
        }
        if sync.pendingInboxItemForPreview != nil {
            sync.pendingInboxItemForPreview = nil
        }
    }
}
