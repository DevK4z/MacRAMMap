# MacRAMMap

Ứng dụng theo dõi RAM cho macOS 14 trở lên, viết bằng SwiftUI/AppKit (Swift 6).

## Tính năng

- Tổng quan bộ nhớ: RAM đang dùng, bộ nhớ đệm, đã nén, swap, áp lực bộ nhớ.
- Danh sách ứng dụng/tiến trình theo RAM và CPU, biểu đồ RAM theo thời gian cho từng ứng dụng.
- Phát hiện ứng dụng có RAM tăng liên tục (nghi rò rỉ) và ứng dụng ngốn CPU.
- Gợi ý thoát ứng dụng không dùng, nút "Thoát tất cả", khởi động lại ứng dụng.
- Thông báo có nút Khởi động lại/Thoát; báo khi một ứng dụng dùng quá ngưỡng RAM.
- Biểu tượng trên thanh menu với nhiều kiểu hiển thị (% RAM, GB, RAM + CPU).

## Build

```sh
./build.sh
```

Kết quả nằm ở `build/MacRAMMap.app`. Cần Xcode Command Line Tools (swiftc, Swift 6).
