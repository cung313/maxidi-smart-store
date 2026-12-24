import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/api_client.dart';
import 'package:maxidi_frontend/core/auth_controller.dart';
import 'package:maxidi_frontend/screens/shift_shelf_reports_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in [const Size(390, 844), const Size(1280, 720)]) {
    for (final role in ['POS', 'MS']) {
      testWidgets('$role can view report at $size', (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final api = ApiClient();
        addTearDown(api.dispose);
        final paths = <String>[];
        final image = Uint8List.fromList(base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aXcAAAAASUVORK5CYII=',
        ));
        api.dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
          paths.add(options.path);
          final Object data;
          if (options.path.endsWith('/image')) {
            data = image;
          } else if (options.path == '/api/planograms') {
            data = [
              {'id': 'plan', 'zone_code': 'A', 'zone_name': 'Kệ A', 'has_image': true},
            ];
          } else {
            data = [
              {
                'id': 'report',
                'zone_code': 'A',
                'planogram_id': 'plan',
                'analysis_status': 'PENDING',
                'shift_date': '2026-12-24',
                'expires_at': '2099-12-31T00:00:00Z',
              },
            ];
          }
          handler.resolve(Response<dynamic>(requestOptions: options, data: data, statusCode: 200));
        }));
        final auth = AuthController(api)..user = {'role': role};
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            authControllerProvider.overrideWith((ref) => auth),
          ],
          child: const MaterialApp(home: Scaffold(body: ShiftShelfReportsScreen())),
        ));
        await tester.pumpAndSettle();
        await tester.tap(find.text('A').last);
        await tester.pumpAndSettle();
        expect(find.text('Ảnh cuối ca'), findsOneWidget);
        expect(find.text('Ảnh mẫu đầy kệ'), role == 'MS' ? findsOneWidget : findsNothing);
        expect(find.text('Phân tích AI'), role == 'MS' ? findsOneWidget : findsNothing);
        expect(paths.contains('/api/planograms/plan/image'), role == 'MS');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
