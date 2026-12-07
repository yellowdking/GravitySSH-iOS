import SwiftUI
import UIKit

struct DiagnosticsSectionView: View {
    @EnvironmentObject private var diagnostics: DiagnosticsStore
    @EnvironmentObject private var toast: ToastCenter

    private var latest: [DiagnosticEntry] {
        Array(diagnostics.summary.entries.suffix(8).reversed())
    }

    var body: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("运行诊断")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                Text("记录 \(diagnostics.summary.totalRecorded) · 异常 \(diagnostics.summary.errorCount)")
                    .font(.system(size: 13))
                    .foregroundColor(AgPalette.textSecondary)

                if !latest.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(latest) { entry in
                            row(entry)
                        }
                    }
                }

                HStack(spacing: 18) {
                    actionButton("刷新") { await diagnostics.refresh() }
                    actionButton("复制") {
                        if let text = await diagnostics.exportText() {
                            UIPasteboard.general.string = text
                            toast.show("已复制")
                        }
                    }
                    actionButton("清空") { await diagnostics.clear() }
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await diagnostics.refresh() }
    }

    private func row(_ entry: DiagnosticEntry) -> some View {
        Text("\(entry.level)  \(entry.domain)/\(entry.stage)  \(entry.code)")
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(entry.isError ? AgPalette.red : AgPalette.textMuted)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private func actionButton(_ title: String, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(AgPalette.cyan)
        }
        .buttonStyle(.plain)
    }
}
