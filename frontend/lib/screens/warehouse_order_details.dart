import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../core/format.dart';
import '../core/detail_dialog.dart';

bool deliveryMigrationRequired(Response<dynamic> response) =>
    response.headers.value('x-maxidi-delivery-automation') != 'active';

class WarehouseOrderListResult {
  const WarehouseOrderListResult(this.orders, this.migrationRequired);
  final List<Json> orders;
  final bool migrationRequired;
}

class WarehouseDeliveryWarning extends StatelessWidget {
  const WarehouseDeliveryWarning({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    color: const Color(0xfffef3c7),
    child: const Text(
      'Tự cập nhật trạng thái giao hàng chưa khả dụng. Quản trị viên cần áp dụng migration 20261224_order_delivery_and_transfer_filters.sql. Kiểm nhận vẫn hoạt động bình thường.',
      style: TextStyle(color: Color(0xff92400e), fontWeight: FontWeight.w600),
    ),
  );
}

Future<void> showWarehouseOrderDetails(
  BuildContext context,
  Dio api,
  String endpoint,
) async {
  try {
    final response = await api.get<Map<String, dynamic>>(endpoint);
    final order = asJson(response.data);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => DetailDialog(
        title: 'Đơn ${textOf(order, 'po_code')}',
        status: textOf(order, 'status'),
        statusLabel: warehouseStatusVn(textOf(order, 'status')),
        metadata: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (deliveryMigrationRequired(response))
              const WarehouseDeliveryWarning(),
            Text(
              '${textOf(order, 'store_code')} · ${textOf(order, 'store_name')}',
            ),
            Text('Ngày đặt: ${formatDateVn(textOf(order, 'order_date'))}'),
            Text(
              'Giao dự kiến: ${formatDateVn(textOf(order, 'expected_delivery_date'))}',
            ),
            if (textOf(order, 'status') == 'DELIVERED' &&
                order['received_at'] == null)
              const Text('Đã giao theo dự kiến · Chưa kiểm nhận'),
            if (textOf(order, 'note').isNotEmpty) Text(textOf(order, 'note')),
          ],
        ),
        children: [
          for (final item in asJsonList(order['items']))
            ListTile(
              dense: true,
              title: Text(
                '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
              ),
              subtitle: Text(
                'Dự kiến ${numberOf(item, 'expected_retail_qty')} đơn vị bán',
              ),
              trailing: Text(
                '${numberOf(item, 'ordered_uom_qty')} ${textOf(item, 'uom')}',
                textAlign: TextAlign.right,
              ),
            ),
        ],
      ),
    );
  } on DioException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(apiError(error))));
    }
  }
}
