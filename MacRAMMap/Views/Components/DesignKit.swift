//
//  DesignKit.swift
//  MacRAMMap
//
//  Shared visual building blocks so every screen looks consistent:
//  cards, section headers, the RAM ring gauge, the composition bar,
//  app icons and status pills.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Card

struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    var fillHeight: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 16, fillHeight: Bool = false) -> some View {
        modifier(CardModifier(padding: padding, fillHeight: fillHeight))
    }
}

// MARK: - Fill Layout

/// Takes exactly the space it is offered and places its content there,
/// without ever asking the content how big it would like to be.
///
/// Used for the detail column: NSSplitView sizes itself from the column's
/// minimum size, which SwiftUI gets by laying the whole page out at zero
/// width on every update. That was slow, and text that grows at zero width
/// once made the column taller than the window.
struct FillAvailableSpace: Layout {
    /// Size reported when asked for an ideal size (no size offered).
    var idealSize = CGSize(width: 1070, height: 780)

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: idealSize)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

// MARK: - Section Header

struct SectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    var tint: Color = .accentColor
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .font(.system(size: 13, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.headline)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, systemImage: String? = nil, tint: Color = .accentColor) {
        self.init(title: title, subtitle: subtitle, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

// MARK: - Ring Gauge

struct RingGauge<Center: View>: View {
    let fraction: Double
    let color: Color
    var lineWidth: CGFloat = 14
    @ViewBuilder var center: () -> Center

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            // Solid stroke, no implicit animation: the value changes every few
            // seconds, and an animated conic gradient is drawn on the CPU each
            // frame (it was most of the app's idle CPU use).
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center()
        }
    }
}

// MARK: - Memory Composition

/// One slice of physical RAM, as shown on the composition bar.
struct MemorySlice: Identifiable {
    let id: String
    let name: String
    let detail: String
    let bytes: UInt64
    let color: Color
}

enum MemoryComposition {
    /// RAM split into the parts a user can reason about. The slices add up to
    /// total RAM: what the kernel does not count is the reserved part.
    static func slices(for s: SystemMemorySnapshot) -> [MemorySlice] {
        var slices = [
            MemorySlice(id: "app", name: String(localized: "Ứng dụng"), detail: String(localized: "Bộ nhớ các ứng dụng đang mở. Chỉ giảm khi thoát ứng dụng."),
                        bytes: s.appMemoryBytes, color: MemoryColors.appMemory),
            MemorySlice(id: "wired", name: String(localized: "Cố định"), detail: String(localized: "Nhân hệ thống và driver dùng. Không thể giải phóng."),
                        bytes: s.wiredBytes, color: MemoryColors.wired),
            MemorySlice(id: "compressed", name: String(localized: "Đã nén"), detail: String(localized: "Dữ liệu macOS nén lại để tiết kiệm RAM."),
                        bytes: s.compressorBytes, color: MemoryColors.compressed),
            MemorySlice(id: "cache", name: String(localized: "Bộ nhớ đệm"), detail: String(localized: "Tệp được giữ sẵn để mở nhanh. macOS tự giải phóng khi cần."),
                        bytes: s.cachedFilesBytes, color: MemoryColors.fileCache),
            MemorySlice(id: "free", name: String(localized: "Trống"), detail: String(localized: "Chưa dùng tới."),
                        bytes: s.freeBytes, color: MemoryColors.free),
        ]
        MemoryBreakdown.appendReserved(to: &slices, total: s.totalPhysicalMemory)
        return slices
    }
}

/// Exact breakdowns of physical RAM for the technical section. Each one adds
/// up to total RAM.
///
/// There is deliberately no cross-tab (for example "file cache that is
/// inactive"): the kernel counts pages by purpose (internal, external,
/// purgeable) and by state (active, inactive, speculative) separately, and
/// no API gives the overlap.
enum MemoryBreakdown {
    /// By what the memory holds. Ứng dụng + Có thể huỷ + Bộ nhớ đệm tệp
    /// covers the same pages as Đang hoạt động + Không hoạt động + Đọc trước.
    static func byUsage(_ s: SystemMemorySnapshot) -> [MemorySlice] {
        var slices = [
            MemorySlice(id: "app", name: String(localized: "Ứng dụng"),
                        detail: String(localized: "Dữ liệu ứng dụng tự cấp phát (trang ẩn danh), trừ phần có thể huỷ. Giống \"Bộ nhớ ứng dụng\" của Activity Monitor."),
                        bytes: s.appMemoryBytes, color: MemoryColors.appMemory),
            MemorySlice(id: "purgeable", name: String(localized: "Có thể huỷ"),
                        detail: String(localized: "Vùng ứng dụng đánh dấu purgeable. macOS bỏ đi ngay khi cần RAM, không phải ghi ra ổ đĩa."),
                        bytes: s.purgeableBytes, color: MemoryColors.purgeable.opacity(0.55)),
            MemorySlice(id: "file", name: String(localized: "Bộ nhớ đệm tệp"),
                        detail: String(localized: "Nội dung tệp giữ trong RAM (trang file-backed), kể cả trang đọc trước. macOS bỏ đi ngay khi cần RAM."),
                        bytes: s.externalBytes, color: MemoryColors.fileCache),
            MemorySlice(id: "wired", name: String(localized: "Cố định"),
                        detail: String(localized: "Nhân hệ thống và driver giữ cố định trong RAM. Không nén, không swap được."),
                        bytes: s.wiredBytes, color: MemoryColors.wired),
            MemorySlice(id: "compressed", name: String(localized: "Đã nén"),
                        detail: String(localized: "RAM bộ nén đang dùng để chứa dữ liệu đã nén."),
                        bytes: s.compressorBytes, color: MemoryColors.compressed),
            MemorySlice(id: "free", name: String(localized: "Trống"),
                        detail: String(localized: "Trang chưa dùng, cấp được ngay."),
                        bytes: s.freeBytes, color: MemoryColors.free),
        ]
        appendReserved(to: &slices, total: s.totalPhysicalMemory)
        return slices
    }

