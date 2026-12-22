import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/screens/inventory_checks_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('monthly draft survives tab changes and saves one document', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiClient();
    addTearDown(api.dispose);
    final requests = <dynamic>[];
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          dynamic data = <dynamic>[];
          if (options.path.endsWith('/products')) {
            data = [
              {'plu': '111', 'name': 'Sữa', 'uom': 'hộp', 'book_qty': 10},
              {'plu': '222', 'name': 'Bánh', 'uom': 'gói', 'book_qty': 4},
            ];
          } else if (options.method == 'POST') {
            requests.add(options.data);
            data = <String, dynamic>{};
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
        child: const MaterialApp(home: Scaffold(body: InventoryChecksScreen())),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.hintText == 'Tìm tên sản phẩm / mã PLU',
    );
    for (final (code, qty) in [('111', '8'), ('222', '5')]) {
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
        find.widgetWithText(TextField, 'SL thực đếm'),
        qty,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    expect(find.text('Danh sách tạm (2)'), findsOneWidget);
    await tester.tap(find.text('Kiểm kê đơn hàng nhập (STO)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kiểm kê quầy kệ hàng tháng'));
    await tester.pumpAndSettle();
    expect(find.text('Danh sách tạm (2)'), findsOneWidget);
    await tester.ensureVisible(find.text('Lưu biên bản kiểm kê tháng'));
    await tester.tap(find.text('Lưu biên bản kiểm kê tháng'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single['items'], [
      {'plu': '111', 'actual_qty': 8.0},
      {'plu': '222', 'actual_qty': 5.0},
    ]);
  });
}
