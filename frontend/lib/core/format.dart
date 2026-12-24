import 'package:dio/dio.dart';

typedef Json = Map<String, dynamic>;

Json asJson(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

List<Json> asJsonList(Object? value) => value is List
    ? value
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
    : <Json>[];

double numberOf(Json json, String key, [double fallback = 0]) {
  final value = json[key];
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? fallback;
}

String textOf(Json json, String key, [String fallback = '']) =>
    json[key]?.toString() ?? fallback;

String money(double value) =>
    '${value.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (match) => '.')} ₫';

String moneyOrDash(Json json, String key) {
  final value = json[key];
  final parsed = value is num
      ? value.toDouble()
      : double.tryParse(value?.toString() ?? '');
  return parsed == null ? '—' : money(parsed);
}

double qtyPerUom(Json json) {
  final quantity = numberOf(json, 'qty_per_uom', 1);
  return quantity > 0 ? quantity : 1;
}

String formatDateVn(String value) => _formatVnDate(value, includeTime: false);

String formatDateTimeVn(String value) =>
    _formatVnDate(value, includeTime: true);

String warehouseStatusVn(String status) => switch (status) {
  'PENDING' => 'Chờ duyệt',
  'APPROVED' => 'Đã duyệt',
  'SENT_TO_WH' || 'IN_TRANSIT' || 'SHIPPING' => 'Đang giao',
  'DELIVERED' || 'CLOSED' || 'COMPLETED' => 'Đã giao',
  'RECEIVED_OK' || 'RECEIVED_ISSUE' || 'RECEIVED' => 'Đã nhận',
  'REJECTED' => 'Từ chối',
  'CANCELLED' => 'Đã hủy',
  _ => status,
};

String _formatVnDate(String value, {required bool includeTime}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  try {
    final dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(trimmed);
    final parsed = DateTime.parse(trimmed);
    final date = dateOnly ? parsed : parsed.toLocal();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final year = date.year.toString().padLeft(4, '0');
    if (!includeTime || dateOnly) return '$day/$month/$year';
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$hour:$minute $day/$month/$year';
  } on FormatException {
    return value;
  }
}

String normalizeVietnamese(String value) {
  final lower = value.toLowerCase();
  const groups = <String, String>{
    'a': 'àáạảãâầấậẩẫăằắặẳẵ',
    'e': 'èéẹẻẽêềếệểễ',
    'i': 'ìíịỉĩ',
    'o': 'òóọỏõôồốộổỗơờớợởỡ',
    'u': 'ùúụủũưừứựửữ',
    'y': 'ỳýỵỷỹ',
    'd': 'đ',
  };
  final accents = <int, String>{
    for (final entry in groups.entries)
      for (final rune in entry.value.runes) rune: entry.key,
  };
  return String.fromCharCodes(
    lower.runes.map((rune) => accents[rune]?.runes.first ?? rune),
  );
}

String apiError(Object error) {
  if (error is DioException) {
    final data = error.response?.data;
    if (data is Map) {
      final nested = data['error'];
      if (nested is Map && nested['message'] is String) {
        return nested['message'] as String;
      }
      if (data['error'] is String) return data['error'] as String;
      if (data['message'] is String) return data['message'] as String;
    }
    return error.message ?? 'Không thể kết nối đến máy chủ.';
  }
  if (error is FormatException) return error.message;
  return 'Đã xảy ra lỗi. Vui lòng thử lại.';
}
