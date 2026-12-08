import SwiftUI

struct AutocompletePopupView: View {
    let suggestions: [CompletionItem]
    let inputLine: String
    var cursorRow: Int = 0
    var cursorCol: Int = 0
    var cellWidth: CGFloat = 8
    var cellHeight: CGFloat = 18
    var canvasSize: CGSize = .zero
    var padX: CGFloat = 6
    var padY: CGFloat = 4
    let onSelect: (CompletionItem) -> Void
    let onDismiss: () -> Void

    var topItems: [CompletionItem] {
        Array(suggestions.prefix(8))
    }

    var body: some View {
        let items = topItems
        if !items.isEmpty {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(items) { item in
                            AutocompleteChipButton(
                                item: item,
                                matchedCount: Self.matchedPrefixCharacterCount(inputLine: inputLine, item: item)
                            ) {
                                AgHaptics.selectionTick()
                                onSelect(item)
                            }
                        }
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .padding(.vertical, 4)
                }

                Button {
                    AgHaptics.lightTap()
                    onDismiss()
                } label: {
                    Text("✕")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(AgPalette.textMuted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
            .frame(height: 36)
            .background(AgPalette.surface)
        }
    }

    static func badgeInfo(for item: CompletionItem) -> (label: String, color: Color) {
        switch item.source {
        case "dir":
            return ("目录", AgPalette.cyan)
        case "file":
            return ("文件", AgPalette.green)
        case "flag":
            return ("参数", AgPalette.amber)
        case "shortcut":
            return ("快捷", AgPalette.violet)
        case "history", "history_local":
            return ("历史", AgPalette.textMuted)
        case "builtin", "remote_bin":
            return ("命令", AgPalette.indigoLight)
        default:
            break
        }

        let cat = item.category.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if cat == "命令" || cat == "远端命令" || cat == "目录上下文" { return ("命令", AgPalette.indigoLight) }
        if cat == "目录" { return ("目录", AgPalette.cyan) }
        if cat == "文件" { return ("文件", AgPalette.green) }
        if cat == "容器" || desc.contains("容器") { return ("容器", AgPalette.cyan) }
        if cat == "镜像" || desc.contains("镜像") { return ("镜像", AgPalette.violet) }
        if cat == "Compose" || cat.contains("编排") || desc.contains("编排") { return ("编排", AgPalette.indigoLight) }
        if cat == "服务" || desc.contains("服务") { return ("服务", AgPalette.green) }
        if cat == "分支" || desc.contains("分支") { return ("分支", AgPalette.amber) }
        if cat == "端口" || desc.contains("端口") { return ("端口", AgPalette.cyan) }
        if cat == "地区" || cat == "区域" || cat.contains("区域") { return ("区域", AgPalette.amber) }
        if cat == "参数" { return ("参数", AgPalette.amber) }
        if cat == "快捷" { return ("快捷", AgPalette.violet) }
        if cat == "历史" { return ("历史", AgPalette.textMuted) }
        return ("命令", AgPalette.indigoLight)
    }

    static func matchedPrefixCharacterCount(inputLine: String, item: CompletionItem) -> Int {
        guard !item.command.isEmpty else { return 0 }
        let parsed = parseActiveShellSegment(inputLine)
        if item.source == "history" || item.source == "history_local" {
            let fullTrimmed = String(inputLine.drop(while: { $0 == " " || $0 == "\t" }))
            if let len = normalizedWhitespaceMatchCount(command: item.command, query: fullTrimmed), len > 0 {
                return len
            }
            if !parsed.segPrefix.trimmingCharacters(in: .whitespaces).isEmpty {
                let segTrimmed = String(parsed.activeSeg.drop(while: { $0 == " " || $0 == "\t" }))
                if let len = normalizedWhitespaceMatchCount(command: item.command, query: segTrimmed), len > 0 {
                    return len
                }
            }
            return 0
        }

        if parsed.endsWithSpace {
            return 0
        }
        let unquotedLast = parsed.lastTokenUnquoted
        guard !unquotedLast.isEmpty else { return 0 }

        let targetPrefix: String
        if item.source == "dir" || item.source == "file" {
            if item.command == "~/" && unquotedLast == "~" {
                targetPrefix = "~"
            } else if let slash = unquotedLast.lastIndex(of: "/") {
                targetPrefix = String(unquotedLast[unquotedLast.index(after: slash)...])
            } else {
                targetPrefix = unquotedLast
            }
        } else {
            targetPrefix = unquotedLast
        }

        guard !targetPrefix.isEmpty,
              item.command.lowercased().hasPrefix(targetPrefix.lowercased()) else {
            return 0
        }
        return min(targetPrefix.count, item.command.count)
    }

    private struct ActiveShellParse {
        let segPrefix: String
        let activeSeg: String
        let lastTokenUnquoted: String
        let endsWithSpace: Bool
    }

    private static func parseActiveShellSegment(_ line: String) -> ActiveShellParse {
        let chars = Array(line)
        let n = chars.count
        var segStart = 0
        var inLeadingWS = true
        var inTok = false
        var endsWithSpace = false
        var quote: Character? = nil
        var curUnquoted = ""
        var lastUnquoted = ""

        func flushTok() {
            if inTok {
                lastUnquoted = curUnquoted
                curUnquoted = ""
                inTok = false
                quote = nil
            }
        }

        func resetSeg(next: Int) {
            curUnquoted = ""
            lastUnquoted = ""
            inTok = false
            quote = nil
            segStart = next
            inLeadingWS = true
            endsWithSpace = false
        }

        var i = 0
        while i < n {
            let c = chars[i]
            if let q = quote {
                if c == q {
                    quote = nil
                } else if q == "\"" && c == "\\" && i + 1 < n && "\\\"$`".contains(chars[i + 1]) {
                    i += 1
                    curUnquoted.append(chars[i])
                } else {
                    curUnquoted.append(c)
                }
                i += 1
                continue
            }

            if (c == "&" || c == "|") && i + 1 < n && (chars[i + 1] == c || (c == "|" && chars[i + 1] == "&")) {
                resetSeg(next: i + 2)
                i += 2
                continue
            }
            if c == ";" || c == "|" || (c == "&" && (i == 0 || (chars[i - 1] != ">" && chars[i - 1] != "<")) && (i + 1 >= n || chars[i + 1] != ">")) {
                resetSeg(next: i + 1)
                i += 1
                continue
            }

            if c == " " || c == "\t" {
                if inLeadingWS {
                    segStart = i + 1
                    i += 1
                    continue
                }
                if inTok {
                    flushTok()
                }
                endsWithSpace = true
                i += 1
                continue
            }

            inLeadingWS = false
            endsWithSpace = false
            if !inTok {
                inTok = true
                curUnquoted = ""
            }
            if c == "'" || c == "\"" {
                quote = c
            } else if c == "\\" {
                if i + 1 < n {
                    i += 1
                    curUnquoted.append(chars[i])
                }
            } else {
                curUnquoted.append(c)
            }
            i += 1
        }
        if inTok {
            flushTok()
        }
        let segPrefix = segStart > 0 ? String(chars[0..<segStart]) : ""
        let activeSeg = segStart < n ? String(chars[segStart..<n]) : ""
        return ActiveShellParse(
            segPrefix: segPrefix,
            activeSeg: activeSeg,
            lastTokenUnquoted: lastUnquoted,
            endsWithSpace: endsWithSpace
        )
    }

    private static func normalizedWhitespaceMatchCount(command: String, query: String) -> Int? {
        guard !query.isEmpty else { return nil }
        let cmdChars = Array(command)
        let qChars = Array(query)
        var ci = 0
        var qi = 0
        var cQuote: Character? = nil
        var qQuote: Character? = nil
        var cEsc = false
        var qEsc = false

        while ci < cmdChars.count && (cmdChars[ci] == " " || cmdChars[ci] == "\t") { ci += 1 }
        while qi < qChars.count && (qChars[qi] == " " || qChars[qi] == "\t") { qi += 1 }
        if qi >= qChars.count { return nil }

        while qi < qChars.count {
            let qc = qChars[qi]
            if !qEsc && qQuote == nil && (qc == " " || qc == "\t") {
                while qi < qChars.count && (qChars[qi] == " " || qChars[qi] == "\t") { qi += 1 }
                guard ci < cmdChars.count && !cEsc && cQuote == nil && (cmdChars[ci] == " " || cmdChars[ci] == "\t") else {
                    return nil
                }
                if qi >= qChars.count {
                    return min(cmdChars.count, ci + 1)
                }
                while ci < cmdChars.count && (cmdChars[ci] == " " || cmdChars[ci] == "\t") { ci += 1 }
                continue
            }

            guard ci < cmdChars.count else { return nil }
            let cc = cmdChars[ci]
            if String(cc).lowercased() != String(qc).lowercased() {
                return nil
            }

            if qEsc {
                qEsc = false
            } else if let qq = qQuote {
                if qq == "\"" && qc == "\\" { qEsc = true }
                else if qc == qq { qQuote = nil }
            } else if qc == "\\" {
                qEsc = true
            } else if qc == "'" || qc == "\"" {
                qQuote = qc
            }

            if cEsc {
                cEsc = false
            } else if let cq = cQuote {
                if cq == "\"" && cc == "\\" { cEsc = true }
                else if cc == cq { cQuote = nil }
            } else if cc == "\\" {
                cEsc = true
            } else if cc == "'" || cc == "\"" {
                cQuote = cc
            }

            qi += 1
            ci += 1
        }
        return ci
    }
}

private struct AutocompleteChipButton: View {
    let item: CompletionItem
    let matchedCount: Int
    let action: () -> Void

