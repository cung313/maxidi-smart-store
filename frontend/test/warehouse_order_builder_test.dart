import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/screens/ms_screens.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('sends two draft products in a single warehouse order', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiClient();
    addTearDown(api.dispose);
    final orders = <dynamic>[];
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          dynamic data = <dynamic>[];
          if (options.path == '/api/ms/products') {
            data = [
              {'id': 'p1', 'plu': '111', 'name': 'Sữa', 'uom': 'thùng'},
              {'id': 'p2', 'plu': '222', 'name': 'Bánh', 'uom': 'thùng'},
            ];
          } else if (options.path == '/api/ms/warehouse-orders' &&
              options.method == 'POST') {
            orders.add(options.data);
            data = {'po_code': 'PO-1'};
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              data: data,
              statusCode: 200,
            ),
          );
        },
      ),
    );
    final auth = AuthController(api)..user = {'role': 'MS', 'store_id': 's1'};
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          authControllerProvider.overrideWith((ref) => auth),
        ],
        child: const MaterialApp(home: Scaffold(body: InboundScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tạo đơn đặt hàng mới'));
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.hintText == 'Tìm tên sản phẩm / mã PLU',
    );
    for (final (code, qty) in [('111', '2'), ('222', '3')]) {
      await tester.enterText(search, code);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Đơn vị'))
            .readOnly,
        isTrue,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Số thùng').first,
        qty,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Gửi đơn về kho'));
    await tester.pumpAndSettle();
    expect(orders, hasLength(1));
    expect(orders.single['items'], [
      {'product_id': 'p1', 'ordered_uom_qty': 2},
      {'product_id': 'p2', 'ordered_uom_qty': 3},
    ]);
  });
}
