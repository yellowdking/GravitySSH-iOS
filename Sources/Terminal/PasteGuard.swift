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
        pattern: "[\\u0000-\\u0008\\u000B\\u000C\\u000E-\\u001F\\u007F\\u009B]"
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
            "包含高危递归强制删除 (rm -rf)"
        ),
        (try! NSRegularExpression(pattern: "\\bmkfs(\\.\\w+)?\\b"), "包含磁盘格式化命令 (mkfs)"),
        (try! NSRegularExpression(pattern: "\\bdd\\s+[^\\n]*\\bof=/dev/"), "包含直接覆写磁盘设备 (dd of=/dev/...)"),
        (try! NSRegularExpression(pattern: ":\\(\\)\\s*\\{\\s*:\\s*\\|\\s*:\\s*&\\s*\\}\\s*;\\s*:"), "包含 Fork 炸弹"),
        (
            try! NSRegularExpression(
                pattern: "\\bchmod\\s+(?:(?:-R|--recursive)\\s+0?777|0?777\\s+(?:-R|--recursive))\\s+/(?:\\s|$|\\*|;|\\||&)"
            ),
            "包含根目录全权放开 (chmod -R 777 /)"
        ),
        (try! NSRegularExpression(pattern: ">\\s*/dev/(sd|nvme|vd|hd)[a-z]"), "包含重定向覆写块设备"),
        (try! NSRegularExpression(pattern: "\\b(shutdown|poweroff|reboot|init\\s+0)\\b"), "包含关机或重启系统命令"),
        (try! NSRegularExpression(pattern: "\\biptables\\s+(-[A-Za-z]+\\s+)*-F\\b"), "包含清空防火墙规则 (iptables -F)")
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
            warnings.append(
                PasteWarning(
                    kind: .hiddenChars,
                    label: "隐藏/双向控制字符",
                    detail: "内容包含零宽空格或方向控制字符，可能隐藏真实执行的命令"
                )
            )
        }

        if matches(dangerousControlRegex, in: normalized) {
            let hasEscape = normalized.contains("\u{1B}") || normalized.contains("\u{9B}")
            warnings.append(
                PasteWarning(
                    kind: .danger,
                    label: hasEscape ? "终端转义/控制序列" : "异常控制字符",
                    detail: hasEscape
                        ? "内容包含终端控制序列，可能篡改终端状态"
                        : "内容包含不可见控制字符，可能触发非预期操作"
                )
            )
        }

        if candidates.contains(where: { matches(mixedLatinCyrillicRegex, in: $0) }) {
            warnings.append(
                PasteWarning(
                    kind: .homoglyph,
                    label: "可疑同形字混用",
                    detail: "同一单词中混用了拉丁字母与西里尔字母"
                )
            )
        }

        for (regex, detail) in dangerousPatterns {
            if candidates.contains(where: { matches(regex, in: $0) }) {
                warnings.append(PasteWarning(kind: .danger, label: "高危系统命令", detail: detail))
                break
            }
        }

        if candidates.contains(where: { matches(pipeShellRegex, in: $0) }) {
            warnings.append(
                PasteWarning(
                    kind: .pipeShell,
                    label: "远端脚本直接执行",
                    detail: "检测到 curl/wget 管道直接交给 shell 执行"
                )
            )
        }

        let nonEmptyLines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !bracketedPasteActive {
            if nonEmptyLines.count > 1 {
                warnings.append(
                    PasteWarning(
                        kind: .multiline,
                        label: "多行立即执行 (\(nonEmptyLines.count) 行)",
                        detail: "当前未开启括号粘贴，多行内容会逐行回车执行"
                    )
                )
            } else if normalized.contains("\n") {
                warnings.append(
                    PasteWarning(
                        kind: .multiline,
                        label: "含换行将立即执行",
                        detail: "末尾换行符会使命令立即回车执行"
                    )
                )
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
