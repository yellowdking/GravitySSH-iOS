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

    private var topItems: [CompletionItem] {
        Array(suggestions.prefix(3))
    }

    var body: some View {
        let items = topItems
        if !items.isEmpty, canvasSize.width > 0, canvasSize.height > 0 {
            let popupHeight: CGFloat = 26 + CGFloat(items.count) * 40 + 6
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
                .frame(height: 26)

                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 {
                        Divider()
                            .overlay(AgPalette.border)
                    }
                    AutocompleteRowButton(
                        item: item,
                        prefixText: resolvePrefix(for: item),
                        hideDesc: Self.hiddenDescSources.contains(item.source)
                    ) {
                        AgHaptics.selectionTick()
                        onSelect(item)
                    }
                }
            }
            .frame(width: popupWidth)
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

    private func resolvePrefix(for item: CompletionItem) -> String {
        let trimmedStart = inputLine.drop(while: \.isWhitespace)
        if item.source == "history" || item.source == "history_local" {
            return String(trimmedStart)
        }
        if inputLine.last?.isWhitespace == true {
            return ""
        }
        let lastToken = inputLine.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        if item.source == "dir" || item.source == "file" {
            if let slash = lastToken.lastIndex(of: "/") {
                return String(lastToken[lastToken.index(after: slash)...])
            }
        }
        return lastToken
    }
}

private struct AutocompleteRowButton: View {
    let item: CompletionItem
    let prefixText: String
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
        if !prefixText.isEmpty, item.command.lowercased().hasPrefix(prefixText.lowercased()) {
            let count = min(prefixText.count, item.command.count)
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
