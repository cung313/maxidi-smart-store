import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/screens/warehouse_order_details.dart';

void main() {
  for (final automation in ['migration-required', 'active', 'missing']) {
    testWidgets(
      'order details show migration warning only when required: $automation',
      (tester) async {
        final api = Dio();
        addTearDown(api.close);
        api.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  data: {
                    'po_code': 'PO-1',
                    'status': 'IN_TRANSIT',
                    'items': <dynamic>[],
                  },
                  headers: Headers.fromMap({
                    if (automation != 'missing')
                      'x-maxidi-delivery-automation': [automation],
                  }),
                  statusCode: 200,
                ),
              );
            },
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () =>
                      showWarehouseOrderDetails(context, api, '/orders/1'),
                  child: const Text('Mở đơn'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Mở đơn'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Tự cập nhật trạng thái giao hàng chưa khả dụng'),
          automation != 'active' ? findsOneWidget : findsNothing,
        );
        expect(find.text('Đơn PO-1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
