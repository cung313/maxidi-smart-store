import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/screens/store_operations_screens.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('builds a multi-line write-off and submits one document', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1400, 1200);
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
          if (options.path.contains('/inventory')) {
            data = <dynamic>[
              {
                'product_id': 'p1',
                'plu': '111',
                'name': 'Sữa',
                'uom': 'hộp',
                'current_qty': 10,
              },
              {
                'product_id': 'p2',
                'plu': '222',
                'name': 'Bánh',
                'uom': 'gói',
                'current_qty': 10,
              },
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
        child: const MaterialApp(home: Scaffold(body: GoodsIssueScreen())),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.hintText == 'Tìm PLU, tên hoặc barcode',
    );
    final quantity = find.widgetWithText(TextField, 'Số lượng hủy');

    for (final (query, amount) in [('111', '2'), ('222', '3')]) {
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.widgetWithText(TextField, 'Đơn vị'))
            .readOnly,
        isTrue,
      );
      await tester.enterText(quantity, amount);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('Ghi nhận Write Off'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single['items'], [
      {'plu': '111', 'qty': 2.0},
      {'plu': '222', 'qty': 3.0},
    ]);
  });
}
