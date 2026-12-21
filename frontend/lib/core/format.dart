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
