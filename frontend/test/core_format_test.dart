import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/format.dart';

void main() {
  group('MAXIDI formatting helpers', () {
    test('formats date-only values in Vietnamese order', () {
      expect(formatDateVn('2026-12-20'), '20/12/2026');
    });

    test('formats ISO timestamps without exposing the raw value', () {
      expect(
        formatDateTimeVn('2026-12-20T00:00:00.000Z'),
        matches(RegExp(r'^\d{2}:\d{2} \d{2}/\d{2}/\d{4}$')),
      );
    });

    test(
      'normalizes Vietnamese accents and falls back for missing UoM size',
      () {
        expect(
          normalizeVietnamese('Nguyễn Thị Minh Khai'),
          'nguyen thi minh khai',
        );
        expect(qtyPerUom({'qty_per_uom': 0}), 1);
        expect(qtyPerUom({'qty_per_uom': 12}), 12);
      },
    );
  });
}
