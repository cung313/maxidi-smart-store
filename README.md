# maxidi-smart-store

## Báo cáo kệ cuối ca

Áp dụng thủ công `database/migrations/20261224_shift_shelf_vision.sql` sau
các migration hiện có; migration tạo ba cấu hình không có ảnh cho cửa hàng
`2101` nếu cửa hàng tồn tại. Cấu hình `GEMINI_API_KEY` và tùy chọn
`GEMINI_MODEL` (mặc định `gemini-2.5-flash`) trên backend; `CV_SERVICE_URL`
vẫn phục vụ tab YOLO. Ảnh JPEG/PNG/WebP tối đa 4 MB được gửi tới Gemini khi
quản lý chọn phân tích; cấu hình quyền và chính sách dữ liệu phù hợp trước khi dùng.

Báo cáo hết hạn sau 7 ngày và không còn truy cập được. Việc xóa vật lý chỉ
diễn ra khi endpoint danh sách, tải báo cáo, xem ảnh hoặc phân tích báo cáo
được gọi; nếu không có request, ảnh hết hạn vẫn còn trong database cho đến
lần gọi kế tiếp. Cơ chế này không bảo đảm xóa vật lý đúng thời điểm 7 ngày.

## eBT điều chuyển và két tiền

Áp dụng `database/migrations/20261223_ebt_transfer_cash_register.sql` sau các
migration `20261221_full_pos_map_weekly_sales.sql`,
`20261221_codes_accounts_barcodes.sql`,
`20261222_inventory_seed_and_erp_logic.sql` và
`20261222_sto_staff_hours_erp.sql` (theo thứ tự này). Sao lưu và kiểm tra
`NOTICE` trước khi áp dụng trên cơ sở dữ liệu vận hành. Migration dừng khi
trùng mã cửa hàng hoặc tài khoản, và bỏ qua ngày đã có dữ liệu tài chính
thay vì ghi đè. Phiếu mẫu chỉ được tạo khi có đủ hai cửa hàng và 10 PLU.

Cửa hàng gửi quản lý nháp; cửa hàng nhận chỉ xem và dùng **Add** để ghi sổ
tồn kho. Két eBT độc lập với kết ca POS. Khi tồn tại dữ liệu POS cùng ngày,
báo cáo ưu tiên nguồn giao dịch để tránh cộng trùng; cần đối chiếu cảnh báo
trên màn hình két. Các chỉ tiêu chưa có dữ liệu hiển thị `—`.

## Giao hàng dự kiến và lọc điều chuyển

Sau các migration trên, áp dụng thủ công
`database/migrations/20261224_order_delivery_and_transfer_filters.sql`; không
tự chạy migration trên cơ sở dữ liệu vận hành. Backend có thể triển khai trước:
khi schema chưa sẵn sàng, danh sách và kiểm nhận cũ vẫn hoạt động, giao diện
cảnh báo và API trả header `X-Maxidi-Delivery-Automation: migration-required`.
Lọc API theo `DELIVERED` trả `503 MIGRATION_REQUIRED` trong giai đoạn này.
Sau migration, tự chuyển trạng thái được bật khi truy vấn tiếp theo, không cần
khởi động lại. Đơn `DELIVERED` cũ chưa có `received_at` phải được đối soát
thủ công trước migration; trong lúc chưa đối soát, API chặn kiểm nhận đơn đó
để tránh cộng tồn hai lần. Sao lưu trước khi thực hiện. Migration kiểm tra ràng buộc trạng thái và sẽ dừng
nếu có trạng thái cũ không nằm trong danh sách được hỗ trợ; cần đối chiếu dữ
liệu thay vì tự xóa hoặc sửa trạng thái.

Đơn quá ngày giao dự kiến theo giờ Việt Nam được chuyển sang `DELIVERED` khi
truy vấn danh sách hoặc chi tiết đơn. Đây không phải xác nhận đã nhận hàng:
đơn vẫn được tính vào hàng đang về và MS vẫn phải kiểm nhận để cập nhật tồn.
Nếu một đơn chưa có `received_at` nhưng đã có số lượng thực nhận, hệ thống từ
chối kiểm nhận lại để tránh cộng tồn hai lần; cần đối chiếu dữ liệu cũ.
Danh sách điều chuyển lọc theo ngày hạch toán, hoặc ngày tạo theo giờ Việt Nam
khi phiếu cũ không có ngày hạch toán.