    var body: some View {
        let badge = AutocompletePopupView.badgeInfo(for: item)
        Button(action: action) {
            HStack(spacing: 5) {
                Text(badge.label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(badge.color)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(badge.color.opacity(0.16))
                    )

                highlightedCommandText
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(AgPalette.cardElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var highlightedCommandText: Text {
        if matchedCount > 0 {
            let count = min(matchedCount, item.command.count)
            let splitIdx = item.command.index(item.command.startIndex, offsetBy: count)
            let head = String(item.command[..<splitIdx])
            let tail = String(item.command[splitIdx...])
            return Text(head)
                .font(AgFont.mono(12, weight: .bold))
                .foregroundColor(AgPalette.cyan)
                + Text(tail)
                .font(AgFont.mono(12))
                .foregroundColor(AgPalette.textPrimary)
        }
        return Text(item.command)
            .font(AgFont.mono(12))
            .foregroundColor(AgPalette.textPrimary)
    }
}

struct ComposeUpdatePromptBarView: View {
    let prompt: ComposeUpdatePrompt
    let onDirectUpdate: () -> Void
    let onProxyUpdate: () -> Void
    let onDismiss: () -> Void

    private var firstImageLabel: String {
        let candidate = prompt.images.first(where: \.hasUpdate)?.image ?? prompt.images.first?.image ?? ""
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "compose" }
        return trimmed
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AgPalette.cyan)
                .frame(width: 6, height: 6)

            Text("检测到新版本 · \(firstImageLabel)")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(AgPalette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                AgHaptics.lightTap()
                onDirectUpdate()
            } label: {
                Text("直接更新")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AgPalette.cyan)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(AgPalette.cyan.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(AgPalette.cyan.opacity(0.45), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Button {
                AgHaptics.lightTap()
                onProxyUpdate()
            } label: {
                Text("代理更新")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(AgPalette.indigo)
                    )
            }
            .buttonStyle(.plain)

            Button {
                AgHaptics.lightTap()
                onDismiss()
            } label: {
                Text("✕")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 36)
        .background(AgPalette.surface)
    }
}

struct ComposeInlineProgressBarView: View {
    let progress: ComposeUpdateProgressEvent

    private var displayMessage: String {
        let msg = progress.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !msg.isEmpty {
            if progress.percent > 0 && progress.percent < 100 && !msg.contains("%") {
                return "\(msg) \(progress.percent)%"
            }
            return msg
        }
        if progress.percent > 0 {
            return "拉取镜像 \(progress.percent)%"
        }
        return "处理中..."
    }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                .scaleEffect(0.75)

            Text(displayMessage)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(AgPalette.cyan)
                .lineLimit(1)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(AgPalette.surface)
    }
}

struct SetipSyncPromptBarView: View {
    var prompt: SetipSyncPromptEvent? = nil
    let isPushing: Bool
    let onPush: () -> Void
    let onDismiss: () -> Void

    var statusText: String {
        if prompt?.needsScriptUpgrade == true {
            let cleanVer = (prompt?.localScriptVersion ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if !cleanVer.isEmpty {
                return "区域限制可更新 v\(cleanVer)"
            }
            return "区域限制可更新"
        }
        return "区域列表可更新"
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AgPalette.amber)
                .frame(width: 6, height: 6)

            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(AgPalette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                guard !isPushing else { return }
                AgHaptics.lightTap()
                onPush()
            } label: {
                HStack(spacing: 5) {
                    if isPushing {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.7)
                    }
                    Text("更新并推送")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AgPalette.indigo)
                )
            }
            .buttonStyle(.plain)
            .disabled(isPushing)

            Button {
                AgHaptics.lightTap()
                onDismiss()
            } label: {
                Text("✕")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(AgPalette.textMuted)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 36)
        .background(AgPalette.surface)
    }
}