    /// By page state, as the kernel's page queues count it.
    static func byState(_ s: SystemMemorySnapshot) -> [MemorySlice] {
        var slices = [
            MemorySlice(id: "active", name: String(localized: "Đang hoạt động"),
                        detail: String(localized: "Trang vừa được dùng gần đây."),
                        bytes: s.activeBytes, color: MemoryColors.active),
            MemorySlice(id: "inactive", name: String(localized: "Không hoạt động"),
                        detail: String(localized: "Trang lâu chưa dùng. Nếu là bộ nhớ đệm tệp, macOS bỏ đi ngay khi cần; nếu là dữ liệu ứng dụng, macOS nén hoặc swap."),
                        bytes: s.inactiveBytes, color: MemoryColors.inactive),
            MemorySlice(id: "speculative", name: String(localized: "Đọc trước"),
                        detail: String(localized: "Trang tệp macOS đọc sẵn nhưng chưa ai dùng tới. Bị bỏ đi đầu tiên khi cần RAM."),
                        bytes: s.speculativeBytes, color: MemoryColors.speculative),
            MemorySlice(id: "wired", name: String(localized: "Cố định"),
                        detail: String(localized: "Nhân hệ thống và driver giữ cố định trong RAM. Không nén, không swap được."),
                        bytes: s.wiredBytes, color: MemoryColors.wired),
            MemorySlice(id: "compressed", name: String(localized: "Đã nén"),
                        detail: String(localized: "RAM bộ nén đang dùng để chứa dữ liệu đã nén."),
                        bytes: s.compressorBytes, color: MemoryColors.compressed),
            MemorySlice(id: "free", name: String(localized: "Trống"),
                        detail: String(localized: "Trang chưa dùng, cấp được ngay."),
                        bytes: s.freeBytes, color: MemoryColors.free),
        ]
        appendReserved(to: &slices, total: s.totalPhysicalMemory)
        return slices
    }

    static let reservedColor = Color.gray.opacity(0.45)

    /// Adds what the kernel does not count, so the slices sum to total RAM.
    /// That is RAM firmware and hardware keep from boot
    /// (hw.memsize − hw.memsize_usable), plus a few MB of pages in transit.
    static func appendReserved(to slices: inout [MemorySlice], total: UInt64) {
        let counted = slices.reduce(UInt64(0)) { $0 &+ $1.bytes }
        guard total > counted else { return }
        slices.append(MemorySlice(
            id: "reserved", name: String(localized: "Giữ riêng"),
            detail: String(localized: "Firmware và phần cứng giữ riêng từ lúc khởi động. macOS không dùng được phần này."),
            bytes: total - counted, color: reservedColor))
    }
}

struct CompositionBar: View {
    let slices: [MemorySlice]
    let total: UInt64
    var height: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(slices.filter { $0.bytes > 0 }) { slice in
                    Rectangle()
                        .fill(slice.color)
                        .frame(width: max(2, geo.size.width * CGFloat(Double(slice.bytes) / Double(max(total, 1))) - 2))
                        .help("\(slice.name): \(ByteFormatter.format(slice.bytes)) — \(slice.detail)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: height)
        .clipShape(Capsule())
    }
}

// MARK: - Status Pill

struct StatusPill: View {
    let text: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label {
            Text(verbatim: text)
                .font(.caption.weight(.semibold))
        } icon: {
            Image(systemName: systemImage)
                .font(.caption)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.13), in: Capsule())
    }
}

extension MemoryPressureLevel {
    @MainActor var pill: StatusPill {
        StatusPill(text: label, systemImage: systemImage, color: color)
    }
}

// MARK: - App Icon

