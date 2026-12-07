import Foundation

enum PasteWarningKind: String, Equatable, Sendable {
    case danger
    case pipeShell
    case hiddenChars
    case homoglyph
    case multiline
}

struct PasteWarning: Identifiable, Equatable, Sendable {
    var id: String { "\(kind.rawValue):\(label)" }
    let kind: PasteWarningKind
    let label: String
    let detail: String
}

struct PasteInspection: Equatable, Sendable {
    let needsConfirm: Bool
    let hasHiddenChars: Bool
    let warnings: [PasteWarning]
}

enum PasteGuard {
    private static let hiddenCharsRegex = try! NSRegularExpression(
        pattern: "[\\u200B-\\u200F\\u202A-\\u202E\\u2060-\\u2069\\uFEFF]"
    )
    private static let bracketedPasteMarkerRegex = try! NSRegularExpression(
        pattern: "(?:\\u001B\\[|\\u009B)20[01]~"
    )
    private static let dangerousControlRegex = try! NSRegularExpression(
        pattern: "[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F-\\u009F]"
    )
    private static let pipeShellRegex = try! NSRegularExpression(
        pattern: "\\b(curl|wget)\\b[^\\n|]*\\|\\s*(sudo\\s+)?(sh|bash|zsh|ash)\\b",
        options: [.caseInsensitive]
    )
    private static let mixedLatinCyrillicRegex = try! NSRegularExpression(
        pattern: "(?=[A-Za-z0-9_-]*[A-Za-z])(?=[A-Za-z0-9_\\u0400-\\u04FF-]*[\\u0400-\\u04FF])[A-Za-z0-9_\\u0400-\\u04FF-]+"
    )

    private static let rmTargets = "(?:/(?:\\s|$|\\*|;|\\||&)|~/?(?:\\s|$|\\*|;|\\||&)|\\*(?:\\s|$|\\*|;|\\||&))"
    private static let dangerousPatterns: [(NSRegularExpression, String)] = [
        (
            try! NSRegularExpression(
                pattern: "\\brm\\s+(?:" +
                    "(?:-[a-zA-Z]*[rR][a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*[rR][a-zA-Z]*)|" +
                    "(?:(?:-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)\\s+(?:-[a-zA-Z-]+\\s+)*(?:-[a-zA-Z]*f[a-zA-Z]*|--force))|" +
                    "(?:(?:-[a-zA-Z]*f[a-zA-Z]*|--force)\\s+(?:-[a-zA-Z-]+\\s+)*(?:-[a-zA-Z]*[rR][a-zA-Z]*|--recursive))" +
                    ")(?:\\s+-[a-zA-Z-]+)*\\s+\(rmTargets)"
            ),
            "高危删除命令"
        ),
        (try! NSRegularExpression(pattern: "\\bmkfs(\\.\\w+)?\\b"), "磁盘格式化命令"),
        (try! NSRegularExpression(pattern: "\\bdd\\s+[^\\n]*\\bof=/dev/"), "覆写磁盘设备"),
        (try! NSRegularExpression(pattern: ":\\(\\)\\s*\\{\\s*:\\s*\\|\\s*:\\s*&\\s*\\}\\s*;\\s*:"), "高危进程炸弹"),
        (
            try! NSRegularExpression(
                pattern: "\\bchmod\\s+(?:(?:-R|--recursive)\\s+0?777|0?777\\s+(?:-R|--recursive))\\s+/(?:\\s|$|\\*|;|\\||&)"
            ),
            "根目录权限放开"
        ),
        (try! NSRegularExpression(pattern: ">\\s*/dev/(sd|nvme|vd|hd)[a-z]"), "覆写块设备"),
        (try! NSRegularExpression(pattern: "\\b(shutdown|poweroff|reboot|init\\s+0)\\b"), "关机或重启命令"),
        (try! NSRegularExpression(pattern: "\\biptables\\s+(-[A-Za-z]+\\s+)*-F\\b"), "清空防火墙规则")
    ]

    static func stripHiddenChars(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return hiddenCharsRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    static func sanitizePasteText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var current = raw
        while true {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let next = bracketedPasteMarkerRegex.stringByReplacingMatches(
                in: current,
                options: [],
                range: range,
                withTemplate: ""
            )
            if next == current { break }
            current = next
        }
        return current
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func formatPastePayload(_ payload: String, bracketed: Bool) -> String {
        let clean = sanitizePasteText(payload)
        guard !clean.isEmpty else { return "" }
        let crNormalized = clean.replacingOccurrences(of: "\n", with: "\r")
        return bracketed ? "\u{1B}[200~\(crNormalized)\u{1B}[201~" : crNormalized
    }

    static func shouldRouteInsertTextAsPaste(_ text: String) -> Bool {
        guard text.count > 1 else { return false }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v == 0x0A || v == 0x0D { return true }
            if v <= 0x08 || v == 0x0B || v == 0x0C || (v >= 0x0E && v <= 0x1F) || (v >= 0x7F && v <= 0x9F) {
                return true
            }
            if (v >= 0x200B && v <= 0x200F) || (v >= 0x202A && v <= 0x202E) || (v >= 0x2060 && v <= 0x2069) || v == 0xFEFF {
                return true
            }
        }
        return false
    }

    static func inspect(_ text: String, bracketedPasteActive: Bool = false) -> PasteInspection {
        guard !text.isEmpty else {
            return PasteInspection(needsConfirm: false, hasHiddenChars: false, warnings: [])
        }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var warnings: [PasteWarning] = []
        let hasHidden = matches(hiddenCharsRegex, in: normalized)
        let purified = hasHidden ? stripHiddenChars(normalized) : normalized
        let candidates = hasHidden ? [normalized, purified] : [normalized]

        if hasHidden {
            warnings.append(PasteWarning(kind: .hiddenChars, label: "含隐藏控制字符", detail: ""))
        }

        if matches(dangerousControlRegex, in: normalized) {
            let hasEscape = normalized.contains("\u{1B}") || normalized.unicodeScalars.contains {
                $0.value == 0x90 || $0.value == 0x9B || $0.value == 0x9D || $0.value == 0x9E || $0.value == 0x9F
            }
            warnings.append(PasteWarning(kind: .danger, label: hasEscape ? "含终端控制序列" : "含异常控制字符", detail: ""))
        }

        if candidates.contains(where: { matches(mixedLatinCyrillicRegex, in: $0) }) {
            warnings.append(PasteWarning(kind: .homoglyph, label: "含同形混淆字符", detail: ""))
        }

        for (regex, label) in dangerousPatterns {
            if candidates.contains(where: { matches(regex, in: $0) }) {
                warnings.append(PasteWarning(kind: .danger, label: label, detail: ""))
                break
            }
        }

        if candidates.contains(where: { matches(pipeShellRegex, in: $0) }) {
            warnings.append(PasteWarning(kind: .pipeShell, label: "远端脚本直接执行", detail: ""))
        }

        let nonEmptyLines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !bracketedPasteActive {
            if nonEmptyLines.count > 1 {
                warnings.append(PasteWarning(kind: .multiline, label: "多行立即执行", detail: ""))
            } else if normalized.contains("\n") {
                warnings.append(PasteWarning(kind: .multiline, label: "含换行立即执行", detail: ""))
            }
        }

        return PasteInspection(
            needsConfirm: !warnings.isEmpty,
            hasHiddenChars: hasHidden,
            warnings: warnings
        )
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }
}
