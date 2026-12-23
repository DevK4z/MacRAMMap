//
//  GPUMemoryCard.swift
//  MacRAMMap
//
//  "Bộ nhớ GPU (Unified)" on Tổng quan and Áp lực bộ nhớ. Shows nothing on a
//  Mac whose graphics driver does not report its memory.
//

import SwiftUI

struct GPUMemoryCard: View {
    let viewModel: MemoryMonitorViewModel

    var body: some View {
        if let gpu = viewModel.gpuMemory {
            let total = viewModel.totalPhysicalMemory
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: String(localized: "Bộ nhớ GPU (Unified)"),
                    subtitle: String(localized: "GPU dùng chung RAM với CPU: phần này đã nằm trong RAM đang dùng, không cộng thêm"),
                    systemImage: "display",
                    tint: MemoryColors.gpu
                ) {
                    if let percent = gpu.utilizationPercent {
                        Text(verbatim: String(localized: "GPU đang chạy \(percent)%"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: ByteFormatter.format(gpu.inUseBytes))
                        .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(verbatim: String(localized: "đang dùng · đã cấp phát \(ByteFormatter.format(gpu.allocatedBytes))"))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: "\(ByteFormatter.formatPercent(part: gpu.inUseBytes, whole: total)) RAM")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(MemoryColors.gpu.opacity(0.3)).frame(width: width(gpu.allocatedBytes, total, geo.size.width))
                        Capsule().fill(MemoryColors.gpu).frame(width: width(gpu.inUseBytes, total, geo.size.width))
                    }
                }
                .frame(height: 8)
                .accessibilityHidden(true)
            }
            .card()
            .help("Bộ nhớ driver đồ hoạ đã cấp cho cửa sổ, ảnh, video, trò chơi và mô hình AI chạy trên GPU. Đã cấp phát gồm cả phần giữ sẵn để dùng lại.")
        }
    }

    private func width(_ bytes: UInt64, _ total: UInt64, _ full: CGFloat) -> CGFloat {
        full * CGFloat(min(1, Double(bytes) / Double(max(total, 1))))
    }
}
