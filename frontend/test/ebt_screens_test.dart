import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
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
    addTearDown(api.dispose);
    api.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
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
    await tester.tap(find.text('00352194 · DRAFT'));
    await tester.pumpAndSettle();
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Update Draft'), findsNothing);
    expect(find.text('Hủy phiếu'), findsNothing);
    await tester.tap(find.text('Tạo phiếu'));
    await tester.pumpAndSettle();
    expect(find.text('Save As Draft'), findsOneWidget);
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
