# MacRAMMap

Ứng dụng theo dõi RAM cho macOS 14 trở lên, viết bằng SwiftUI/AppKit (Swift 6) kết hợp lõi thu thập & phân tích hiệu năng cao bằng **Rust** (`rust/macrammap_core`). Giao diện tiếng Việt và tiếng Anh.

*A RAM monitor for macOS 14+, built with SwiftUI/AppKit (Swift 6) and a native Rust telemetry core, in Vietnamese and English.*

## Tính năng

**Theo dõi**
- Tổng quan bộ nhớ: RAM đang dùng, bộ nhớ đệm, đã nén, swap, áp lực bộ nhớ.
- Danh sách ứng dụng / tiến trình theo RAM và CPU; thẻ **Tiến trình con** liệt kê từng tiến trình của một ứng dụng, có nút thoát riêng.
- Biểu đồ RAM theo thời gian cho từng ứng dụng; lịch sử cả máy **1 giờ / 6 giờ / 24 giờ** ở màn hình Hiệu năng.

**Gợi ý & cảnh báo**
- Phát hiện ứng dụng có RAM tăng liên tục (nghi rò rỉ) và ứng dụng ngốn CPU.
- Gợi ý thoát ứng dụng không dùng, nút **Thoát tất cả**, **Khởi động lại** ứng dụng.
- Thông báo có nút Khởi động lại / Thoát; báo khi một ứng dụng dùng quá ngưỡng RAM.
- **Danh sách bỏ qua**: ứng dụng trong danh sách không bị gợi ý thoát hay cảnh báo.

**Snapshot**
- Lưu bộ nhớ lúc này thành tệp `.macrammap` (⌘S), mở lại để **so sánh** với hiện tại hoặc với snapshot khác (⌘O): chênh lệch tổng và theo từng ứng dụng.
- Xuất danh sách tiến trình ra **CSV**.

**Thanh menu**
- Biểu tượng với nhiều kiểu hiển thị (% RAM, GB đã dùng, RAM còn trống, RAM + CPU).
- Nút **Dọn RAM nhanh**; tuỳ chọn **ẩn khỏi Dock** khi đóng cửa sổ chính.

## Cài đặt

Tải bản mới nhất ở [Releases](../../releases). Ứng dụng chưa được Apple notarize: lần đầu mở, chuột phải → **Mở**, hoặc chạy
`xattr -dr com.apple.quarantine /Applications/MacRAMMap.app`.

## Build

Cần Xcode (Swift 6) và Rust (`cargo`, thêm `x86_64-apple-darwin` nếu build `--universal`).

```sh
./build.sh               # kiến trúc của máy này (tự build Rust core + Swift app)
./build.sh --universal   # Apple silicon + Intel (arm64 + x86_64)
```

Kết quả: `build/MacRAMMap.app`.

## Kiểm thử

```sh
cargo test --manifest-path rust/macrammap_core/Cargo.toml
./rust/build.sh && swift test
```

`rust/macrammap_core` không dùng dependency ngoài (zero external crates), chịu trách nhiệm thu thập tiến trình song song kèm cache metadata theo `(pid, start_time)`, cache UID, tính % CPU, tổng hợp/chia bin lịch sử, phát hiện rò rỉ và xuất CSV. `Package.swift` biên dịch phần logic Swift không phụ thuộc giao diện liên kết với `libmacrammap_core.a`. GitHub Actions (`.github/workflows/build.yml`) chạy cả Rust test, Swift test và build bản universal ở mỗi lần push.

## Ngôn ngữ

Chuỗi giao diện viết bằng tiếng Việt trong mã nguồn và được dịch trong `MacRAMMap/Resources/Localizable.xcstrings`. macOS chọn ngôn ngữ theo hệ thống; có thể chọn riêng trong Cài đặt → Ngôn ngữ.

Sau khi thêm hoặc sửa chuỗi giao diện:

```sh
./tools/update_strings.sh   # thêm chuỗi mới vào catalog, liệt kê chuỗi còn thiếu tiếng Anh
```

rồi điền bản dịch tiếng Anh (mở catalog bằng Xcode hoặc sửa JSON).

## Giấy phép

[MIT](LICENSE)
