import SwiftUI

struct AutocompletePopupView: View {
    let suggestions: [CompletionItem]
    let inputLine: String
    let cursorRow: Int
    let cursorCol: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let canvasSize: CGSize
    let padX: CGFloat
    let padY: CGFloat
    let onSelect: (CompletionItem) -> Void
    let onDismiss: () -> Void

    private static let hiddenDescSources: Set<String> = ["dir", "file", "history", "history_local"]

    var topItems: [CompletionItem] {
        Array(suggestions.prefix(5))
    }

    var body: some View {
        let items = topItems
        if !items.isEmpty, canvasSize.width > 0, canvasSize.height > 0 {
            let rowHeight: CGFloat = 40
            let headerHeight: CGFloat = 26
            let fullRowsHeight = CGFloat(items.count) * rowHeight + CGFloat(max(0, items.count - 1))
            let maxAvailableHeight = max(headerHeight + rowHeight + 6, min(headerHeight + 3 * rowHeight + 18, canvasSize.height - 16))
            let maxListHeight = max(rowHeight, maxAvailableHeight - headerHeight - 6)
            let listHeight = min(fullRowsHeight, maxListHeight)
            let needsScroll = fullRowsHeight > listHeight + 0.5
            let popupHeight = headerHeight + listHeight + 6
            let popupWidth = min(280, max(180, canvasSize.width - 16))
            let gap: CGFloat = 6
            let margin: CGFloat = 8
            let cursorTop = padY + CGFloat(cursorRow) * cellHeight
            let cursorLeft = padX + CGFloat(cursorCol) * cellWidth

            let rawY = (cursorRow > 2 && cursorTop - popupHeight - gap >= margin)
                ? (cursorTop - popupHeight - gap)
                : (cursorTop + cellHeight + gap)
            let clampedY = min(max(margin, rawY), max(margin, canvasSize.height - popupHeight - margin))
            let clampedX = min(max(margin, cursorLeft - 12), max(margin, canvasSize.width - popupWidth - margin))

            VStack(spacing: 0) {
                HStack {
                    Text("补全")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(AgPalette.textMuted)
                    Spacer()
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(AgPalette.textMuted)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: headerHeight)

                if needsScroll {
                    ScrollView(.vertical, showsIndicators: true) {
                        rowsStack(items)
                    }
                    .frame(height: listHeight)
                } else {
                    rowsStack(items)
                        .frame(height: listHeight)
                }
            }
            .padding(.bottom, 6)
            .frame(width: popupWidth, height: popupHeight)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AgPalette.card.opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(AgPalette.borderStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.38), radius: 8, y: 3)
            .position(x: clampedX + popupWidth * 0.5, y: clampedY + popupHeight * 0.5)
        }
    }

    @ViewBuilder
    private func rowsStack(_ items: [CompletionItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                    Divider()
                        .overlay(AgPalette.border)
                }
                AutocompleteRowButton(
                    item: item,
                    matchedCount: Self.matchedPrefixCharacterCount(inputLine: inputLine, item: item),
                    hideDesc: Self.hiddenDescSources.contains(item.source)
                ) {
                    AgHaptics.selectionTick()
                    onSelect(item)
                }
            }
        }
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

    /// Matches `query` against `command` with unquoted whitespace runs collapsed, returning how many `Character`s
    /// from the beginning of `command` correspond to `query`.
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

        // Skip leading unquoted whitespace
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
                    // Query ended with trailing whitespace: highlight through the first whitespace char in command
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

private struct AutocompleteRowButton: View {
    let item: CompletionItem
    let matchedCount: Int
    let hideDesc: Bool
    let action: () -> Void

    private var badgeSpec: (String, Color) {
        switch item.source {
        case "dir": return ("目录", AgPalette.cyan)
        case "file": return ("文件", AgPalette.green)
        case "flag": return ("参数", AgPalette.amber)
        case "subcmd": return (item.category.isEmpty ? "命令" : item.category, AgPalette.indigoLight)
        case "history", "history_local": return ("历史", AgPalette.textMuted)
        default: return (item.category.isEmpty ? "命令" : item.category, AgPalette.indigoLight)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                highlightedCommandText
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !hideDesc && !item.description.isEmpty && item.description != badgeSpec.0 {
                    Text(item.description)
                        .font(.system(size: 10.5))
                        .foregroundColor(AgPalette.textMuted)
                        .lineLimit(1)
                        .frame(maxWidth: 74, alignment: .trailing)
                }

                AgBadge(text: badgeSpec.0, color: badgeSpec.1)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .contentShape(Rectangle())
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
                .font(AgFont.mono(12.5, weight: .bold))
                .foregroundColor(AgPalette.cyan)
                + Text(tail)
                .font(AgFont.mono(12.5))
                .foregroundColor(AgPalette.textPrimary)
        }
        return Text(item.command)
            .font(AgFont.mono(12.5))
            .foregroundColor(AgPalette.textPrimary)
    }
}
