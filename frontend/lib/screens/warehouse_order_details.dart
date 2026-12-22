import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../core/format.dart';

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
      builder: (context) => AlertDialog(
        title: Text('Đơn ${textOf(order, 'po_code')}'),
        content: SizedBox(
          width: 650,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ngày đặt: ${formatDateVn(textOf(order, 'order_date'))}'),
                Text(
                  'Giao dự kiến: ${formatDateVn(textOf(order, 'expected_delivery_date'))}',
                ),
                const Divider(),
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
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Đóng'),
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
