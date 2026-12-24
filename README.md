# maxidi-smart-store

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