// SPDX-License-Identifier: GPL-3.0-only
//
//  ClockFontTool.swift
//  Replace the Lock Screen clock font, per clock style, with a custom font —
//  independently of the system UI font. See FacetClockFont.
//

import SwiftUI

struct ClockFontTool: View {
    @ObservedObject private var krwAccess = KRWAccessManager.shared
    @EnvironmentObject private var model: AppModel

    @State private var info: [ClockStyle: ClockFontInfo?] = [:]   // nil = not found
    @State private var loaded = false
    @State private var busy = false
    @State private var pickStyle: ClockStyle?
    @State private var showPicker = false
    @State private var feedback: ToolOperationFeedback?

    var body: some View {
        KRWAccessGate {
            List {
                Section {
                    Text(L("Pick a clock style, import a font, and apply — it replaces only that style's clock font, not the system font. Then set your Lock Screen clock to that style in Settings → Customize. The original is backed up; use Restore to revert."))
                        .font(.footnote).foregroundStyle(.secondary)
                }

                if let feedback {
                    Section { ToolFeedbackRow(feedback: feedback) }
                }

                ForEach(ClockStyle.allCases) { style in
                    Section {
                        styleRow(style)
                    } header: {
                        Text(style.title)
                    }
                }
            }
            .task { await load() }
        }
        .navigationTitle(L("Lock Screen Clock Font"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .sheet(isPresented: $showPicker) {
            FontCopyDocumentPicker(types: Self.fontTypes) { urls in
                showPicker = false
                guard let style = pickStyle, let url = urls.first else { return }
                apply(style, url: url)
            }
            .ignoresSafeArea()
        }
    }

    private static let fontTypes = SystemFontTool.fontTypes

    @ViewBuilder
    private func styleRow(_ style: ClockStyle) -> some View {
        if !loaded {
            HStack { ProgressView(); Text(L("Scanning system fonts…")).foregroundStyle(.secondary) }
        } else {
            let found = info[style] ?? nil
            if let found {
                Text(String(format: L("Font file: %@"), (found.path as NSString).lastPathComponent))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                if found.isDedicated {
                    Button {
                        pickStyle = style; showPicker = true
                    } label: {
                        Label(L("Import a font & apply"), systemImage: "square.and.arrow.down")
                    }
                    .disabled(busy)
                    if FacetClockFont.hasBackup(style) {
                        Button(role: .destructive) { restore(style) } label: {
                            Label(L("Restore original"), systemImage: "arrow.uturn.backward")
                        }
                        .disabled(busy)
                    }
                } else {
                    Label(L("This style shares its font file with other fonts, so it can't be replaced safely yet."),
                          systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } else {
                Text(L("Not available on this device.")).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        guard !loaded else { return }
        let found = await Task.detached(priority: .userInitiated) { () -> [ClockStyle: ClockFontInfo?] in
            var out: [ClockStyle: ClockFontInfo?] = [:]
            for style in ClockStyle.allCases { out[style] = FacetClockFont.locate(style) }
            return out
        }.value
        info = found
        loaded = true
    }

    private func apply(_ style: ClockStyle, url: URL) {
        guard !busy else { return }
        guard krwAccess.isActive else {
            krwAccess.activate()
            feedback = ToolOperationFeedback(
                kind: .warning,
                title: L("System access is still starting"),
                detail: L("Activating system file access; try again when it is active."))
            return
        }
        busy = true; feedback = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { () -> FacetClockFont.ApplyResult in
                guard let data = try? Data(contentsOf: url) else {
                    return FacetClockFont.ApplyResult(ok: false, message: "could not read the chosen font")
                }
                return FacetClockFont.apply(style, fontData: data)
            }.value
            busy = false
            if result.ok {
                feedback = ToolOperationFeedback(
                    kind: .success,
                    title: String(format: L("Applied to %@ clock"), style.title),
                    detail: L("Set your Lock Screen clock to this style, then reboot (or re-pick the font in Customize) to see it."))
            } else {
                feedback = ToolOperationFeedback(
                    kind: .error,
                    title: L("Could not apply clock font"),
                    technicalDetails: result.message)
            }
        }
    }

    private func restore(_ style: ClockStyle) {
        guard !busy else { return }
        busy = true; feedback = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                FacetClockFont.restore(style)
            }.value
            busy = false
            feedback = ToolOperationFeedback(
                kind: result.ok ? .success : .error,
                title: result.ok ? String(format: L("Restored %@ clock"), style.title)
                                 : L("Could not restore clock font"),
                technicalDetails: result.ok ? nil : result.message)
        }
    }
}
