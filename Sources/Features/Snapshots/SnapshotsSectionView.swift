import SwiftUI

struct SnapshotsSectionView: View {
    @EnvironmentObject private var snapshots: SnapshotsStore

    @State private var restoringSnapshot: VaultSnapshotInfo?
    @State private var deletingSnapshot: VaultSnapshotInfo?

    var body: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("本地快照")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)

                    Spacer()

                    AgSecondaryButton(
                        title: "创建快照",
                        icon: "plus",
                        tint: AgPalette.cyan,
                        isLoading: snapshots.isBusy
                    ) {
                        Task { await snapshots.createSnapshot(reason: "手动快照") }
                    }
                    .frame(width: 112)
                }

                if snapshots.snapshots.isEmpty {
                    Text("暂无快照")
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                } else {
                    VStack(spacing: 8) {
                        ForEach(snapshots.snapshots) { snap in
                            snapshotRow(snap)
                        }
                    }
                }
            }
        }
        .task {
            await snapshots.refresh()
        }
        .alert(
            "恢复快照",
            isPresented: Binding(
                get: { restoringSnapshot != nil },
                set: { if !$0 { restoringSnapshot = nil } }
            ),
            presenting: restoringSnapshot
        ) { target in
            Button("取消", role: .cancel) { restoringSnapshot = nil }
            Button("恢复", role: .destructive) {
                let sid = target.id
                restoringSnapshot = nil
                Task { await snapshots.restoreSnapshot(sid) }
            }
        } message: { target in
            Text("确定恢复至 \(Self.shortTime(target.createdAt))？")
        }
        .alert(
            "删除快照",
            isPresented: Binding(
                get: { deletingSnapshot != nil },
                set: { if !$0 { deletingSnapshot = nil } }
            ),
            presenting: deletingSnapshot
        ) { target in
            Button("取消", role: .cancel) { deletingSnapshot = nil }
            Button("删除", role: .destructive) {
                let sid = target.id
                deletingSnapshot = nil
                Task { await snapshots.deleteSnapshot(sid) }
            }
        } message: { target in
            Text("确定删除此快照？")
        }
    }

    private func snapshotRow(_ snap: VaultSnapshotInfo) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.shortTime(snap.createdAt))
                    .font(AgFont.mono(12, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)
                    .lineLimit(1)

                Text("主机 \(snap.serverCount) · 密钥 \(snap.keyCount) · 快捷 \(snap.shortcutCount) · 隧道 \(snap.tunnelCount)")
                    .font(AgFont.mono(11.5))
                    .foregroundColor(AgPalette.textSecondary)
                    .lineLimit(1)

                if !snap.reason.isEmpty {
                    Text(snap.reason)
                        .font(.system(size: 11.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button("恢复") {
                restoringSnapshot = snap
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundColor(AgPalette.cyan)
            .disabled(snapshots.isBusy)

            Button {
                deletingSnapshot = snap
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12.5))
                    .foregroundColor(AgPalette.red)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(snapshots.isBusy)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AgPalette.surface)
        )
    }

    private static let fmtLock = NSLock()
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

    static func formatLocalTime(_ iso: String, timeZone: TimeZone = .current) -> String {
        let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "--" }
        fmtLock.lock()
        let parsed = isoFracFormatter.date(from: trimmed) ?? isoPlainFormatter.date(from: trimmed)
        fmtLock.unlock()
        if let date = parsed {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = timeZone
            df.dateFormat = "yyyy-MM-dd HH:mm:ss"
            return df.string(from: date)
        }
        return trimmed.replacingOccurrences(of: "T", with: " ")
    }

    static func shortTime(_ iso: String) -> String {
        formatLocalTime(iso, timeZone: .current)
    }
}
