# MacRAMMap

Ứng dụng theo dõi RAM cho macOS 14 trở lên, viết bằng SwiftUI/AppKit (Swift 6) kết hợp lõi thu thập & phân tích hiệu năng cao bằng **Rust** (`rust/macrammap_core`). Giao diện tiếng Việt và tiếng Anh.

*A RAM monitor for macOS 14+, built with SwiftUI/AppKit (Swift 6) and a native Rust telemetry core, in Vietnamese and English.*

## Tính năng

**Theo dõi**
- Tổng quan bộ nhớ: RAM đang dùng, bộ nhớ đệm, đã nén, swap, áp lực bộ nhớ.
- Danh sách ứng dụng / tiến trình theo RAM và CPU; thẻ **Tiến trình con** liệt kê từng tiến trình của một ứng dụng, có nút thoát riêng.
- Biểu đồ RAM theo thời gian cho từng ứng dụng; lịch sử cả máy **1 giờ / 6 giờ / 24 giờ / 7 ngày** ở màn hình Hiệu năng.
- **Bộ nhớ GPU (Unified)** trên Mac chip Apple: đang dùng và đã cấp phát.
- Chi tiết từng tiến trình, chỉ đọc khi bạn chọn: lệnh khởi chạy đầy đủ, cây tiến trình cha–con, cổng TCP/UDP đang lắng nghe, **bản đồ vùng nhớ (VM Map)**. macOS chỉ cho xem bản đồ của chính MacRAMMap và chương trình có quyền `get-task-allow`.

**Gợi ý & cảnh báo**
- Phát hiện ứng dụng có RAM tăng liên tục (nghi rò rỉ) và ứng dụng ngốn CPU.
- Gợi ý thoát ứng dụng không dùng, nút **Thoát N ứng dụng**, **Khởi động lại** ứng dụng.
- Thông báo có nút Khởi động lại / Thoát; báo khi một ứng dụng dùng quá ngưỡng RAM: ngưỡng chung hoặc **ngưỡng riêng cho từng ứng dụng** (chuột phải vào ứng dụng, hoặc trong Cài đặt).
- **Thoát ứng dụng nền**: xem danh sách ứng dụng đang mở mà bạn không dùng, rồi thoát tất cả trong một lần bấm.
- **Danh sách bỏ qua**: ứng dụng trong danh sách không bị gợi ý thoát hay cảnh báo.

**Dọn RAM**
- Dọn bộ nhớ đệm từ thanh công cụ, bảng trên thanh menu hoặc phím tắt.
- **Không phải nhập mật khẩu mỗi lần**: lần dọn đầu tiên, MacRAMMap hỏi bạn có muốn cho phép không; nếu có, nhập mật khẩu một lần. Bật hoặc tắt trong Cài đặt → Nâng cao.

**Snapshot**
- Lưu bộ nhớ lúc này thành tệp `.macrammap` (⌘S), mở lại để **so sánh** với hiện tại hoặc với snapshot khác (⌘O): chênh lệch tổng và theo từng ứng dụng.
- Xuất danh sách tiến trình ra **CSV**.

**Thanh menu**
- Biểu tượng với nhiều kiểu hiển thị (% RAM, GB đã dùng, RAM còn trống, RAM + CPU, chấm màu, thanh mini), kèm swap nếu muốn.
- **Ô tìm kiếm** để thoát hoặc khởi động lại ngay một ứng dụng, không cần mở cửa sổ chính.
- **Phím tắt toàn cục** (mặc định `⌥⌘M`, tắt sẵn; bật trong Cài đặt) để mở bảng, mở cửa sổ hoặc dọn RAM.
- Nút **Dọn RAM nhanh**; tuỳ chọn **ẩn khỏi Dock** khi đóng cửa sổ chính.

## Cài đặt

Tải bản mới nhất ở [Releases](../../releases), hoặc cài bằng Homebrew (kèm luôn lệnh `macrammap`):

```sh
brew tap DevK4z/macrammap https://github.com/DevK4z/MacRAMMap
brew install --cask macrammap
```

Ứng dụng chưa được Apple notarize: lần đầu mở, chuột phải → **Mở**, hoặc chạy
`xattr -dr com.apple.quarantine /Applications/MacRAMMap.app`.

**Cập nhật:** Cài đặt → Cập nhật → *Kiểm tra cập nhật…*, hoặc bật kiểm tra tự động (tắt sẵn, tối đa một lần mỗi 24 giờ). Ứng dụng chỉ hỏi GitHub bản phát hành mới nhất, không gửi dữ liệu về máy của bạn và không tự cài đặt.

## Dọn RAM không cần mật khẩu

