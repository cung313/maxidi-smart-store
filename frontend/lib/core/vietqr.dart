import 'dart:convert';

String buildVietQrPayload({
  required String bankId,
  required String accountNo,
  required String accountName,
  required int amount,
}) {
  if (bankId.trim().isEmpty || accountNo.trim().isEmpty || amount <= 0) {
    throw ArgumentError('Bank, account and positive amount are required.');
  }
  final merchantName = accountName
      .toUpperCase()
      .replaceAll(RegExp(r'[^A-Z0-9 ]'), '')
      .trim();
  final merchantAccount =
      _tlv('00', 'A000000727') +
      _tlv('01', bankId.trim()) +
      _tlv('02', accountNo.trim()) +
      _tlv('03', 'QRIBFTTA');
  final additionalData = _tlv('08', 'MAXIDI POS');
  final merchantNameField = merchantName.isEmpty
      ? ''
      : _tlv(
          '59',
          merchantName.length > 25
              ? merchantName.substring(0, 25)
              : merchantName,
        );
  final payload =
      '${_tlv('00', '01')}${_tlv('01', '12')}'
      '${_tlv('38', merchantAccount)}${_tlv('52', '0000')}'
      '${_tlv('53', '704')}${_tlv('54', amount.toString())}'
      '${_tlv('58', 'VN')}$merchantNameField'
      '${_tlv('62', additionalData)}6304';
  return '$payload${vietQrCrc16(payload)}';
}

String vietQrCrc16(String input) {
  var crc = 0xffff;
  for (final byte in utf8.encode(input)) {
    crc ^= byte << 8;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x1021) : crc << 1;
      crc &= 0xffff;
    }
  }
  return crc.toRadixString(16).toUpperCase().padLeft(4, '0');
}

String _tlv(String tag, String value) =>
    '$tag${utf8.encode(value).length.toString().padLeft(2, '0')}$value';
