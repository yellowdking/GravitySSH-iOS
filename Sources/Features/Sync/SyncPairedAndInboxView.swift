import SwiftUI
import UIKit

struct SyncPairedAndInboxView: View {
    @EnvironmentObject private var sync: SyncStore
    @EnvironmentObject private var toast: ToastCenter
    @State private var showBindPanel = false
    @State private var showBindScanner = false
    @State private var offerMode = 1
    @State private var includeCustomRelay = true
    @State private var joinCodeInput = ""
    @State private var revokingDevice: SyncPairedDevice?
    @State private var isRefreshingInbox = false

    private var isCustomRelay: Bool {
        sync.syncOverview.relay.mode == "custom"
    }

    private var activePairedFlow: SyncFlowStatus? {
        guard let flow = sync.activeSyncFlow,
              (flow.purpose == "pair" || flow.purpose == "direct" || flow.purpose == "direct_pipe"),
              ["waiting_peer", "transferring"].contains(flow.state) else {
            return nil
        }
        return flow
    }

    private var isFlowBusy: Bool {
        guard let state = sync.activeSyncFlow?.state else { return false }
        return ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm", "transferring"].contains(state)
    }

    var body: some View {
        VStack(spacing: 12) {
            inboxSectionCard

            if let flow = activePairedFlow {
                activeRoomCard(flow)
            }

            pairedDevicesCard
        }
        .sheet(isPresented: $showBindScanner) {
            SyncQRScannerSheet(expectedKind: .pair, title: "扫码绑定") { scanned in
                showBindScanner = false
                showBindPanel = false
                Task { await sync.acceptDeviceBind(scanned) }
            }
        }
        .alert(
            "解除配对",
            isPresented: Binding(
                get: { revokingDevice != nil },
                set: { if !$0 { revokingDevice = nil } }
            ),
            presenting: revokingDevice
        ) { dev in
            Button("取消", role: .cancel) { revokingDevice = nil }
            Button("解除配对", role: .destructive) {
                let devId = dev.deviceId
                revokingDevice = nil
                Task { await sync.revokePairedDevice(devId) }
            }
        } message: { dev in
            let name = dev.label.isEmpty ? dev.deviceId : dev.label
            Text("确定解除与「\(name)」的配对？")
        }
    }

