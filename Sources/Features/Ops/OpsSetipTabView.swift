import SwiftUI

struct OpsSetipTabView: View {
    @EnvironmentObject private var ops: OpsStore
    @EnvironmentObject private var toast: ToastCenter

    let session: SessionInfo

    @State private var mode: String = "local"
    @State private var selectedRegions: [String] = ["china"]
    @State private var comboNameDraft: String = ""
    @State private var rulePortsDraft: String = ""
    @State private var rules: [SetipRuleSpec] = []
    @State private var whitelistV4: String = ""
    @State private var whitelistV6: String = ""
    @State private var enableNpm: Bool = false
    @State private var npmCfRealIp: Bool = false
    @State private var npmGroups: [String] = []
    @State private var forwards: [SetipPortForwardSpec] = []
    @State private var hasLoadedOnce: Bool = false

    private var inspected: SetipInspectResult? {
        ops.setipInspectBySession[session.sessionId]
    }

    private var provinces: [SetipProvinceInfo] {
        let list = ops.setipCacheStatus.provinces
        return list.isEmpty ? SetipProvinceInfo.defaultCatalog : list
    }

    private var cacheStatusText: String {
        let st = ops.setipCacheStatus
        if st.ready || st.fileCount > 0 {
            let total = st.fileCount + st.comboCount
            return "已缓存 \(total) 项"
        }
        return "未拉取"
    }

    private var selectedRegionsCSV: String {
        selectedRegions.joined(separator: ",")
    }

    private var selectedRegionsSummary: String {
        if selectedRegions.isEmpty { return "未选择" }
        return SetipProvinceInfo.displayRegions(selectedRegionsCSV)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                modeAndCacheCard
                regionSelectorCard
                portRulesCard
                whitelistAndNpmCard
                applyButtonCard
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .task(id: session.sessionId) {
            await reloadAndSyncDrafts()
        }
        .onChange(of: ops.setipConfigByServer[session.serverId]) { newCfg in
            if let newCfg {
                syncDrafts(from: newCfg)
            }
        }
    }

