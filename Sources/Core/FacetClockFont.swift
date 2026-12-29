// SPDX-License-Identifier: GPL-3.0-only
//
//  FacetClockFont.swift
//  Replaces the Lock Screen clock font for a chosen clock style with a custom
//  font — independently of the system UI font. iOS renders the clock with a
//  numeric-only font per style (PosterKit PRTimeFontConfiguration); those
//  `.*Numeric-*` fonts are used ONLY by the clock, so replacing their file
//  changes just the clock.
//
//  The exact file, PostScript name and family are discovered at runtime via
//  CoreText (the font files under /System/Library/Fonts are world-readable),
//  so the port uses the real identity rather than a guess. Replacement is
//  refused unless every face in the file belongs to the clock style (a
//  dedicated file), so a shared font file is never corrupted. The original is
//  backed up first; writes go through the KRW system-font path (≤ original
//  size, like the System Font tool).
//

import Foundation
import CoreText

enum ClockStyle: String, CaseIterable, Identifiable {
    case rounded, rail, slab, soft, stencil, newYork

    var id: String { rawValue }

    /// PostScript-name prefix of this style's numeric clock font.
    var numericPrefix: String {
        switch self {
        case .rounded: return ".SFRoundedNumeric"
        case .rail: return ".SFRailNumeric"
        case .slab: return ".ADTSlabNumeric"
        case .soft: return ".SFSoftNumeric"
        case .stencil: return ".SFStencilNumeric"
        case .newYork: return ".NewYorkNumeric"
        }
    }

    var title: String {
        switch self {
        case .rounded: return L("Rounded")
        case .rail: return L("Rail")
        case .slab: return L("Slab")
        case .soft: return L("Soft")
        case .stencil: return L("Stencil")
        case .newYork: return L("New York")
        }
    }
}

struct ClockFontFace {
    let postScript: String
    let family: String
}

struct ClockFontInfo {
    let style: ClockStyle
    let path: String
    let fileSize: Int64
    let faces: [ClockFontFace]   // the style's numeric faces in the file
    let totalFaces: Int          // every face in the file
    /// Safe to replace the whole file: all faces belong to this clock style.
    var isDedicated: Bool { totalFaces == faces.count && !faces.isEmpty }
}

enum FacetClockFont {
    private static let fontRoots = [
        "/System/Library/Fonts/CoreAddition",
        "/System/Library/Fonts/Core",
        "/System/Library/Fonts/CoreUI",
        "/System/Library/Fonts",
    ]

    private static func backupDir() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClockFontOriginals", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Locate

    /// Find the font file that provides this style's numeric faces, reading the
    /// real PostScript name + family of every face via CoreText.
    static func locate(_ style: ClockStyle) -> ClockFontInfo? {
        let fm = FileManager.default
        var seen = Set<String>()
        for root in fontRoots {
            guard let en = fm.enumerator(atPath: root) else { continue }
            for case let rel as String in en {
                let ext = (rel as NSString).pathExtension.lowercased()
                guard ext == "ttf" || ext == "ttc" || ext == "otf" else { continue }
                let path = (root as NSString).appendingPathComponent(rel)
                guard seen.insert(path).inserted else { continue }
                guard let info = inspectFile(path, style: style) else { continue }
                return info
            }
        }
        return nil
    }

    private static func inspectFile(_ path: String, style: ClockStyle) -> ClockFontInfo? {
        let url = URL(fileURLWithPath: path)
        guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              !descs.isEmpty else { return nil }
        var matched: [ClockFontFace] = []
        for d in descs {
            let ps = (CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String) ?? ""
            guard ps.hasPrefix(style.numericPrefix) else { continue }
            let fam = (CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String) ?? ps
            matched.append(ClockFontFace(postScript: ps, family: fam))
        }
        guard !matched.isEmpty else { return nil }
        var st = stat()
        let size = stat(path, &st) == 0 ? Int64(st.st_size) : 0
        return ClockFontInfo(style: style, path: path, fileSize: size,
                             faces: matched, totalFaces: descs.count)
    }

    // MARK: - Apply / restore

    struct ApplyResult { let ok: Bool; let message: String }

    static func apply(_ style: ClockStyle, fontData: Data) -> ApplyResult {
        guard let info = locate(style) else {
            return ApplyResult(ok: false, message: "could not find the \(style.title) clock font on this device")
        }
        guard info.isDedicated else {
            return ApplyResult(ok: false, message:
                "\(style.title)'s font file also holds \(info.totalFaces - info.faces.count) non-clock face(s); replacing it would break them, so it is not supported yet (\((info.path as NSString).lastPathComponent))")
        }
        // Rename the imported font to the style's real numeric faces.
        let names = info.faces.map { $0.postScript }
        let family = info.faces.first?.family ?? style.numericPrefix
        let opts = SystemFontPorter.PortOptions(
            postScriptNames: names,
            styleNames: names.map { _ in "Regular" },
            family: family,
            singleFace: names.count == 1,
            matchMetrics: false)
        guard let ported = SystemFontPorter.port(fontData, options: opts), !ported.isEmpty else {
            return ApplyResult(ok: false, message: "could not rebuild the font for \(style.title)")
        }
        guard Int64(ported.count) <= info.fileSize else {
            return ApplyResult(ok: false, message:
                "the rebuilt font (\(ported.count) B) is larger than the original (\(info.fileSize) B); system font files cannot grow — pick a lighter/simpler font")
        }
        // Back up the original once.
        let backup = backupDir().appendingPathComponent(style.rawValue + ".bak")
        if !FileManager.default.fileExists(atPath: backup.path),
           let orig = ToolBackendRegistry.shared.readFile(at: info.path) ?? (try? Data(contentsOf: URL(fileURLWithPath: info.path))) {
            try? orig.write(to: backup)
        }
        let result = ToolBackendRegistry.shared.stageOrWrite(
            data: ported, targetPath: info.path, label: "clockfont:\(style.rawValue)")
        if !result.ok {
            return ApplyResult(ok: false, message: result.message)
        }
        return ApplyResult(ok: true, message: "replaced \((info.path as NSString).lastPathComponent)")
    }

    static func restore(_ style: ClockStyle) -> ApplyResult {
        guard let info = locate(style) else {
            return ApplyResult(ok: false, message: "could not find the \(style.title) clock font")
        }
        let backup = backupDir().appendingPathComponent(style.rawValue + ".bak")
        guard let data = try? Data(contentsOf: backup), !data.isEmpty else {
            return ApplyResult(ok: false, message: "no backup for \(style.title)")
        }
        let result = ToolBackendRegistry.shared.stageOrWrite(
            data: data, targetPath: info.path, label: "clockfont-restore:\(style.rawValue)")
        if result.ok {
            try? FileManager.default.removeItem(at: backup)
            return ApplyResult(ok: true, message: "restored \(style.title)")
        }
        return ApplyResult(ok: false, message: result.message)
    }

    static func hasBackup(_ style: ClockStyle) -> Bool {
        FileManager.default.fileExists(atPath: backupDir().appendingPathComponent(style.rawValue + ".bak").path)
    }
}
