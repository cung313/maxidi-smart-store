import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/vietqr.dart';

void main() {
  test('uses the standard CRC-16/CCITT-FALSE check value', () {
    expect(vietQrCrc16('123456789'), '29B1');
  });

  test(
    'builds a dynamic VietQR transfer payload with the requested amount',
    () {
      final payload = buildVietQrPayload(
        bankId: '970415',
        accountNo: '0123456789',
        accountName: 'MAXIDI STORE',
        amount: 125000,
      );

      expect(payload, contains('5406125000'));
      expect(payload, contains('5802VN'));
      expect(
        payload.endsWith(vietQrCrc16(payload.substring(0, payload.length - 4))),
        isTrue,
      );
    },
  );
}
