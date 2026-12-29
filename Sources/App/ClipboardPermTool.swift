// SPDX-License-Identifier: GPL-3.0-only
//
//  ClipboardPermTool.swift
//  Manage the per-app "Paste from Other Apps" (clipboard) permission in bulk.
//  iOS stores it as the TCC service kTCCServicePasteboard; this page lets the
//  user allow every app at once (or revert), writing the TCC database through
//  the KRW file path. See FacetPasteboardTCC.
//

import SwiftUI

struct ClipboardPermTool: View {
    @ObservedObject private var krwAccess = KRWAccessManager.shared
    @EnvironmentObject private var model: AppModel

    private struct App: Identifiable {
        let bundleID: String, name: String
        var id: String { bundleID }
    }

    @State private var apps: [App] = []
    @State private var grants: [String: PasteboardAuth] = [:]
    @State private var selected: Set<String> = []
    @State private var loaded = false
    @State private var busy = false
    @State private var search = ""
    @State private var feedback: ToolOperationFeedback?

    private var filtered: [App] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let base = q.isEmpty ? apps
            : apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
        return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var allowedCount: Int {
        apps.reduce(0) { $0 + (grants[$1.bundleID] == .allowed ? 1 : 0) }
    }

    var body: some View {
        KRWAccessGate {
            List {
                Section {
                    Label(L("This lets every app read your clipboard silently — including verification codes, passwords and wallet addresses. Only turn it on if you understand the risk."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }

                if let feedback {
                    Section { ToolFeedbackRow(feedback: feedback) }
                }

                Section {
                    if !selected.isEmpty {
                        Button {
                            apply(Array(selected), allow: true)
                        } label: {
                            Label(String(format: L("Allow selected (%d)"), selected.count),
                                  systemImage: "checkmark.circle.fill")
                        }
                        .disabled(busy)
                        Button(role: .destructive) {
                            apply(Array(selected), allow: false)
                        } label: {
                            Label(String(format: L("Reset selected to Ask (%d)"), selected.count),
                                  systemImage: "arrow.uturn.backward")
                        }
                        .disabled(busy)
                    }
                    Button {
                        apply(apps.map { $0.bundleID }, allow: true)
                    } label: {
                        Label(L("Allow all apps to read the clipboard"), systemImage: "checkmark.seal.fill")
                    }
                    .disabled(busy || apps.isEmpty)
                    Button(role: .destructive) {
                        apply(apps.map { $0.bundleID }, allow: false)
                    } label: {
                        Label(L("Revert all apps to Ask"), systemImage: "arrow.uturn.backward")
                    }
                    .disabled(busy || apps.isEmpty)
                } footer: {
                    Text(L("Select apps below to allow or reset just those (so you can test one app without touching the rest). “Allow” grants a standing permission; changes take effect after the clipboard daemon reloads (a reboot always applies them)."))
                }

                Section {
                    if !loaded {
                        HStack { ProgressView(); Text(L("Loading installed apps…")).foregroundStyle(.secondary) }
                    } else if filtered.isEmpty {
                        Text(L("No installed apps found.")).foregroundStyle(.secondary)
                    } else {
                        ForEach(filtered) { app in
                            Button { toggleSelection(app) } label: { row(app) }
                                .buttonStyle(.plain)
                                .disabled(busy)
                        }
                    }
                } header: {
                    HStack {
                        Text(loaded
                             ? L("Apps") + " (\(allowedCount)/\(apps.count) " + L("allowed") + ")"
                             : L("Apps"))
                        Spacer()
                        if loaded && !filtered.isEmpty {
                            Button(allFilteredSelected ? L("Deselect all") : L("Select all")) {
                                if allFilteredSelected {
                                    filtered.forEach { selected.remove($0.bundleID) }
                                } else {
                                    filtered.forEach { selected.insert($0.bundleID) }
                                }
                            }
                            .font(.caption).textCase(nil)
                        }
                    }
                } footer: {
                    Text(L("Tap an app to select it. The badge shows its current permission."))
                }
            }
            .searchable(text: $search, prompt: L("Search apps"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await refreshGrants(force: true) } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.disabled(busy)
                }
            }
            .task { await load() }
            .onReceive(krwAccess.$state) { _ in
                if krwAccess.isActive { Task { await refreshGrants() } }
            }
        }
        .navigationTitle(L("Clipboard Access"))
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if busy { ProgressView().controlSize(.large) } }
    }

    private var allFilteredSelected: Bool {
        !filtered.isEmpty && filtered.allSatisfy { selected.contains($0.bundleID) }
    }

    @ViewBuilder
    private func row(_ app: App) -> some View {
        let isSel = selected.contains(app.bundleID)
        HStack(spacing: 12) {
            Image(systemName: isSel ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSel ? Color.accentColor : Color.secondary)
            CarAppIcon(bundleID: app.bundleID).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name.isEmpty ? app.bundleID : app.name)
                Text(app.bundleID).font(.caption.monospaced())
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            statusBadge(grants[app.bundleID] ?? .unknown)
        }
    }

    @ViewBuilder
    private func statusBadge(_ auth: PasteboardAuth) -> some View {
        switch auth {
        case .allowed:
            Text(L("Allowed")).font(.caption).foregroundStyle(.green)
        case .denied:
            Text(L("Denied")).font(.caption).foregroundStyle(.red)
        case .limited:
            Text(L("Limited")).font(.caption).foregroundStyle(.orange)
        case .unknown:
            Text(L("Ask")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        guard !loaded else { return }
        let list = await Task.detached(priority: .userInitiated) { () -> [App] in
            FacetCarIconListApps().compactMap { d in
                guard let bid = d["bundleID"] as? String else { return nil }
                return App(bundleID: bid, name: (d["name"] as? String) ?? bid)
            }
        }.value
        apps = list
        await refreshGrants()
        loaded = true
    }

    private func refreshGrants(force: Bool = false) async {
        let g = await Task.detached(priority: .userInitiated) {
            FacetPasteboardTCC.currentGrants()
        }.value
        if let g {
            grants = g
        } else if force || krwAccess.isActive {
            // Read genuinely failed (vs. "no grants"): tell the user instead of
            // silently showing everything as Ask.
            feedback = ToolOperationFeedback(
                kind: .warning,
                title: L("Could not read current permissions"),
                detail: L("Activate system file access, then tap refresh."))
        }
    }

    private func toggleSelection(_ app: App) {
        if selected.contains(app.bundleID) { selected.remove(app.bundleID) }
        else { selected.insert(app.bundleID) }
    }

    private func apply(_ bundleIDs: [String], allow: Bool) {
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
            let result = await Task.detached(priority: .userInitiated) {
                let r = FacetPasteboardTCC.apply(bundleIDs, allow: allow)
                if r.ok { FacetPasteboardTCC.reloadTCCD() }
                return r
            }.value
            await refreshGrants()
            busy = false
            if result.ok {
                feedback = ToolOperationFeedback(
                    kind: .success,
                    title: allow
                        ? String(format: L("Allowed %d app(s)"), result.changed)
                        : String(format: L("Reverted %d app(s) to Ask"), result.changed),
                    detail: L("If an app still prompts, reboot to apply."))
            } else {
                feedback = ToolOperationFeedback(
                    kind: .error,
                    title: L("Could not update clipboard access"),
                    technicalDetails: result.message)
            }
        }
    }
}
