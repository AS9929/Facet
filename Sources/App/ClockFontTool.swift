// SPDX-License-Identifier: GPL-3.0-only
//
//  ClockFontTool.swift
//  Replace the Lock Screen clock font with a custom font. Every clock style
//  lives in one collection (ADTTime.ttc), so this replaces the whole file:
//  whichever style the user picks on the Lock Screen renders their font. See
//  FacetClockFont.
//

import SwiftUI

struct ClockFontTool: View {
    @ObservedObject private var krwAccess = KRWAccessManager.shared

    @State private var file: ClockFontFile?
    @State private var diag: [String] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var showPicker = false
    @State private var feedback: ToolOperationFeedback?

    private static let fontTypes = SystemFontTool.fontTypes

    var body: some View {
        KRWAccessGate {
            List {
                Section {
                    Text(L("Replaces the Lock Screen clock font with a font you pick — all clock styles live in one file, so whichever style you set on the Lock Screen will show your font. It does not change the system UI font. The original is backed up; use Restore to revert."))
                        .font(.footnote).foregroundStyle(.secondary)
                }

                if let feedback {
                    Section { ToolFeedbackRow(feedback: feedback) }
                }

                Section {
                    if !loaded {
                        HStack { ProgressView(); Text(L("Scanning system fonts…")).foregroundStyle(.secondary) }
                    } else if let file {
                        LabeledContent(L("Clock font file"), value: (file.path as NSString).lastPathComponent)
                            .font(.caption.monospaced())
                        ForEach(file.faces.indices, id: \.self) { i in
                            Text("• " + clockStyleName(file.faces[i].postScript))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(L("Could not find the Lock Screen clock font on this device."))
                            .foregroundStyle(.secondary)
                        ForEach(diag, id: \.self) { line in
                            Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(L("Styles covered"))
                }

                if loaded, let file, file.isClockDedicated {
                    Section {
                        Button {
                            showPicker = true
                        } label: {
                            Label(L("Import a font & apply"), systemImage: "square.and.arrow.down")
                        }
                        .disabled(busy)
                        if FacetClockFont.hasBackup() {
                            Button(role: .destructive) { restore() } label: {
                                Label(L("Restore original"), systemImage: "arrow.uturn.backward")
                            }
                            .disabled(busy)
                        }
                    } footer: {
                        Text(L("The font must be no larger than the original file after rebuild. After applying, set your Lock Screen clock to any style, then reboot to see it."))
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
                guard let url = urls.first else { return }
                apply(url: url)
            }
            .ignoresSafeArea()
        }
    }

    private func clockStyleName(_ ps: String) -> String {
        if ps.contains("Slab") { return L("Slab") }
        if ps.contains("NewYork") { return L("New York") }
        if ps.contains("Rail") { return L("Rail") }
        if ps.contains("Rounded") { return L("Rounded") }
        if ps.contains("Soft") { return L("Soft") }
        if ps.contains("Stencil") { return L("Stencil") }
        return ps
    }

    private func load() async {
        guard !loaded else { return }
        let (f, d) = await Task.detached(priority: .userInitiated) { () -> (ClockFontFile?, [String]) in
            let found = FacetClockFont.locate()
            return (found, found == nil ? FacetClockFont.diagnose() : [])
        }.value
        file = f
        diag = d
        loaded = true
    }

    private func apply(url: URL) {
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
                return FacetClockFont.apply(fontData: data)
            }.value
            busy = false
            if result.ok {
                feedback = ToolOperationFeedback(
                    kind: .success,
                    title: L("Clock font applied"),
                    detail: L("Set your Lock Screen clock to any style, then reboot to see it."))
            } else {
                feedback = ToolOperationFeedback(
                    kind: .error,
                    title: L("Could not apply clock font"),
                    technicalDetails: result.message)
            }
        }
    }

    private func restore() {
        guard !busy else { return }
        busy = true; feedback = nil
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { FacetClockFont.restore() }.value
            busy = false
            feedback = ToolOperationFeedback(
                kind: result.ok ? .success : .error,
                title: result.ok ? L("Clock font restored") : L("Could not restore clock font"),
                technicalDetails: result.ok ? nil : result.message)
        }
    }
}
