//
//  UpdateViews.swift
//  MacRAMMap
//
//  A new version on GitHub: the banner in the main window, the sheet with
//  its changelog and download buttons, and the row in the menu bar panel.
//

import SwiftUI
import AppKit

struct UpdateBanner: View {
    let updates: UpdateController

    var body: some View {
        if let release = updates.announced {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                    Text(verbatim: String(localized: "Có bản mới: MacRAMMap \(release.version)"))
                        .font(.callout.weight(.semibold))
                    Text(verbatim: String(localized: "(bạn đang dùng \(updates.currentVersion))"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Xem & tải…") { updates.isSheetShown = true }
                        .controlSize(.small)
                    Button { updates.postpone() } label: {
                        Image(systemName: "xmark").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Để sau")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.09))
                Divider()
            }
        }
    }
}

struct UpdateSheet: View {
    let updates: UpdateController

    var body: some View {
        if let release = updates.release {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "MacRAMMap \(release.version)")
                            .font(.title2.weight(.semibold))
                        Text(verbatim: String(localized: "Bạn đang dùng \(updates.currentVersion)"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                notes(release)
                Text("Tải về, thoát MacRAMMap rồi kéo bản mới vào Ứng dụng. Cài đặt và lịch sử được giữ nguyên.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Bỏ qua bản này") { updates.skip() }
                    Button("Để sau") { updates.postpone() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Trang phát hành") { open(release.pageURL) }
                    if let zip = release.zipURL {
                        Button("Tải .zip") { open(zip) }
                    }
                    if let dmg = release.dmgURL {
                        Button("Tải .dmg") { open(dmg) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(20)
            .frame(width: 560)
        }
    }

    private func notes(_ release: ReleaseInfo) -> some View {
        let lines = ReleaseNoteLine.parse(release.notes)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if lines.isEmpty {
                    Text("Bản này không có ghi chú.").foregroundStyle(.secondary)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    switch line.kind {
                    case .heading:
                        inline(line.text).font(.headline).padding(.top, 6)
                    case .bullet:
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "•")
                            inline(line.text)
                        }
                    case .text:
                        inline(line.text)
                    }
                }
            }
            .font(.callout)
            .textSelection(.enabled)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 260)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        // Links in the notes: https only.
        .environment(\.openURL, OpenURLAction { $0.scheme == "https" ? .systemAction : .discarded })
    }

    /// **bold**, `code` and links.
    private func inline(_ text: String) -> Text {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
             ?? AttributedString(text))
    }

    private func open(_ url: URL) {
        NSWorkspace.shared.open(url)
        updates.postpone()
    }
}