    private var modeAndCacheCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("运行模式")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    if let insp = inspected {
                        let cleanVer = insp.version
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                        if !cleanVer.isEmpty {
                            AgBadge(text: "v\(cleanVer)", color: AgPalette.cyan)
                        }
                        if insp.needsScriptUpgrade == true {
                            let localVer = (insp.localScriptVersion ?? ops.setipCacheStatus.scriptVersion ?? "")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                            AgBadge(
                                text: localVer.isEmpty ? "可更新" : "可更新 v\(localVer)",
                                color: AgPalette.amber
                            )
                        }
                    } else if let cacheVer = ops.setipCacheStatus.scriptVersion?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "vV")),
                        !cacheVer.isEmpty {
                        AgBadge(text: "v\(cacheVer)", color: AgPalette.textMuted)
                    }
                    Spacer()
                    if let insp = inspected, insp.installed {
                        let isPaused = insp.paused
                        Button {
                            Task {
                                await ops.toggleSetipPause(
                                    sessionId: session.sessionId,
                                    serverId: session.serverId,
                                    pause: !isPaused
                                )
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if ops.togglingSetipPauseSessions.contains(session.sessionId) {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                                        .scaleEffect(0.7)
                                }
                                Text(isPaused ? "恢复" : "暂停")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(isPaused ? AgPalette.green : AgPalette.amber)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill((isPaused ? AgPalette.green : AgPalette.amber).opacity(0.14))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder((isPaused ? AgPalette.green : AgPalette.amber).opacity(0.45), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(ops.togglingSetipPauseSessions.contains(session.sessionId))
                    }
                }

                AgSegmentedPicker(
                    selection: $mode,
                    options: [
                        ("local", "本地拉取"),
                        ("server", "服务器运行")
                    ]
                )

                if mode == "local" {
                    HStack {
                        AgBadge(
                            text: cacheStatusText,
                            color: ops.setipCacheStatus.ready ? AgPalette.green : AgPalette.textMuted
                        )
                        if let insp = inspected, insp.needsListPush {
                            AgBadge(text: "待推送", color: AgPalette.amber)
                        }
                        Spacer()
                    }

                    HStack(spacing: 10) {
                        AgSecondaryButton(
                            title: "更新列表",
                            tint: AgPalette.cyan,
                            isLoading: ops.isRefreshingSetipLists
                        ) {
                            Task { await ops.refreshSetipLists() }
                        }

                        AgSecondaryButton(
                            title: "更新并推送",
                            tint: AgPalette.indigoLight,
                            isLoading: ops.pushingSetipSessions.contains(session.sessionId)
                        ) {
                            Task {
                                await ops.pushSetipLists(
                                    sessionId: session.sessionId,
                                    serverId: session.serverId
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var regionSelectorCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("允许区域")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                    Spacer()
                    Text(selectedRegionsSummary)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(AgPalette.cyan)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    AgChip(title: "全国除港澳台", selected: selectedRegions == ["china"]) {
                        selectedRegions = ["china"]
                    }
                    AgChip(title: "全国", selected: selectedRegions == ["cn"]) {
                        selectedRegions = ["cn"]
                    }
                    Spacer(minLength: 0)
                }

                if !ops.setipCacheStatus.combos.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(ops.setipCacheStatus.combos) { combo in
                                let isSelected = Set(selectedRegions) == Set(combo.regions) && selectedRegions.count == combo.regions.count
                                HStack(spacing: 4) {
                                    Button {
                                        AgHaptics.selectionTick()
                                        selectedRegions = combo.regions
                                    } label: {
                                        Text(combo.name.isEmpty ? combo.comboKey : combo.name)
                                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                            .foregroundColor(isSelected ? .white : AgPalette.textSecondary)
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        AgHaptics.lightTap()
                                        let id = combo.id
                                        Task { await ops.deleteSetipCombo(id: id) }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(isSelected ? .white.opacity(0.85) : AgPalette.textMuted)
                                            .frame(width: 18, height: 18)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.leading, 10)
                                .padding(.trailing, 5)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? AgPalette.indigo : AgPalette.cardElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isSelected ? AgPalette.cyan.opacity(0.75) : AgPalette.border, lineWidth: 1)
                                )
                            }
                        }
                    }
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 64), spacing: 6)],
                    spacing: 6
                ) {
                    ForEach(provinces) { prov in
                        let active = selectedRegions.contains(prov.short)
                        Button {
                            AgHaptics.selectionTick()
                            toggleProvince(prov.short)
                        } label: {
                            Text(prov.name)
                                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                .foregroundColor(active ? .white : AgPalette.textSecondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(active ? AgPalette.indigo.opacity(0.88) : AgPalette.cardElevated)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? AgPalette.cyan.opacity(0.75) : AgPalette.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                let isProvinceCombo = !selectedRegions.isEmpty && !selectedRegions.contains("china") && !selectedRegions.contains("cn")
                if isProvinceCombo {
                    HStack(spacing: 8) {
                        AgTextField(
                            label: "",
                            placeholder: "组合名称",
                            text: $comboNameDraft
                        )
                        AgSecondaryButton(
                            title: "保存组合",
                            tint: AgPalette.cyan
                        ) {
                            let nameToSave = comboNameDraft
                            let regs = selectedRegions
                            Task {
                                if await ops.saveSetipCombo(name: nameToSave, regions: regs) != nil {
                                    comboNameDraft = ""
                                }
                            }
                        }
                        .frame(width: 96)
                    }
                }
            }
        }
    }

    private var portRulesCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("端口规则")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                HStack(alignment: .bottom, spacing: 8) {
                    AgTextField(
                        label: "端口",
                        placeholder: "80,443 或 50000-50010",
                        text: $rulePortsDraft,
                        monospaced: true,
                        keyboard: .asciiCapable
                    )

                    AgSecondaryButton(
                        title: "添加",
                        tint: AgPalette.cyan
                    ) {
                        appendPortRule()
                    }
                    .frame(width: 74)
                }

                if rules.isEmpty {
                    Text("暂无规则")
                        .font(.system(size: 12.5))
                        .foregroundColor(AgPalette.textMuted)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 7) {
                        ForEach(Array(rules.enumerated()), id: \.offset) { idx, rule in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.ports)
                                        .font(AgFont.mono(13, weight: .semibold))
                                        .foregroundColor(rule.enabled ? AgPalette.textPrimary : AgPalette.textMuted)
                                        .lineLimit(1)
                                    Text(SetipProvinceInfo.displayRegions(rule.regions))
                                        .font(.system(size: 11.5))
                                        .foregroundColor(AgPalette.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)

                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { rules[idx].enabled },
                                        set: { rules[idx].enabled = $0 }
                                    )
                                )
                                .labelsHidden()
                                .tint(AgPalette.indigo)

                                Button {
                                    AgHaptics.lightTap()
                                    rules.remove(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 13))
                                        .foregroundColor(AgPalette.red)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(AgPalette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(AgPalette.border, lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
    }

    private var whitelistAndNpmCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                AgTextField(
                    label: "白名单",
                    placeholder: "IPv4 / CIDR",
                    text: $whitelistV4,
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                AgTextField(
                    label: "",
                    placeholder: "IPv6 / CIDR",
                    text: $whitelistV6,
                    monospaced: true,
                    keyboard: .asciiCapable
                )

                Divider().overlay(AgPalette.border)

                AgSwitchRow(title: "NPM 规则", isOn: $enableNpm)
                if enableNpm {
                    AgSwitchRow(title: "Cloudflare 真实 IP", isOn: $npmCfRealIp)
                }
            }
        }
    }

    private var applyButtonCard: some View {
        AgPrimaryButton(
            title: "应用配置",
            isLoading: ops.applyingSetipSessions.contains(session.sessionId)
        ) {
            let cfg = buildCurrentServerConfig()
            Task {
                await ops.applySetipConfig(sessionId: session.sessionId, config: cfg)
            }
        }
    }

    private func toggleProvince(_ short: String) {
        selectedRegions.removeAll { $0 == "china" || $0 == "cn" }
        if let idx = selectedRegions.firstIndex(of: short) {
            selectedRegions.remove(at: idx)
            if selectedRegions.isEmpty {
                selectedRegions = ["china"]
            }
        } else {
            selectedRegions.append(short)
        }
    }

    private func appendPortRule() {
        let cleanPorts = rulePortsDraft
            .replacingOccurrences(of: "，", with: ",")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPorts.isEmpty else {
            toast.show("请输入端口", isError: true)
            return
        }
        guard !selectedRegions.isEmpty else {
            toast.show("请选择允许区域", isError: true)
            return
        }
        let regionsStr = selectedRegionsCSV
        if let idx = rules.firstIndex(where: { $0.ports == cleanPorts }) {
            rules[idx].regions = regionsStr
            rules[idx].enabled = true
        } else {
            rules.append(SetipRuleSpec(ports: cleanPorts, regions: regionsStr, enabled: true))
        }
        rulePortsDraft = ""
    }

    private func buildCurrentServerConfig() -> SetipServerConfig {
        let existing = ops.setipConfigByServer[session.serverId]
        return SetipServerConfig(
            serverId: session.serverId,
            mode: mode == "server" ? "server" : "local",
            rules: rules,
            forwards: forwards,
            whitelistV4: whitelistV4.trimmingCharacters(in: .whitespacesAndNewlines),
            whitelistV6: whitelistV6.trimmingCharacters(in: .whitespacesAndNewlines),
            enableNpm: enableNpm,
            npmGroups: npmGroups,
            npmCfRealIp: npmCfRealIp,
            lastPushedListAt: existing?.lastPushedListAt ?? "",
            lastPushedScriptVersion: existing?.lastPushedScriptVersion,
            lastAppliedAt: existing?.lastAppliedAt ?? ""
        )
    }

    private func reloadAndSyncDrafts() async {
        await ops.loadSetipState(sessionId: session.sessionId, serverId: session.serverId)
        if let cfg = ops.setipConfigByServer[session.serverId] {
            syncDrafts(from: cfg)
        }
        hasLoadedOnce = true
    }

    private func syncDrafts(from cfg: SetipServerConfig) {
        mode = cfg.mode == "server" ? "server" : "local"
        rules = cfg.rules
        forwards = cfg.forwards
        whitelistV4 = cfg.whitelistV4
        whitelistV6 = cfg.whitelistV6
        enableNpm = cfg.enableNpm
        npmGroups = cfg.npmGroups
        npmCfRealIp = cfg.npmCfRealIp
        if !hasLoadedOnce, let firstRule = cfg.rules.first, !firstRule.regions.isEmpty {
            let parsed = firstRule.regions
                .split(whereSeparator: { $0 == "," || $0 == "_" || $0 == " " })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                selectedRegions = parsed
            }
        }
    }
}
