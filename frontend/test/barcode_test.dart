import 'package:flutter_test/flutter_test.dart';
import 'package:maxidi_frontend/core/barcode.dart';

void main() {
  test('parses a valid weighted EAN-13 into PLU and kilograms', () {
    final result = parseWeightedEan('2012345001259');

    expect(result?.plu, '12345');
    expect(result?.quantity, 0.125);
  });

  test('rejects weighted EAN with an invalid check digit', () {
    expect(parseWeightedEan('2012345001252'), isNull);
  });
}
