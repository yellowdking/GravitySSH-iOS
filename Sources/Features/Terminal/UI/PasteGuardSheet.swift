import SwiftUI

struct PasteGuardSheet: View {
    let rawText: String
    let inspection: PasteInspection
    let bracketedPaste: Bool
    let onConfirmText: (String) -> Void
    let onCancel: () -> Void

    @State private var currentText: String
    @State private var currentInspection: PasteInspection

    init(
        rawText: String,
        inspection: PasteInspection,
        bracketedPaste: Bool,
        onConfirmText: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.rawText = rawText
        self.inspection = inspection
        self.bracketedPaste = bracketedPaste
        self.onConfirmText = onConfirmText
        self.onCancel = onCancel
        _currentText = State(initialValue: rawText)
        _currentInspection = State(initialValue: inspection)
    }

    private var purifiedText: String {
        PasteGuard.stripHiddenChars(currentText)
    }

    private var purifiedInspection: PasteInspection? {
        guard currentInspection.hasHiddenChars else { return nil }
        return PasteGuard.inspect(purifiedText, bracketedPasteActive: bracketedPaste)
    }

    private var purifiedStillRisky: Bool {
        purifiedInspection?.needsConfirm == true
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(currentInspection.warnings.enumerated()), id: \.offset) { _, warn in
                            let isHighRisk = warn.kind == .danger || warn.kind == .hiddenChars
                            let tint = isHighRisk ? AgPalette.red : AgPalette.amber
                            VStack(alignment: .leading, spacing: 4) {
                                Text(warn.label)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(tint)
                                if !warn.detail.isEmpty {
                                    Text(warn.detail)
                                        .font(.system(size: 12.5))
                                        .foregroundColor(AgPalette.textPrimary)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(tint.opacity(0.13))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(tint.opacity(0.5), lineWidth: 1)
                            )
                        }

                        if currentInspection.hasHiddenChars && purifiedStillRisky {
                            AgBanner(
                                text: "净化后仍含高危内容",
                                color: AgPalette.red
                            )
                        }

                        Text("粘贴预览")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(AgPalette.textMuted)
                            .padding(.top, 2)

                        Text(String(currentText.prefix(1200)))
                            .font(AgFont.mono(12))
                            .foregroundColor(AgPalette.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AgPalette.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(AgPalette.border, lineWidth: 1)
                            )
                    }
                    .padding(14)
                }

                Divider()
                    .overlay(AgPalette.border)

                HStack(spacing: 10) {
                    if currentInspection.hasHiddenChars, let nextInsp = purifiedInspection {
                        AgSecondaryButton(
                            title: purifiedStillRisky ? "仅净化预览" : "净化后粘贴",
                            tint: AgPalette.cyan
                        ) {
                            if purifiedStillRisky {
                                currentText = purifiedText
                                currentInspection = nextInsp
                            } else {
                                onConfirmText(purifiedText)
                            }
                        }
                    }

                    AgPrimaryButton(title: "确认粘贴", destructive: true) {
                        onConfirmText(currentText)
                    }
                }
                .padding(14)
                .background(AgPalette.surface.ignoresSafeArea(edges: .bottom))
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("粘贴拦截")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        onCancel()
                    }
                    .foregroundColor(AgPalette.textSecondary)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
