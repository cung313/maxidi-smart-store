import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/core/detail_dialog.dart';
import 'package:maxidi_frontend/screens/cash_register_screen.dart';
import 'package:maxidi_frontend/screens/transfer_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('incoming draft is visible but has no edit or delete action', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = ApiClient();
    final requests = <Map<String, dynamic>>[];
    addTearDown(api.dispose);
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/api/transfers') {
            requests.add(Map<String, dynamic>.from(options.queryParameters));
          }
          final data = options.path.contains('/transfers')
              ? [
                  {
                    'id': 'draft',
                    'doc_no': '00352194',
                    'status': 'DRAFT',
                    'from_store_id': 'sender',
                    'to_store_id': 'receiver',
                    'from_store_code': '2101',
                    'to_store_code': '2117',
                    'total_amount': 100,
                    'items': <dynamic>[],
                  },
                ]
              : <dynamic>[];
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
    final auth = AuthController(api)
      ..user = {'role': 'MS', 'store_id': 'receiver'};
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          authControllerProvider.overrideWith((ref) => auth),
        ],
        child: const MaterialApp(home: Scaffold(body: TransferScreen())),
      ),
    );
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Tìm phiếu, cửa hàng, hàng hóa',
    );
    await tester.enterText(search, '150101');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(requests.last['q'], '150101');
    await tester.tap(find.text('7 ngày'));
    await tester.pumpAndSettle();
    expect(requests.last['from_date'], isNotNull);
    expect(requests.last['to_date'], isNotNull);
    await tester.tap(find.text('Xóa lọc'));
    await tester.pumpAndSettle();
    expect(requests.last.containsKey('q'), isFalse);
    await tester.tap(find.text('00352194'));
    await tester.pumpAndSettle();
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Update Draft'), findsNothing);
    expect(find.text('Hủy phiếu'), findsNothing);
    await tester.tap(find.text('Tạo phiếu'));
    await tester.pumpAndSettle();
    expect(find.text('Save As Draft'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('detail dialog stays readable on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const DetailDialog(
                  title: 'Biên bản kiểm kê tháng',
                  status: 'POSTED',
                  metadata: Text('Cửa hàng 2101'),
                  children: [
                    ListTile(
                      title: Text('Sản phẩm'),
                      trailing: StatusBadge('SHORTAGE', label: 'Lệch: -2'),
                    ),
                  ],
                ),
              ),
              child: const Text('Mở'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Mở'));
    await tester.pumpAndSettle();
    expect(find.text('Cửa hàng 2101'), findsOneWidget);
    expect(find.text('Lệch: -2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'cash drawer derives net receipt and total without inventing ending cash',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = ApiClient();
      addTearDown(api.dispose);
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                data: <dynamic>[],
                statusCode: 200,
              ),
            );
          },
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: const MaterialApp(
            home: Scaffold(body: DailyCashRegisterScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Net Cash Receipt = Ending Drawer − Starting Drawer: —',
        ),
        findsOneWidget,
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Ending Drawer'),
        '24633297',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'QR Pay'),
        '11893073',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('21.633.297 ₫'), findsOneWidget);
      expect(find.textContaining('33.526.370 ₫'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