macOS chỉ cho root xoá bộ nhớ đệm tệp (`purge`) và báo ứng dụng nhả bộ nhớ đệm (`memory_pressure -S`). Khi bạn cho phép, MacRAMMap ghi một quy tắc cho `sudo` vào `/etc/sudoers.d/macrammap-<uid>`: tài khoản của bạn, tức là mọi chương trình chạy trong đó, chạy được đúng các lệnh ấy với tham số cố định mà không cần mật khẩu, và xoá được chính quy tắc này. `/etc/sudoers` không bị sửa.

Tắt công tắc trong Cài đặt → Nâng cao là xoá quy tắc. Nếu đã gỡ ứng dụng, xoá bằng tay:
`sudo rm -f /etc/sudoers.d/macrammap-$(id -u)` (`brew uninstall --zap macrammap` cũng xoá).

## Dòng lệnh

Lệnh `macrammap` dùng chung lõi Rust với ứng dụng. Nó có sẵn trong ứng dụng, ở `MacRAMMap.app/Contents/Helpers/macrammap`, và được tải riêng ở Releases (`macrammap-cli-…-universal.zip`).

```sh
macrammap status                    # tóm tắt RAM, swap, áp lực, GPU, CPU (--json cho script)
macrammap top --limit 15 --group    # ứng dụng dùng nhiều RAM nhất
macrammap watch --interval 2        # theo dõi liên tục, Ctrl+C để dừng
macrammap csv > procs.csv           # mọi tiến trình
```

Thêm `--lang vi` hoặc `--lang en` để chọn ngôn ngữ. Nếu không cài bằng Homebrew, tạo lối tắt:
`sudo ln -s /Applications/MacRAMMap.app/Contents/Helpers/macrammap /usr/local/bin/macrammap`

## Build

Cần Xcode (Swift 6) và Rust (`cargo`, thêm `x86_64-apple-darwin` nếu build `--universal`).

```sh
./build.sh               # kiến trúc của máy này (tự build Rust core + Swift app)
./build.sh --universal   # Apple silicon + Intel (arm64 + x86_64)
```

Kết quả: `build/MacRAMMap.app`. Chỉ build lệnh `macrammap`: `./rust/build.sh --cli` → `rust/target/macrammap/macrammap`.

## Kiểm thử

```sh
cargo test --manifest-path rust/macrammap_core/Cargo.toml
./rust/build.sh && swift test
```

`rust/macrammap_core` không dùng dependency ngoài (zero external crates), chịu trách nhiệm thu thập tiến trình song song kèm cache metadata theo `(pid, start_time)`, cache UID, tính % CPU, tổng hợp/chia bin lịch sử, phát hiện rò rỉ và xuất CSV. `Package.swift` biên dịch phần logic Swift không phụ thuộc giao diện liên kết với `libmacrammap_core.a`. GitHub Actions (`.github/workflows/build.yml`) chạy cả Rust test, Swift test và build bản universal ở mỗi lần push; build có cảnh báo là hỏng.

## Phát hành

1. Đặt cùng một số phiên bản trong `MacRAMMap/Info.plist` (tăng cả `CFBundleVersion`) và `rust/macrammap_core/Cargo.toml`.
2. Viết ghi chú vào `release-notes/<phiên bản>.md`: đây cũng là nội dung người dùng đọc khi ứng dụng báo có bản mới.
3. Commit, push, đợi *Build & Test* xanh, rồi tạo tag:

   ```sh
   git tag -a v1.3.0 -m "MacRAMMap 1.3.0"
   git push origin v1.3.0
   ```

   `.github/workflows/release.yml` chạy test, build universal, đóng gói `.dmg`, `.zip`, lệnh `macrammap`, `SHA256SUMS.txt` và đăng lên GitHub Releases.
4. Khi bản phát hành đã đăng, ghi checksum vào cask rồi commit:

   ```sh
   ./tools/update_cask.sh 1.3.0
   ```

Đóng gói thử trên máy: `./build.sh --universal && ./tools/package.sh` → `build/release/`.

## Ngôn ngữ

Chuỗi giao diện viết bằng tiếng Việt trong mã nguồn và được dịch trong `MacRAMMap/Resources/Localizable.xcstrings`. macOS chọn ngôn ngữ theo hệ thống; có thể chọn riêng trong Cài đặt → Ngôn ngữ.

Sau khi thêm hoặc sửa chuỗi giao diện:

```sh
./tools/update_strings.sh   # thêm chuỗi mới vào catalog, liệt kê chuỗi còn thiếu tiếng Anh
```

rồi điền bản dịch tiếng Anh (mở catalog bằng Xcode hoặc sửa JSON).

## Giấy phép

[MIT](LICENSE)
