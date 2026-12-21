import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'report_export_stub.dart'
    if (dart.library.html) 'report_export_web.dart'
    as platform;

Future<String> exportCsv(String csv, String filename) async {
  if (kIsWeb) {
    platform.downloadCsv(csv, filename);
    return 'Đã tải báo cáo CSV.';
  }
  await Clipboard.setData(ClipboardData(text: csv));
  return 'Đã sao chép bảng CSV vào clipboard.';
}

Future<void> printHtmlDocument(String html) async {
  if (!kIsWeb) {
    throw UnsupportedError(
      'Label printing is only available in a web browser.',
    );
  }
  platform.printHtmlDocument(html);
}