    private var inboxSectionCard: some View {
        AgCard(borderColor: sync.syncInbox.isEmpty ? AgPalette.border : AgPalette.cyan.opacity(0.65)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 15))
                        .foregroundColor(AgPalette.cyan)
                    Text("待收配置")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    if !sync.syncInbox.isEmpty {
                        AgBadge(text: "\(sync.syncInbox.count)", color: AgPalette.cyan)
                    }
                    Spacer()
                    Button {
                        guard !isRefreshingInbox else { return }
                        isRefreshingInbox = true
                        Task {
                            await sync.refreshSync()
                            isRefreshingInbox = false
                        }
                    } label: {
                        if isRefreshingInbox {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                                .scaleEffect(0.75)
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(AgPalette.cyan)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .buttonStyle(.plain)
                }

                if sync.syncInbox.isEmpty {
                    Text("暂无待收配置")
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                } else {
                    VStack(spacing: 9) {
                        ForEach(sync.syncInbox) { item in
                            inboxItemRow(item)
                        }
                    }
                }
            }
        }
    }

    private func inboxItemRow(_ item: SyncInboxItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                let sender = item.senderLabel.isEmpty ? String(item.senderDeviceId.prefix(8)) : item.senderLabel
                Text(sender)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)
                if !item.senderPlatform.isEmpty {
                    AgBadge(text: item.senderPlatform, color: AgPalette.indigoLight)
                }
                Spacer()
                Text("\(SyncFormatters.shortEpoch(item.createdAt)) · \(SyncFormatters.bytes(item.totalBytes))")
                    .font(AgFont.mono(11))
                    .foregroundColor(AgPalette.textMuted)
            }

            if item.pairingBroken || !item.errorMessage.isEmpty {
                AgBanner(
                    text: !item.errorMessage.isEmpty ? item.errorMessage : "配对已失效，请重新绑定",
                    color: AgPalette.red
                )
                AgSecondaryButton(title: "忽略", tint: AgPalette.red) {
                    Task { await sync.dismissInboxItem(item.itemId) }
                }
            } else {
                Text("\(item.serverCount) 主机 · \(item.keyCount) 密钥 · \(item.shortcutCount) 快捷命令 · \(item.tunnelCount) 隧道")
                    .font(.system(size: 12.5))
                    .foregroundColor(AgPalette.textSecondary)

                HStack(spacing: 8) {
                    AgPrimaryButton(title: "预览") {
                        sync.openInboxItem(item)
                    }
                    AgSecondaryButton(title: "忽略", tint: AgPalette.red) {
                        Task { await sync.dismissInboxItem(item.itemId) }
                    }
                }
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AgPalette.cardElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder((item.pairingBroken || !item.errorMessage.isEmpty) ? AgPalette.red.opacity(0.6) : AgPalette.borderStrong, lineWidth: 1)
        )
    }

    private var pairedDevicesCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 15))
                        .foregroundColor(AgPalette.indigoLight)
                    Text("已配对设备")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    AgBadge(text: "\(sync.syncOverview.pairedDevices.count)", color: AgPalette.indigo)
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showBindPanel.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if !showBindPanel {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            Text(showBindPanel ? "收起" : "绑定新设备")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(AgPalette.cyan)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AgPalette.cardElevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AgPalette.cyan.opacity(0.6), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if sync.syncOverview.pairedDevices.isEmpty {
                    Text("暂无已配对设备")
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                } else {
                    let ov = sync.syncOverview
                    Text("待发送：\(ov.serverCount) 主机 · \(ov.keyCount) 密钥 · \(ov.shortcutCount) 快捷命令 · \(ov.tunnelCount) 隧道")
                        .font(.system(size: 12))
                        .foregroundColor(AgPalette.textMuted)

                    VStack(spacing: 9) {
                        ForEach(sync.syncOverview.pairedDevices) { dev in
                            pairedDeviceRow(dev)
                        }
                    }
                }

                if showBindPanel && activePairedFlow == nil {
                    bindNewDevicePanel
                }
            }
        }
    }

    private func pairedDeviceRow(_ dev: SyncPairedDevice) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(dev.label.isEmpty ? "未命名设备" : dev.label)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                        .lineLimit(1)
                    if !dev.platform.isEmpty {
                        AgBadge(text: dev.platform, color: AgPalette.cyan)
                    }
                }
                if dev.issuedAt > 0 {
                    Text(SyncFormatters.shortEpoch(dev.issuedAt))
                        .font(AgFont.mono(11))
                        .foregroundColor(AgPalette.textMuted)
                }
            }
            Spacer()
            Button {
                Task { await sync.sendToPairedDevice(deviceId: dev.deviceId, mode: "auto") }
            } label: {
                Text("发送")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AgPalette.indigo)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isFlowBusy)

            Button {
                revokingDevice = dev
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13.5))
                    .foregroundColor(AgPalette.red)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .disabled(isFlowBusy)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AgPalette.cardElevated)
        )
    }

    private var bindNewDevicePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(AgPalette.border)

            Text("发起绑定")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)

            HStack(spacing: 8) {
                AgChip(title: "二维码", selected: offerMode == 1) { offerMode = 1 }
                AgChip(title: "8 位房间码", selected: offerMode == 2) { offerMode = 2 }
            }

            if offerMode == 1 && isCustomRelay {
                AgSwitchRow(title: "附带自定义中继", isOn: $includeCustomRelay)
            }

            AgPrimaryButton(title: offerMode == 1 ? "生成二维码" : "生成房间码") {
                Task {
                    await sync.startDeviceBind(
                        mode: offerMode,
                        includeRelay: offerMode == 1 && isCustomRelay && includeCustomRelay
                    )
                }
            }
            .disabled(isFlowBusy)

            Divider().overlay(AgPalette.border)

            Text("响应绑定")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)

            AgTextField(
                label: "",
                placeholder: "XXXX-XXXX",
                text: $joinCodeInput,
                monospaced: true,
                keyboard: .asciiCapable
            )
            .onChange(of: joinCodeInput) { next in
                let norm = SyncInputNormalizer.normalize(next)
                if norm.lowercased().hasPrefix("synctool://"), norm != next {
                    joinCodeInput = norm
                }
            }

            HStack(spacing: 10) {
                AgSecondaryButton(title: "扫码绑定", icon: "qrcode.viewfinder", tint: AgPalette.cyan) {
                    showBindScanner = true
                }
                .disabled(isFlowBusy)

                AgPrimaryButton(title: "绑定") {
                    let clean = SyncInputNormalizer.normalize(joinCodeInput)
                    guard !clean.isEmpty else { return }
                    joinCodeInput = ""
                    Task { await sync.acceptDeviceBind(clean) }
                }
                .disabled(SyncInputNormalizer.normalize(joinCodeInput).isEmpty || isFlowBusy)
            }
        }
    }

    private func activeRoomCard(_ flow: SyncFlowStatus) -> some View {
        let formattedRoom = SyncFormatters.roomCode(flow.roomCode)
        return AgCard(borderColor: AgPalette.cyan.opacity(0.75)) {
            VStack(spacing: 12) {
                Text(flow.purpose.hasPrefix("direct") ? "发送" : "绑定新设备")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(AgPalette.cyan)

                if !flow.pairUri.isEmpty {
                    SyncQRCodeView(payload: flow.pairUri, size: 216)
                }

                if !formattedRoom.isEmpty {
                    Text(formattedRoom)
                        .font(AgFont.mono(24, weight: .bold))
                        .foregroundColor(AgPalette.cyan)
                        .tracking(2)
                }

                if flow.state == "waiting_peer", !flow.expiresAt.isEmpty {
                    SyncCountdownLabel(expiresAtISO: flow.expiresAt)
                }

                if flow.state == "transferring" {
                    let cleanMsg = SyncFormatters.redactFragment(flow.message)
                    SyncTransferProgressView(
                        bytesDone: flow.bytesDone,
                        bytesTotal: flow.bytesTotal,
                        label: cleanMsg.isEmpty ? "传输中" : cleanMsg
                    )
                }

                HStack(spacing: 10) {
                    if !formattedRoom.isEmpty && flow.mode != 1 {
                        AgSecondaryButton(title: "复制房间码", icon: "doc.on.doc", tint: AgPalette.cyan) {
                            UIPasteboard.general.string = formattedRoom
                            toast.show("已复制房间码")
                        }
                    }
                    AgSecondaryButton(title: "取消", tint: AgPalette.red) {
                        Task { await sync.cancelSyncFlow() }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
