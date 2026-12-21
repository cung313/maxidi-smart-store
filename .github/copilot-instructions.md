# MAXIDI Smart Store & POS

- Hệ thống có quyền ADMIN, MS và POS; MS/POS là tài khoản theo cửa hàng. Không có nhà cung cấp.
- Đặt hàng từ Kho tổng theo Dispo. `lead_time_days` mặc định là 2; Dispo 19 là 4 ngày.
- Backend: Node.js + TypeScript + Express + `pg`, kết nối Neon PostgreSQL.
- Khi bán hàng hoặc nhận hàng, luôn dùng `BEGIN`/`COMMIT`/`ROLLBACK` và `SELECT ... FOR UPDATE`.
- Frontend: Flutter Web + Android, dùng `flutter_riverpod`, `dio` và `go_router`.
- Tiết kiệm tài nguyên: chỉ đọc file của module liên quan, không quét toàn repo.
- Sau khi sửa backend, chạy `npx tsc --noEmit` trong thư mục `backend/`; sau khi sửa frontend, chạy `flutter analyze` trong thư mục `frontend/`.
