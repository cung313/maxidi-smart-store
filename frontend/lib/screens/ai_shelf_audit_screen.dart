import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/widgets.dart';

class AiShelfAuditScreen extends ConsumerStatefulWidget {
  const AiShelfAuditScreen({super.key});

  @override
  ConsumerState<AiShelfAuditScreen> createState() => _AiShelfAuditScreenState();
}

class _AiShelfAuditScreenState extends ConsumerState<AiShelfAuditScreen> {
  final _picker = ImagePicker();
  final _quantities = <String, TextEditingController>{};

  XFile? _image;
  Uint8List? _imageBytes;
  String _mimeType = 'image/jpeg';
  Json? _analysis;
  Uint8List? _referenceImageBytes;
  Set<String> _selected = {};

  List<Json> _stores = [];
  String? _storeId;
  List<Json> _planograms = [];
  String _selectedZone = 'AUTO';

  double _confidence = 0.25;
  bool _busy = false;
  bool _creatingOrder = false;
  int _elapsedSeconds = 0;
  Timer? _timer;

  static const _fallbackZones = [
    ('NOODLE_BAY_1', 'NOODLE_BAY_1 · Kệ mì'),
    ('DAIRY_BAY_1', 'DAIRY_BAY_1 · Kệ sữa'),
    ('BEVERAGE_BAY_1', 'BEVERAGE_BAY_1 · Kệ nước ngọt'),
  ];

