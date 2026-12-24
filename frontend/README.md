# MAXIDI Smart Store — Flutter frontend

Ứng dụng Flutter đa nền tảng cho Web, Android và Desktop (Windows, macOS,
Linux). UI dùng Material 3, Riverpod, Dio và GoRouter; các route API được đối
chiếu từ `backend/src/` của commit backend Step 3
(`3e1a9932e666861ee445ae88b79d101e68583691`).

## Chạy ứng dụng

```shell
flutter pub get
flutter run --dart-define=API_BASE_URL=http://localhost:3000
```

Web build có thể dùng `flutter build web
--dart-define=API_BASE_URL=https://your-api.example`. Khi kiểm thử VietQR, cấu
hình tài khoản nhận tiền bằng `VIETQR_BANK_ID`, `VIETQR_ACCOUNT_NO` và tùy chọn
`VIETQR_ACCOUNT_NAME` thông qua `--dart-define`; QR được tạo cục bộ và ứng dụng
không chứa tài khoản ngân hàng mặc định.

Tài khoản demo backend: `admin` hoặc `ms001`, mật khẩu `123456`.

## Tích hợp backend

- Đăng nhập/refresh/OTP dùng `/api/auth/*`; JWT được lưu cục bộ và tự refresh
  một lần sau HTTP 401.
- MS dùng đúng route `/api/ms/*` cho POS, tồn kệ, forecast, đơn kho, nhận hàng
  và shelf audit. Barcode cân EAN-13 được giải mã theo cùng quy tắc checksum,
  PLU và trọng lượng của backend.
- Admin dùng `/api/admin/*` cho doanh thu, cửa hàng, tài khoản MS, sản phẩm,
  Dispo và báo cáo thiếu.
- MS dùng màn `/shelf-audit` để gửi ảnh multipart đến dịch vụ YOLO được cấu hình
  bằng `CV_SERVICE_URL` ở backend. API trả ảnh đã đánh dấu, phát hiện theo PLU,
  dự báo nhập hàng và các mặt hàng tồn thấp; đơn tạo từ gợi ý vẫn ở trạng thái
  `PENDING` để Admin duyệt. Admin có thể xem trước và chọn cửa hàng, nhưng không
  thể tạo đơn.
- Tab **Báo cáo cuối ca (Gemini Vision)** dùng `GEMINI_API_KEY` trên backend;
  POS có mục chụp và gửi ảnh riêng. MS/Admin thiết lập ảnh mẫu, định mức và
  xem lại gợi ý trước khi tạo đơn. Tab YOLO tiếp tục dùng `CV_SERVICE_URL`.
  Báo cáo hết hạn được dọn khi có request báo cáo tiếp theo, không phải lịch
  chạy nền; nếu không có request, ảnh hết hạn vẫn còn trong cơ sở dữ liệu.
- Camera barcode hoạt động trên Web/Android/iOS. Windows/Linux không có camera
  scanner từ plugin hiện tại; chọn ảnh kiểm kê được bật trên Web, Android, iOS
  và macOS.

`/audit` tiếp tục ghi nhận số lượng do nhân viên xác nhận; `/shelf-audit` là luồng
phân tích ảnh AI riêng. Backend cũng chưa có route upload ảnh nhận hàng dạng file;
phiếu nhận chỉ gửi URL ảnh nếu cửa hàng đã có URL.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