/// App icons, kept small.
///
/// NSWorkspace gives each icon as one image holding every size up to
/// 1024 × 1024 px. Shown in a table cell, AppKit decoded the biggest one:
/// 4 MB per icon, kept for as long as the image lived, which was a third of
/// the app's memory. So each icon is drawn once into bitmaps of the size it
/// is shown at (1× and 2×, a few KB), and only those are kept.
@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage] = [:]

    /// Drop every cached icon bitmap (called when the main window closes or
    /// macOS signals memory pressure).
    static func clear() {
        cache.removeAll(keepingCapacity: false)
    }

    /// Symbol for background processes (daemons, CLI tools, agents), drawn
    /// faint so that real apps stand out. Template image: tint it.
    static let backgroundProcessSymbol: NSImage = {
        let image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: String(localized: "Tiến trình nền"))?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) ?? NSImage()
        image.isTemplate = true
        return image
    }()

    /// The app's icon at `size` points, or nil for processes that are not
    /// part of an .app.
    static func icon(for process: ProcessMemoryInfo, size: CGFloat) -> NSImage? {
        guard let path = process.appBundlePath else { return nil }
        return icon(forPath: path, size: size)
    }

    /// The icon of the file or .app at `path`, drawn at one of two canonical
    /// sizes (`24 pt` for tables/lists/menu bar, `44 pt` for the inspector) so
    /// each app is rasterized at most once per size class instead of 5–6 times.
    static func icon(forPath path: String, size: CGFloat) -> NSImage? {
        let bucket: CGFloat = size > 28 ? 44 : 24
        let key = bucket > 28 ? "L|\(path)" : "S|\(path)"
        if let cached = cache[key] { return cached }
        // Bound strictly so days of uptime never accumulate stale app icons.
        if cache.count >= 96 { cache.removeAll(keepingCapacity: false) }
        // autoreleasepool immediately drops the 1024×1024 ICNS NSImage (~4 MB)
        // returned by NSWorkspace instead of keeping it until the runloop drains.
        let image: NSImage = autoreleasepool {
            render(NSWorkspace.shared.icon(forFile: path), points: bucket)
        }
        cache[key] = image
        return image
    }

    /// Rasterize `source` at the active display scale only (not both 1× and 2×)
    /// so the full-size original can be released immediately.
    private static func render(_ source: NSImage, points: CGFloat) -> NSImage {
        let size = NSSize(width: points, height: points)
        let image = NSImage(size: size)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return source }
        let scale = max(1.0, min(2.0, (NSScreen.main?.backingScaleFactor ?? 2.0).rounded()))
        let pixels = Int((points * scale).rounded())
        guard pixels > 0,
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return source }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                    from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let bitmap = context.makeImage() else { return source }
        let rep = NSBitmapImageRep(cgImage: bitmap)
        rep.size = size
        image.addRepresentation(rep)
        return image
    }
}

struct AppIconView: View {
    let process: ProcessMemoryInfo
    var size: CGFloat = 20

    var body: some View {
        if let icon = AppIconCache.icon(for: process, size: size) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else if size >= 28 {
            // Big placeholder: a neutral tile, same footprint as an app icon.
            Image(systemName: "gearshape.fill")
                .font(.system(size: size * 0.46))
                .foregroundStyle(.secondary)
                .frame(width: size * 0.84, height: size * 0.84)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
                .frame(width: size, height: size)
        } else {
            Image(systemName: "gearshape")
                .font(.system(size: size * 0.66))
                .foregroundStyle(.tertiary)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - Formatting Helpers

enum DisplayFormat {
    /// "23/12" (Vietnamese) or "12/23" (English).
    static func dayAndMonth(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.day, .month], from: date)
        let day = comps.day ?? 0, month = comps.month ?? 0
        return AppLanguage.isVietnamese ? "\(day)/\(month)" : "\(month)/\(day)"
    }

    /// "14:05:09" (Vietnamese) or "2:05:09 PM" (English) without allocating ICU formatters.
    static func time(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let h = comps.hour ?? 0
        let m = comps.minute ?? 0
        let s = comps.second ?? 0
        let mm = m < 10 ? "0\(m)" : "\(m)"
        let ss = s < 10 ? "0\(s)" : "\(s)"
        if AppLanguage.isVietnamese {
            let hh = h < 10 ? "0\(h)" : "\(h)"
            return "\(hh):\(mm):\(ss)"
        } else {
            let suffix = h >= 12 ? "PM" : "AM"
            let h12 = h % 12 == 0 ? 12 : h % 12
            return "\(h12):\(mm):\(ss) \(suffix)"
        }
    }
}

// MARK: - Empty / Placeholder State

/// Empty state that fills the space it is given and centres itself, for
/// cards stretched to match a taller neighbour.
struct CenteredEmptyState: View {
    let systemImage: String
    let title: String
    var message: String? = nil
    var tint: Color = .secondary

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 30))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
                .padding(.bottom, 2)
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
            if let message {
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 340)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct InlineEmptyState: View {
    let systemImage: String
    let title: String
    var message: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.medium))
                if let message {
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 6)
    }
}