  bool get _isAdmin => ref.read(authControllerProvider).role == 'ADMIN';

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final controller in _quantities.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (_isAdmin) {
      await _loadStores();
    }
    await _loadPlanograms();
  }

  Future<void> _loadStores() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/admin/stores');
      if (!mounted) return;
      setState(() {
        _stores = asJsonList(response.data)
            .where((store) => store['is_active'] != false)
            .toList();
        _storeId = _stores.isEmpty ? null : textOf(_stores.first, 'id');
      });
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  Future<void> _loadPlanograms() async {
    if (_isAdmin && _storeId == null) return;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/planograms',
            queryParameters: _isAdmin ? {'store_id': _storeId} : null,
          );
      if (!mounted) return;
      setState(() {
        _planograms = asJsonList(response.data);
      });
      await _loadReferenceImage(
        _selectedZone != 'AUTO'
            ? _selectedZone
            : textOf(_analysis ?? {}, 'zone_code'),
      );
    } on DioException {
      // Giữ danh sách khu kệ mặc định nếu API planograms chưa sẵn sàng.
    }
  }

  Future<void> _loadReferenceImage(String zoneCode) async {
    final normalized = zoneCode.trim().toUpperCase();
    if (normalized.isEmpty || normalized == 'AUTO') {
      if (mounted) setState(() => _referenceImageBytes = null);
      return;
    }
    final matches = _planograms
        .where((p) => textOf(p, 'zone_code').toUpperCase() == normalized)
        .toList();
    if (matches.isEmpty || matches.first['has_image'] != true) {
      if (mounted) setState(() => _referenceImageBytes = null);
      return;
    }
    final planId = textOf(matches.first, 'id');
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<int>>(
            '/api/planograms/$planId/image',
            options: Options(responseType: ResponseType.bytes),
          );
      if (!mounted) return;
      setState(() {
        _referenceImageBytes = response.data == null
            ? null
            : Uint8List.fromList(response.data!);
      });
    } on DioException {
      if (mounted) setState(() => _referenceImageBytes = null);
    }
  }

  void _notice(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  void _resetQuantityControllers() {
    for (final controller in _quantities.values) {
      controller.dispose();
    }
    _quantities.clear();
  }

  Uint8List? _decodeAnnotatedImage(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final cleaned = raw.contains(',') ? raw.split(',').last : raw;
      return base64Decode(cleaned);
    } catch (_) {
      return null;
    }
  }

  String _rowKey(Json row, int index) {
    final pid = textOf(row, 'product_id');
    if (pid.isNotEmpty) return pid;
    return 'unmatched_${textOf(row, 'class_name')}_$index';
  }

  List<Json> _displayRows(Json analysis) {
    final comparison = asJsonList(analysis['comparison']);
    final fallbackSuggestions = asJsonList(analysis['order_suggestions'])
        .where((row) => textOf(row, 'source') == 'LOW_STOCK_DB')
        .toList();
    if (comparison.isNotEmpty && fallbackSuggestions.isEmpty) {
      return comparison;
    }
    return [...comparison, ...fallbackSuggestions];
  }

  Future<void> _pickImage() async {
    try {
      final file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 85,
        maxWidth: 2000,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      if (bytes.length > 10 * 1024 * 1024) {
        _notice('Ảnh vượt quá dung lượng tối đa 10 MB.');
        return;
      }
      final lower = file.name.toLowerCase();
      final mime = file.mimeType ??
          (lower.endsWith('.png')
              ? 'image/png'
              : lower.endsWith('.webp')
                  ? 'image/webp'
                  : 'image/jpeg');
      if (!mounted) return;
      _resetQuantityControllers();
      setState(() {
        _image = file;
        _imageBytes = bytes;
        _mimeType = mime;
        _analysis = null;
        _selected = {};
      });
    } catch (error) {
      if (mounted) _notice('Không thể chọn ảnh: $error');
    }
  }

  Future<void> _analyze() async {
    if (_imageBytes == null) {
      _notice('Hãy chọn ảnh kệ trước khi phân tích.');
      return;
    }
    if (_isAdmin && _storeId == null) {
      _notice('Hãy chọn cửa hàng để kiểm thử.');
      return;
    }

    _timer?.cancel();
    setState(() {
      _busy = true;
      _elapsedSeconds = 0;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSeconds++);
    });

    try {
      final payload = <String, dynamic>{
        'image_base64': base64Encode(_imageBytes!),
        'mime_type': _mimeType,
        'filename': _image?.name ?? 'shelf_report.jpg',
        'confidence': double.parse(_confidence.toStringAsFixed(2)),
        if (_selectedZone != 'AUTO') 'zone_code': _selectedZone,
        if (_isAdmin && _storeId != null) 'store_id': _storeId,
      };
      final response = await ref.read(apiClientProvider).dio.post<Json>(
            '/api/ms/ai-shelf-audit/analyze',
            data: payload,
            options: Options(receiveTimeout: const Duration(seconds: 95)),
          );
      if (!mounted) return;
      final data = asJson(response.data);
      final rows = _displayRows(data);

      _resetQuantityControllers();
      final preselected = <String>{};
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        final pid = textOf(row, 'product_id');
        final qty = numberOf(row, 'suggested_uom').round();
        if (pid.isNotEmpty) {
          _quantities[pid] = TextEditingController(text: qty > 0 ? '$qty' : '0');
          if (qty > 0) preselected.add(_rowKey(row, i));
        }
      }

      setState(() {
        _analysis = data;
        _selected = preselected;
      });

      final matchedZone = textOf(data, 'zone_code');
      await _loadReferenceImage(matchedZone);
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      _timer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createOrder() async {
    if (_isAdmin || _analysis == null) return;
    final rows = _displayRows(_analysis!);
    final items = <Map<String, dynamic>>[];

    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final key = _rowKey(row, i);
      final pid = textOf(row, 'product_id');
      if (!_selected.contains(key) || pid.isEmpty) continue;
      final qty = int.tryParse(_quantities[pid]?.text.trim() ?? '') ?? 0;
      if (qty > 0) {
        items.add({'product_id': pid, 'ordered_uom_qty': qty});
      }
    }

    if (items.isEmpty) {
      _notice('Chọn ít nhất 1 sản phẩm khớp SKU có số lượng đề xuất > 0.');
      return;
    }

    setState(() => _creatingOrder = true);
    try {
      final zone = textOf(_analysis!, 'zone_code', 'AUTO');
      final response = await ref.read(apiClientProvider).dio.post<Json>(
            '/api/ms/warehouse-orders',
            data: {
              'note': 'Tạo từ đối chiếu ảnh kệ YOLO v3 ($zone)',
              'items': items,
            },
          );
      if (!mounted) return;
      final created = asJson(response.data);
      _notice('Đã tạo đơn nhập hàng ${textOf(created, 'po_code')}.');
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _creatingOrder = false);
    }
  }

  List<DropdownMenuItem<String>> _zoneItems() {
    final seen = <String>{'AUTO'};
    final items = <DropdownMenuItem<String>>[
      const DropdownMenuItem(value: 'AUTO', child: Text('Tự nhận diện khu kệ')),
    ];
    for (final plan in _planograms) {
      final code = textOf(plan, 'zone_code').toUpperCase();
      if (code.isNotEmpty && seen.add(code)) {
        final name = textOf(plan, 'zone_name', code);
        items.add(DropdownMenuItem(value: code, child: Text('$code · $name')));
      }
    }
    for (final pair in _fallbackZones) {
      if (seen.add(pair.$1)) {
        items.add(DropdownMenuItem(value: pair.$1, child: Text(pair.$2)));
      }
    }
    return items;
  }

  Widget _imagePanel(String title, Uint8List? bytes, String emptyText) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          if (bytes == null)
            Container(
              height: 240,
              alignment: Alignment.center,
              color: Colors.black.withValues(alpha: 0.04),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  emptyText,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.black54),
                ),
              ),
            )
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 380),
                child: Image.memory(bytes, fit: BoxFit.contain, width: double.infinity),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    final (label, color) = switch (status) {
      'MISSING' => ('Thiếu', const Color(0xffb42318)),
      'ENOUGH' => ('Đủ', const Color(0xff027a48)),
      'EXCESS' => ('Dư', const Color(0xff175cd3)),
      _ => ('Chưa có mẫu', const Color(0xff667085)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final analysis = _analysis;
    final annotatedBytes = analysis == null
        ? null
        : _decodeAnnotatedImage(analysis['annotated_image_base64'] as String?);
    final rows = analysis == null ? <Json>[] : _displayRows(analysis);
    final fillRaw = analysis?['shelf_fill_percent'];
    final fillPercent = fillRaw == null ? null : numberOf(analysis!, 'shelf_fill_percent').clamp(0, 100);
    final emptyCarton = analysis == null ? <String, dynamic>{} : asJson(analysis['empty_carton']);
    final emptyCount = numberOf(emptyCarton, 'count').round();
    final matchedZone = analysis == null ? '' : textOf(analysis, 'zone_code');
    final modelName = analysis == null ? 'best.pt' : textOf(analysis, 'model_name', 'best.pt');
    final lowWarning = analysis?['low_confidence_warning'] == true;

    final selectedValidCount = rows.asMap().entries.where((entry) {
      final pid = textOf(entry.value, 'product_id');
      if (pid.isEmpty || !_selected.contains(_rowKey(entry.value, entry.key))) return false;
      final qty = int.tryParse(_quantities[pid]?.text.trim() ?? '') ?? 0;
      return qty > 0;
    }).length;

    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const PageHeading(
          title: 'Quét kệ AI & Đối chiếu ảnh chuẩn',
          subtitle: 'So sánh ảnh báo cáo hiện tại với dữ liệu đã huấn luyện YOLO v3 để gợi ý bổ sung thùng thiếu.',
        ),
        sectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_isAdmin)
                    SizedBox(
                      width: 240,
                      child: DropdownButtonFormField<String>(
                        value: _storeId,
                        decoration: const InputDecoration(
                          labelText: 'Cửa hàng (ADMIN)',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final store in _stores)
                            DropdownMenuItem(
                              value: textOf(store, 'id'),
                              child: Text(textOf(store, 'name')),
                            ),
                        ],
                        onChanged: _busy
                            ? null
                            : (value) async {
                                setState(() => _storeId = value);
                                await _loadPlanograms();
                              },
                      ),
                    ),
                  SizedBox(
                    width: 260,
                    child: DropdownButtonFormField<String>(
                      value: _zoneItems().any((item) => item.value == _selectedZone)
                          ? _selectedZone
                          : 'AUTO',
                      decoration: const InputDecoration(
                        labelText: 'Khu kệ đối chiếu',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: _zoneItems(),
                      onChanged: _busy
                          ? null
                          : (value) async {
                              if (value == null) return;
                              setState(() => _selectedZone = value);
                              await _loadReferenceImage(value);
                            },
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pickImage,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: Text(_image == null ? 'Chọn ảnh kệ (tối đa 10 MB)' : 'Đổi ảnh kệ'),
                  ),
                  SizedBox(
                    width: 240,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Ngưỡng confidence: ${_confidence.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Slider(
                          value: _confidence,
                          min: 0.10,
                          max: 0.80,
                          divisions: 14,
                          onChanged: _busy ? null : (val) => setState(() => _confidence = val),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _busy || _imageBytes == null ? null : _analyze,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.auto_awesome),
                    label: Text(_busy ? 'Đang quét (${_elapsedSeconds}s)...' : 'Phân tích & đối chiếu'),
                  ),
                ],
              ),
              if (_image != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Ảnh đã chọn: ${_image!.name} (${(_imageBytes!.length / 1024).toStringAsFixed(0)} KB)',
                  style: const TextStyle(color: Colors.black54, fontSize: 13),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_imageBytes != null || annotatedBytes != null)
          sectionCard(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final sideBySide = constraints.maxWidth >= 760;
                final refPanel = _imagePanel(
                  matchedZone.isNotEmpty
                      ? 'Ảnh mẫu kệ đầy ($matchedZone)'
                      : 'Ảnh mẫu kệ đầy (Planogram)',
                  _referenceImageBytes,
                  'Chưa có ảnh mẫu Planogram cho khu kệ này.\nHệ thống vẫn đối chiếu theo số thùng chuẩn từ dữ liệu training.',
                );
                final currentPanel = _imagePanel(
                  annotatedBytes != null
                      ? 'Kết quả quét YOLO v3 ($modelName)'
                      : 'Ảnh báo cáo đã chọn',
                  annotatedBytes ?? _imageBytes,
                  'Chưa có ảnh báo cáo.',
                );
                if (sideBySide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: refPanel),
                      const SizedBox(width: 16),
                      Expanded(child: currentPanel),
                    ],
                  );
                }
                return Column(
                  children: [
                    refPanel,
                    const SizedBox(height: 12),
                    currentPanel,
                  ],
                );
              },
            ),
          ),
        if (analysis != null) ...[
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 900 ? 4 : (constraints.maxWidth >= 520 ? 2 : 1);
              final cards = [
                MetricCard(
                  label: 'Model / Khu kệ',
                  value: matchedZone.isEmpty ? modelName : matchedZone,
                  icon: Icons.layers_outlined,
                  detail: '$modelName · chế độ ${textOf(analysis, 'zone_match_mode', 'none')}',
                ),
                MetricCard(
                  label: '% lấp đầy kệ',
                  value: fillPercent == null ? '—' : '${fillPercent.round()}%',
                  icon: Icons.pie_chart_outline,
                  detail: fillPercent == null
                      ? 'Chưa có profile chuẩn trên Colab'
                      : 'Tính tất định (bỏ qua thùng rỗng)',
                ),
                MetricCard(
                  label: 'Tổng phát hiện / Thiếu',
                  value: '${numberOf(analysis, 'total_detections').round()} / ${numberOf(analysis, 'total_missing_count').round()}',
                  icon: Icons.inventory_2_outlined,
                  detail: 'Đếm thùng thực tế so với ảnh chuẩn',
                ),
                MetricCard(
                  label: 'Thùng rỗng (empty_carton)',
                  value: '$emptyCount',
                  icon: Icons.warning_amber_rounded,
                  detail: 'Chỉ cảnh báo — không cộng vào đơn nhập',
                ),
              ];
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final card in cards)
                    SizedBox(
                      width: (constraints.maxWidth - (cols - 1) * 12) / cols,
                      child: card,
                    ),
                ],
              );
            },
          ),
          if (fillPercent != null) ...[
            const SizedBox(height: 12),
            sectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Mức lấp đầy kệ ($matchedZone): ${fillPercent.round()}%',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: fillPercent / 100.0,
                      minHeight: 10,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (lowWarning) ...[
            const SizedBox(height: 12),
            sectionCard(
              child: const Row(
                children: [
                  Icon(Icons.info_outline, color: Color(0xffb54708)),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Chưa có dữ liệu chuẩn (zones) từ Colab hoặc không phát hiện sản phẩm rõ ràng. '
                      'Hãy kiểm tra file /content/shelf_reference_profile.json hoặc thử giảm ngưỡng confidence.',
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          sectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Bảng đối chiếu số thùng & Đề xuất nhập hàng',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                    ),
                    if (!_isAdmin)
                      FilledButton.icon(
                        onPressed: _creatingOrder || selectedValidCount == 0 ? null : _createOrder,
                        icon: _creatingOrder
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.local_shipping_outlined),
                        label: Text('Tạo đơn nhập hàng ($selectedValidCount mục)'),
                      )
                    else
                      const Text(
                        'Chế độ ADMIN: chỉ xem trước, không tạo đơn nhập.',
                        style: TextStyle(color: Colors.black54),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (rows.isEmpty)
                  const Text('Không có sản phẩm nào được phát hiện ở ngưỡng confidence hiện tại.')
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      columns: const [
                        DataColumn(label: Text('Chọn')),
                        DataColumn(label: Text('Sản phẩm / Class YOLO')),
                        DataColumn(label: Text('Chuẩn (Ref)'), numeric: true),
                        DataColumn(label: Text('Hiện tại'), numeric: true),
                        DataColumn(label: Text('Thiếu'), numeric: true),
                        DataColumn(label: Text('Trạng thái')),
                        DataColumn(label: Text('Đề xuất nhập')),
                        DataColumn(label: Text('Conf')),
                        DataColumn(label: Text('Nguồn')),
                      ],
                      rows: [
                        for (var i = 0; i < rows.length; i++)
                          _buildDataRow(rows[i], i),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  DataRow _buildDataRow(Json row, int index) {
    final key = _rowKey(row, index);
    final pid = textOf(row, 'product_id');
    final matched = pid.isNotEmpty;
    final refCount = numberOf(row, 'reference_count').round();
    final curCount = numberOf(row, 'current_count').round();
    final missing = numberOf(row, 'missing_count').round();
    final status = textOf(row, 'status', 'NO_REFERENCE');
    final avgConf = row['avg_confidence'];
    final confText = avgConf == null ? '—' : '${(numberOf(row, 'avg_confidence') * 100).round()}%';

    return DataRow(
      cells: [
        DataCell(
          Checkbox(
            value: matched && _selected.contains(key),
            onChanged: !matched || _isAdmin
                ? null
                : (checked) {
                    setState(() {
                      if (checked == true) {
                        _selected.add(key);
                      } else {
                        _selected.remove(key);
                      }
                    });
                  },
          ),
        ),
        DataCell(
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  textOf(row, 'product_name', textOf(row, 'class_name')),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  matched
                      ? 'PLU ${textOf(row, 'plu')} · ${textOf(row, 'uom', 'thùng')}'
                      : 'chưa khớp SKU (${textOf(row, 'class_name')})',
                  style: TextStyle(
                    fontSize: 12,
                    color: matched ? Colors.black54 : const Color(0xffb54708),
                  ),
                ),
              ],
            ),
          ),
        ),
        DataCell(Text(refCount > 0 ? '$refCount' : '—')),
        DataCell(Text('$curCount')),
        DataCell(Text(
          refCount > 0 ? '$missing' : '—',
          style: TextStyle(
            fontWeight: missing > 0 ? FontWeight.w700 : FontWeight.w400,
            color: missing > 0 ? const Color(0xffb42318) : null,
          ),
        )),
        DataCell(_statusChip(status)),
        DataCell(
          matched && _quantities.containsKey(pid)
              ? SizedBox(
                  width: 72,
                  child: TextField(
                    controller: _quantities[pid],
                    enabled: !_isAdmin,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                )
              : Text('${numberOf(row, 'suggested_uom').round()}'),
        ),
        DataCell(Text(confText)),
        DataCell(Text(textOf(row, 'source'))),
      ],
    );
  }
}
