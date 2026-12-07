import SwiftUI
import UIKit

struct BatchExecSheet: View {
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var batch: BatchStore
    @EnvironmentObject private var tools: ToolsStore
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss

    @State private var selectedGroup: String = ""
    @State private var selectedServerIds: Set<String> = []
    @State private var command: String = ""

    private var groups: [String] {
        let all = Set(hosts.servers.map(\.displayGroup))
        return all.sorted { a, b in
            if a == "默认分组" { return true }
            if b == "默认分组" { return false }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    private var filteredServers: [ServerView] {
        guard !selectedGroup.isEmpty else { return hosts.servers }
        return hosts.servers.filter { $0.displayGroup == selectedGroup }
    }

    private var allFilteredSelected: Bool {
        !filteredServers.isEmpty && filteredServers.allSatisfy { selectedServerIds.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    hostSelectionCard
                    commandCard

                    if !batch.results.isEmpty {
                        resultsSection
                    }
                }
                .padding(14)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("批量执行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
            }
            .onAppear {
                if selectedServerIds.isEmpty {
                    selectedServerIds = Set(hosts.servers.map(\.id))
                }
            }
        }
    }

    private var hostSelectionCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("目标主机 (\(selectedServerIds.count)/\(hosts.servers.count))")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    Spacer()
                    Button(allFilteredSelected ? "取消全选" : "全选") {
                        if allFilteredSelected {
                            for srv in filteredServers { selectedServerIds.remove(srv.id) }
                        } else {
                            for srv in filteredServers { selectedServerIds.insert(srv.id) }
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(AgPalette.cyan)
                    .disabled(filteredServers.isEmpty)
                }

                if groups.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            AgChip(title: "全部", selected: selectedGroup.isEmpty) {
                                selectedGroup = ""
                            }
                            ForEach(groups, id: \.self) { grp in
                                AgChip(title: grp, selected: selectedGroup == grp) {
                                    selectedGroup = grp
                                }
                            }
                        }
                    }
                }

                if filteredServers.isEmpty {
                    Text("暂无主机")
                        .font(.system(size: 13))
                        .foregroundColor(AgPalette.textMuted)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(filteredServers) { srv in
                                let isSelected = selectedServerIds.contains(srv.id)
                                AgChip(
                                    title: srv.name.isEmpty ? srv.host : srv.name,
                                    selected: isSelected
                                ) {
                                    if isSelected { selectedServerIds.remove(srv.id) }
                                    else { selectedServerIds.insert(srv.id) }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var commandCard: some View {
        AgCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("命令")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    Spacer()
                    if !tools.shortcuts.isEmpty || !tools.templates.isEmpty {
                        Menu {
                            if !tools.shortcuts.isEmpty {
                                Section("快捷命令") {
                                    ForEach(tools.shortcuts) { sc in
                                        Button(sc.name) {
                                            command = sc.command
                                        }
                                    }
                                }
                            }
                            if !tools.templates.isEmpty {
                                Section("预设模板") {
                                    ForEach(tools.templates) { tpl in
                                        Button(tpl.name) {
                                            command = tpl.command
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("填充")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundColor(AgPalette.cyan)
                        }
                    }
                }

                AgTextField(
                    label: "",
                    placeholder: "uname -a",
                    text: $command,
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                AgPrimaryButton(
                    title: "执行",
                    icon: "play.fill",
                    isLoading: batch.isExecuting
                ) {
                    AgKeyboard.dismiss()
                    let ids = hosts.servers.map(\.id).filter { selectedServerIds.contains($0) }
                    Task {
                        await batch.execute(serverIds: ids, command: command)
                    }
                }
                .disabled(hosts.servers.isEmpty)
            }
        }
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("结果 (\(batch.results.count))")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(AgPalette.textSecondary)
                Spacer()
                Button("清空") {
                    batch.clearResults()
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(AgPalette.textMuted)
                .disabled(batch.isExecuting)
            }

            ForEach(batch.results) { item in
                AgCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(item.serverName.isEmpty ? item.host : item.serverName)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundColor(AgPalette.textPrimary)
                                .lineLimit(1)

                            let failBadge = item.exitCode != 0 ? "失败 · 退出码 \(item.exitCode)" : "失败"
                            AgBadge(
                                text: item.ok ? "成功 \(item.durationMs)ms" : failBadge,
                                color: item.ok ? AgPalette.green : AgPalette.red
                            )

                            Spacer()

                            let text = item.output.isEmpty ? item.error : item.output
                            if !text.isEmpty {
                                Button {
                                    UIPasteboard.general.string = text
                                    toast.show("已复制")
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 12.5))
                                        .foregroundColor(AgPalette.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        let bodyText = item.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? item.error.trimmingCharacters(in: .whitespacesAndNewlines)
                            : item.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !bodyText.isEmpty {
                            Text(bodyText)
                                .font(AgFont.mono(12))
                                .foregroundColor(item.ok ? AgPalette.textSecondary : AgPalette.red)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }
}
