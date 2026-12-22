import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/screens/pos_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in [
    const Size(390, 844),
    const Size(1280, 720),
    const Size(1440, 900),
  ]) {
    testWidgets('keeps payment actions visible at $size', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = ApiClient();
      addTearDown(() => api.dispose());
      api.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                data: options.path.endsWith('/products')
                    ? <dynamic>[
                        {
                          'id': 'product-1',
                          'plu': '123',
                          'name': 'Sữa',
                          'current_qty': 0,
                          'selling_price': 10000,
                        },
                      ]
                    : <String, dynamic>{},
                statusCode: 200,
              ),
            );
          },
        ),
      );
      final auth = AuthController(api)
        ..user = {'role': 'POS', 'device_mode': 'MOBILE_SIM'};
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            authControllerProvider.overrideWith((ref) => auth),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: PosScreen(),
              bottomNavigationBar: SizedBox(height: 64),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('123 · Sữa'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final cash = tester.getRect(find.text('Tiền mặt'));
      final qr = tester.getRect(find.text('Chuyển khoản (VietQR)'));
      expect(cash.bottom, lessThan(size.height - 64));
      expect(qr.bottom, lessThan(size.height - 64));
    });
  }
}
