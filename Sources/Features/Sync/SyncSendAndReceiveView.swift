import SwiftUI
import UIKit

struct SyncSendTabView: View {
    @EnvironmentObject private var sync: SyncStore
    @EnvironmentObject private var toast: ToastCenter
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var keys: KeysStore
    @EnvironmentObject private var tools: ToolsStore
    @State private var sendMode = 1
    @State private var includeCustomRelay = true

    private var isCustomRelay: Bool {
        sync.syncOverview.relay.mode == "custom"
    }

    private var activeSendFlow: SyncFlowStatus? {
        guard let flow = sync.activeSyncFlow,
              flow.purpose == "oneshot",
              (flow.role.isEmpty || flow.role == "initiator" || flow.role == "offerer" || flow.role == "sender"),
              ["waiting_peer", "awaiting_sas_input", "transferring"].contains(flow.state) else {
            return nil
        }
        return flow
    }

    private var isAnyFlowBusy: Bool {
        guard let state = sync.activeSyncFlow?.state else { return false }
        return ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm", "transferring"].contains(state)
    }

    var body: some View {
        AgCard {
            if let flow = activeSendFlow {
                activeSendContent(flow)
            } else {
                idleSendContent
            }
        }
    }

    private var idleSendContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("发送")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)

            HStack(spacing: 8) {
                AgChip(title: "二维码", selected: sendMode == 1) { sendMode = 1 }
                AgChip(title: "8 位房间码", selected: sendMode == 2) { sendMode = 2 }
            }

            if sendMode == 1 && isCustomRelay {
                AgSwitchRow(title: "附带自定义中继", isOn: $includeCustomRelay)
            }

            Text("\(hosts.servers.count) 主机 · \(keys.sshKeys.count) 密钥 · \(tools.shortcuts.count) 快捷命令 · \(tools.templates.count) 模板")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(AgPalette.cyan)

            AgPrimaryButton(title: sendMode == 1 ? "生成二维码" : "生成房间码") {
                Task {
                    await sync.startOneShotSend(
                        mode: sendMode,
                        includeRelay: sendMode == 1 && isCustomRelay && includeCustomRelay
                    )
                }
            }
            .disabled(isAnyFlowBusy)
        }
    }

    private func activeSendContent(_ flow: SyncFlowStatus) -> some View {
        let formattedRoom = SyncFormatters.roomCode(flow.roomCode)
        return VStack(spacing: 12) {
            Text(flow.mode == 1 ? "请使用接收端扫码" : "请在接收端输入房间码")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)

            if flow.mode == 1, !flow.pairUri.isEmpty {
                SyncQRCodeView(payload: flow.pairUri, size: 216)
            }

            if !formattedRoom.isEmpty {
                Text(formattedRoom)
                    .font(AgFont.mono(flow.mode == 2 ? 28 : 16, weight: .bold))
                    .foregroundColor(AgPalette.cyan)
                    .tracking(2.5)
            }

            if flow.state == "waiting_peer", !flow.expiresAt.isEmpty {
                SyncCountdownLabel(expiresAtISO: flow.expiresAt)
            }

            let cleanMsg = SyncFormatters.redactFragment(flow.message)
            if flow.state == "transferring" {
                SyncTransferProgressView(
                    bytesDone: flow.bytesDone,
                    bytesTotal: flow.bytesTotal,
                    label: cleanMsg.isEmpty ? "传输中" : cleanMsg
                )
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                        .scaleEffect(0.8)
                    Text(cleanMsg.isEmpty ? "等待接收端连接" : cleanMsg)
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                }
            }

            HStack(spacing: 10) {
                if flow.mode == 2, !formattedRoom.isEmpty {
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

struct SyncReceiveTabView: View {
    @EnvironmentObject private var sync: SyncStore
    // Volatile @State only — NEVER persist synctool://pair URIs to @SceneStorage
    @State private var roomOrUriInput = ""
    @State private var showPairScanner = false

    private var activeReceiveFlow: SyncFlowStatus? {
        guard let flow = sync.activeSyncFlow,
              (flow.purpose == "receive" || flow.purpose == "oneshot"),
              (flow.role == "responder" || flow.role == "receiver"),
              ["waiting_peer", "awaiting_sas_confirm", "transferring"].contains(flow.state) else {
            return nil
        }
        return flow
    }

    private var isAnyFlowBusy: Bool {
        guard let state = sync.activeSyncFlow?.state else { return false }
        return ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm", "transferring"].contains(state)
    }

    var body: some View {
        AgCard {
            if let flow = activeReceiveFlow {
                activeReceiveContent(flow)
            } else {
                idleReceiveContent
            }
        }
        .sheet(isPresented: $showPairScanner) {
            SyncQRScannerSheet(expectedKind: .pair, title: "扫码接收") { scanned in
                showPairScanner = false
                roomOrUriInput = ""
                Task { await sync.startReceive(scanned) }
            }
        }
    }

    private var idleReceiveContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("接收")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundColor(AgPalette.textPrimary)

            AgPrimaryButton(title: "扫码接收", icon: "qrcode.viewfinder") {
                showPairScanner = true
            }
            .disabled(isAnyFlowBusy)

            Divider().overlay(AgPalette.border)

            HStack(spacing: 8) {
                AgTextField(
                    label: "8 位房间码",
                    placeholder: "XXXX-XXXX",
                    text: $roomOrUriInput,
                    monospaced: true,
                    keyboard: .asciiCapable
                )
                .onChange(of: roomOrUriInput) { next in
                    let norm = SyncInputNormalizer.normalize(next)
                    if norm.lowercased().hasPrefix("synctool://"), norm != next {
                        roomOrUriInput = norm
                    }
                }

                VStack {
                    Spacer(minLength: 20)
                    Button {
                        if let rawClip = UIPasteboard.general.string {
                            let clip = SyncInputNormalizer.normalize(rawClip)
                            if !clip.isEmpty {
                                roomOrUriInput = clip
                            }
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 15))
                            .foregroundColor(AgPalette.cyan)
                            .frame(width: 42, height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AgPalette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            AgPrimaryButton(title: "接收") {
                let clean = SyncInputNormalizer.normalize(roomOrUriInput)
                guard !clean.isEmpty else { return }
                roomOrUriInput = ""
                Task { await sync.startReceive(clean) }
            }
            .disabled(SyncInputNormalizer.normalize(roomOrUriInput).isEmpty || isAnyFlowBusy)
        }
    }

    private func activeReceiveContent(_ flow: SyncFlowStatus) -> some View {
        VStack(spacing: 12) {
            Text("接收中")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(AgPalette.cyan)

            if !flow.roomCode.isEmpty {
                Text(SyncFormatters.roomCode(flow.roomCode))
                    .font(AgFont.mono(16, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
            }

            let cleanMsg = SyncFormatters.redactFragment(flow.message)
            if flow.state == "transferring" {
                SyncTransferProgressView(
                    bytesDone: flow.bytesDone,
                    bytesTotal: flow.bytesTotal,
                    label: cleanMsg.isEmpty ? "接收中" : cleanMsg
                )
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                        .scaleEffect(0.8)
                    Text(cleanMsg.isEmpty ? "连接中" : cleanMsg)
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                }
            }

            AgSecondaryButton(title: "取消", tint: AgPalette.red) {
                Task { await sync.cancelSyncFlow() }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct SyncTransferProgressView: View {
    let bytesDone: Int64
    let bytesTotal: Int64
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(AgPalette.cyan)
                Spacer()
                if bytesTotal > 0 {
                    Text("\(SyncFormatters.bytes(bytesDone)) / \(SyncFormatters.bytes(bytesTotal))")
                        .font(AgFont.mono(11))
                        .foregroundColor(AgPalette.textMuted)
                }
            }
            if bytesTotal > 0 {
                ProgressView(value: min(1.0, max(0.0, Double(bytesDone) / Double(bytesTotal))))
                    .tint(AgPalette.cyan)
            } else {
                ProgressView()
                    .tint(AgPalette.cyan)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct SyncCountdownLabel: View {
    let expiresAtISO: String
    @State private var remainingSeconds: Int = 0

    var body: some View {
        Group {
            if remainingSeconds > 0 {
                Text(String(format: "剩余 %02d:%02d", remainingSeconds / 60, remainingSeconds % 60))
                    .font(AgFont.mono(12.5, weight: .semibold))
                    .foregroundColor(AgPalette.green)
            }
        }
        .task(id: expiresAtISO) {
            guard let target = SyncFormatters.parseISODate(expiresAtISO) else {
                remainingSeconds = 0
                return
            }
            while !Task.isCancelled {
                let left = max(0, Int(target.timeIntervalSinceNow.rounded(.down)))
                remainingSeconds = left
                if left <= 0 { break }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}

enum SyncFormatters {
    private static let fmtLock = NSLock()
    private static let shortEpochFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
    private static let isoFracFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlainFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func roomCode(_ raw: String) -> String {
        let clean = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        guard clean.count == 8 else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let mid = clean.index(clean.startIndex, offsetBy: 4)
        return "\(clean[..<mid])-\(clean[mid...])"
    }

    static func redactFragment(_ raw: String) -> String {
        raw.split(separator: "#", omittingEmptySubsequences: false)
            .first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func bytes(_ count: Int64) -> String {
        if count <= 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: count, countStyle: .binary)
    }

    static func shortEpoch(_ epoch: Int64) -> String {
        guard epoch > 0 else { return "--" }
        let sec = epoch > 10_000_000_000 ? TimeInterval(epoch) / 1000.0 : TimeInterval(epoch)
        fmtLock.lock()
        defer { fmtLock.unlock() }
        return shortEpochFormatter.string(from: Date(timeIntervalSince1970: sec))
    }

    static func parseISODate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        fmtLock.lock()
        defer { fmtLock.unlock() }
        if let d = isoFracFormatter.date(from: trimmed) { return d }
        return isoPlainFormatter.date(from: trimmed)
    }
}
