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
  List<Json> _stores = [];
  List<Json> _zones = [];
  List<Json> _reports = [];
  String? _storeId;
  String? _filterZone;
  String? _status;
  DateTime? _date;
  bool _busy = false;

  bool get _admin => ref.read(authControllerProvider).role == 'ADMIN';
  bool get _pos => ref.read(authControllerProvider).role == 'POS';
  Map<String, dynamic> get _storeQuery =>
      _admin ? {'store_id': _storeId} : <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _initialize() async {
    try {
      if (_admin) {
        final response = await ref
            .read(apiClientProvider)
            .dio
            .get<List<dynamic>>('/api/admin/stores');
        if (!mounted) return;
        _stores = asJsonList(response.data)
            .where((store) => store['is_active'] != false)
            .toList();
        _storeId = _stores.isEmpty ? null : textOf(_stores.first, 'id');
      }
      await _load();
    } on DioException catch (error) {
      _notice(apiError(error));
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    if (_admin && _storeId == null) {
      setState(() {});
      return;
    }
    setState(() => _busy = true);
    try {
      final dio = ref.read(apiClientProvider).dio;
      final zones = await dio.get<List<dynamic>>(
        '/api/planograms',
        queryParameters: _storeQuery,
      );
      final reports = await dio.get<List<dynamic>>(
        '/api/shift-reports',
        queryParameters: {
          ..._storeQuery,
          if (_filterZone != null) 'zone_code': _filterZone,
          if (_status != null) 'analysis_status': _status,
          if (_date != null) 'shift_date': _date!.toIso8601String().substring(0, 10),
        },
      );
      if (!mounted) return;
      setState(() {
        _zones = asJsonList(zones.data);
        _reports = asJsonList(reports.data);
        if (!_zones.any((z) => z['zone_code'] == _filterZone)) {
          _filterZone = null;
        }
      });
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _remaining(Json report) {
    final expires = DateTime.tryParse(textOf(report, 'expires_at'))?.toLocal();
    if (expires == null) return '';
    final hours = expires.difference(DateTime.now()).inHours;
    final days = ((hours + 23) / 24).floor().clamp(0, 7);
    return 'Còn $days ngày';
  }

  String _zoneLabel(String zoneCode) {
    final hit = _zones.where((z) => textOf(z, 'zone_code') == zoneCode).toList();
    if (hit.isEmpty) return zoneCode;
    return '$zoneCode · ${textOf(hit.first, 'zone_name')}';
  }

  Future<void> _openReport(Json report) async {
    final match = _zones
        .where((item) => item['zone_code'] == report['zone_code'])
        .toList();
    await showDialog<void>(
      context: context,
      builder: (_) => _YoloReportDialog(
        report: report,
        plan: _pos || match.isEmpty ? null : match.first,
        zones: _zones,
        storeId: _storeId,
        isAdmin: _admin,
        viewOnly: _pos,
      ),
    );
  }

  Future<void> _openLocalTest() async {
    await showDialog<void>(
      context: context,
      builder: (_) => _YoloReportDialog(
        report: null,
        plan: null,
        zones: _zones,
        storeId: _storeId,
        isAdmin: _admin,
        viewOnly: _pos,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const PageHeading(
          title: 'Báo cáo kệ cuối ca (YOLO v3)',
          subtitle: 'Nhận ảnh do tài khoản POS gửi lên (lưu 7 ngày) và phân tích đối chiếu bằng mô hình YOLO v3.',
        ),
        if (_admin) ...[
          DropdownButtonFormField<String>(
            key: ValueKey(_storeId),
            initialValue: _storeId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Cửa hàng',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final store in _stores)
                DropdownMenuItem(
                  value: textOf(store, 'id'),
                  child: Text(
                    '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) {
                    setState(() {
                      _storeId = value;
                      _filterZone = null;
                      _zones = [];
                      _reports = [];
                    });
                    _load();
                  },
          ),
          const SizedBox(height: 12),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!_pos)
              FilledButton.tonalIcon(
                onPressed: _busy || (_admin && _storeId == null) ? null : _openLocalTest,
                icon: const Icon(Icons.upload_file),
                label: const Text('Test ảnh lẻ từ máy'),
              ),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _date ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null && mounted) {
                        setState(() => _date = picked);
                        await _load();
                      }
                    },
              icon: const Icon(Icons.calendar_today),
              label: Text(
                _date == null
                    ? 'Lọc ngày'
                    : _date!.toIso8601String().substring(0, 10),
              ),
            ),
            if (_date != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _date = null);
                        _load();
                      },
                child: const Text('Xóa ngày'),
              ),
            DropdownButton<String>(
              value: _filterZone,
              hint: const Text('Tất cả khu kệ'),
              items: [
                for (final zone in _zones)
                  DropdownMenuItem(
                    value: textOf(zone, 'zone_code'),
                    child: Text(textOf(zone, 'zone_name')),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      setState(() => _filterZone = value);
                      _load();
                    },
            ),
            if (_filterZone != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _filterZone = null);
                        _load();
                      },
                child: const Text('Xóa khu'),
              ),
            DropdownButton<String>(
              value: _status,
              hint: const Text('Tất cả trạng thái'),
              items: const [
                DropdownMenuItem(value: 'PENDING', child: Text('Chờ phân tích')),
                DropdownMenuItem(value: 'ANALYZED', child: Text('Đã phân tích')),
                DropdownMenuItem(value: 'FAILED', child: Text('Lỗi')),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      setState(() => _status = value);
                      _load();
                    },
            ),
            if (_status != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _status = null);
                        _load();
                      },
                child: const Text('Xóa trạng thái'),
              ),
            IconButton(
              tooltip: 'Làm mới danh sách',
              onPressed: _busy ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_busy) const LinearProgressIndicator(),
        Text(
          _pos ? 'Báo cáo đã gửi (lưu 7 ngày)' : 'Báo cáo cuối ca từ POS (lưu 7 ngày)',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        if (!_busy && _reports.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Chưa có báo cáo cuối ca nào. Tài khoản POS gửi ảnh ở tab "Báo cáo cuối ca (Gemini Vision)".'),
          ),
        for (final report in _reports)
          Card(
            child: ListTile(
              leading: const Icon(Icons.center_focus_strong_outlined),
              title: Text(_zoneLabel(textOf(report, 'zone_code'))),
              subtitle: Text(
                '${textOf(report, 'shift_date').split('T').first} · ${textOf(report, 'analysis_status')}',
              ),
              trailing: Text(_remaining(report)),
              onTap: () => _openReport(report),
            ),
          ),
      ],
    );
  }
}

class _YoloReportDialog extends ConsumerStatefulWidget {
  const _YoloReportDialog({
    required this.report,
    required this.plan,
    required this.zones,
    required this.storeId,
    required this.isAdmin,
    required this.viewOnly,
  });

  final Json? report; // null = test ảnh lẻ từ máy
  final Json? plan;
  final List<Json> zones;
  final String? storeId;
  final bool isAdmin;
  final bool viewOnly;

  @override
  ConsumerState<_YoloReportDialog> createState() => _YoloReportDialogState();
}

class _YoloReportDialogState extends ConsumerState<_YoloReportDialog> {
  final _picker = ImagePicker();
  final Map<String, TextEditingController> _quantities = {};

  Uint8List? _referenceImage;
  Uint8List? _reportImage;
  Uint8List? _annotatedImage;
  String _reportFilename = 'shelf_report.jpg';
  String _reportMime = 'image/jpeg';

  String _selectedZone = 'AUTO';
  double _confidence = 0.35;
  bool _showAnnotated = true;
  bool _loadingImages = false;
  bool _analyzing = false;
  bool _creatingOrder = false;
  bool _ordered = false;
  int _elapsedSeconds = 0;
  Timer? _timer;

  Json _result = {};
  Set<String> _selected = {};

  bool get _isLocalMode => widget.report == null;

  @override
  void initState() {
    super.initState();
    if (!_isLocalMode) {
      _selectedZone = textOf(widget.report!, 'zone_code', 'AUTO').toUpperCase();
      _ordered = widget.report!['suggested_order_id'] != null;
      unawaited(_loadServerImages());
    } else if (widget.zones.isNotEmpty) {
      _selectedZone = textOf(widget.zones.first, 'zone_code', 'AUTO').toUpperCase();
      unawaited(_loadReferenceForZone(_selectedZone));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final c in _quantities.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _resetQuantities() {
    for (final c in _quantities.values) {
      c.dispose();
    }
    _quantities.clear();
  }

  Future<void> _loadServerImages() async {
    setState(() => _loadingImages = true);
    final dio = ref.read(apiClientProvider).dio;
    try {
      final reportResp = await dio.get<List<int>>(
        '/api/shift-reports/${textOf(widget.report!, 'id')}/image',
        options: Options(responseType: ResponseType.bytes),
      );
      if (!mounted) return;
      final contentType = reportResp.headers.value('content-type') ?? 'image/jpeg';
      setState(() {
        _reportImage = reportResp.data == null ? null : Uint8List.fromList(reportResp.data!);
        _reportMime = contentType.contains('png')
            ? 'image/png'
            : contentType.contains('webp')
                ? 'image/webp'
                : 'image/jpeg';
        _reportFilename = '${textOf(widget.report!, 'zone_code', 'report')}.jpg';
      });

      final plan = widget.plan;
      if (plan != null &&
          plan['has_image'] == true &&
          plan['id'] == widget.report!['planogram_id']) {
        final refResp = await dio.get<List<int>>(
          '/api/planograms/${textOf(plan, 'id')}/image',
          options: Options(responseType: ResponseType.bytes),
        );
        if (mounted && refResp.data != null) {
          setState(() => _referenceImage = Uint8List.fromList(refResp.data!));
        }
      } else {
        await _loadReferenceForZone(_selectedZone);
      }
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _loadingImages = false);
    }
  }

  Future<void> _loadReferenceForZone(String zoneCode) async {
    final norm = zoneCode.trim().toUpperCase();
    if (norm.isEmpty || norm == 'AUTO') {
      if (mounted) setState(() => _referenceImage = null);
      return;
    }
    final matches = widget.zones
        .where((z) => textOf(z, 'zone_code').toUpperCase() == norm)
        .toList();
    if (matches.isEmpty || matches.first['has_image'] != true) {
      if (mounted) setState(() => _referenceImage = null);
      return;
    }
    try {
      final resp = await ref.read(apiClientProvider).dio.get<List<int>>(
            '/api/planograms/${textOf(matches.first, 'id')}/image',
            options: Options(responseType: ResponseType.bytes),
          );
      if (mounted) {
        setState(() {
          _referenceImage = resp.data == null ? null : Uint8List.fromList(resp.data!);
        });
      }
    } on DioException {
      if (mounted) setState(() => _referenceImage = null);
    }
  }

  Future<void> _pickLocalImage() async {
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
      _resetQuantities();
      setState(() {
        _reportImage = bytes;
        _reportFilename = file.name;
        _reportMime = mime;
        _annotatedImage = null;
        _result = {};
        _selected = {};
      });
    } catch (error) {
      _notice('Không thể chọn ảnh: $error');
    }
  }

  Uint8List? _decodeAnnotated(String? raw) {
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
    return pid.isNotEmpty ? pid : 'unmatched_${textOf(row, 'class_name')}_$index';
  }

  List<Json> _displayRows(Json data) {
    final comparison = asJsonList(data['comparison']);
    final fallback = asJsonList(data['order_suggestions'])
        .where((row) => textOf(row, 'source') == 'LOW_STOCK_DB')
        .toList();
    return [...comparison, ...fallback];
  }

  Future<void> _analyzeYolo() async {
    if (_reportImage == null) {
      _notice('Chưa có ảnh báo cáo để phân tích.');
      return;
    }
    _timer?.cancel();
    setState(() {
      _analyzing = true;
      _elapsedSeconds = 0;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSeconds++);
    });

    try {
      final response = await ref.read(apiClientProvider).dio.post<Json>(
            '/api/ms/ai-shelf-audit/analyze',
            data: {
              'image_base64': base64Encode(_reportImage!),
              'mime_type': _reportMime,
              'filename': _reportFilename,
              'confidence': double.parse(_confidence.toStringAsFixed(2)),
              if (_selectedZone != 'AUTO') 'zone_code': _selectedZone,
              if (widget.isAdmin && widget.storeId != null) 'store_id': widget.storeId,
            },
            options: Options(receiveTimeout: const Duration(seconds: 95)),
          );
      if (!mounted) return;
      final data = asJson(response.data);
      final rows = _displayRows(data);
      _resetQuantities();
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
        _result = data;
        _selected = preselected;
        _annotatedImage = _decodeAnnotated(data['annotated_image_base64'] as String?);
        _showAnnotated = _annotatedImage != null;
      });
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      _timer?.cancel();
      if (mounted) setState(() => _analyzing = false);
    }
  }

  Future<void> _createOrder() async {
    if (widget.isAdmin || widget.viewOnly || _result.isEmpty) return;
    final rows = _displayRows(_result);
    final items = <Map<String, dynamic>>[];
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final pid = textOf(row, 'product_id');
      if (pid.isEmpty || !_selected.contains(_rowKey(row, i))) continue;
      final qty = int.tryParse(_quantities[pid]?.text.trim() ?? '') ?? 0;
      if (qty > 0) items.add({'product_id': pid, 'ordered_uom_qty': qty});
    }
    if (items.isEmpty) {
      _notice('Chọn ít nhất 1 sản phẩm khớp SKU có số lượng đề xuất > 0.');
      return;
    }
    setState(() => _creatingOrder = true);
    try {
      final zone = textOf(_result, 'zone_code', _selectedZone);
      final reportDate = widget.report == null
          ? 'ảnh lẻ'
          : textOf(widget.report!, 'shift_date').split('T').first;
      final response = await ref.read(apiClientProvider).dio.post<Json>(
            '/api/ms/warehouse-orders',
            data: {
              'note': 'Tạo từ YOLO v3 ($zone · $reportDate)',
              'items': items,
            },
          );
      if (!mounted) return;
      final created = asJson(response.data);
      setState(() => _ordered = true);
      _notice('Đã tạo đơn nhập hàng ${textOf(created, 'po_code')}.');
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _creatingOrder = false);
    }
  }

  Widget _photo(String label, Uint8List? bytes, String emptyText) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xfff1f5f9),
        border: Border.all(color: const Color(0xffcbd5e1)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(color: Color(0xff0f172a), fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          if (bytes == null)
            SizedBox(
              height: 200,
              child: Center(
                child: Text(emptyText, textAlign: TextAlign.center),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Image.memory(bytes, fit: BoxFit.contain, width: double.infinity),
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
    final rows = _result.isEmpty ? <Json>[] : _displayRows(_result);
    final fillRaw = _result['shelf_fill_percent'];
    final fill = fillRaw == null
        ? null
        : numberOf(_result, 'shelf_fill_percent').clamp(0, 100).toDouble();
    final emptyCount = numberOf(asJson(_result['empty_carton']), 'count').round();
    final matchedZone = textOf(_result, 'zone_code', _selectedZone);
    final modelName = textOf(_result, 'model_name', 'best.pt');
    final displayReportPhoto =
        (_showAnnotated && _annotatedImage != null) ? _annotatedImage : _reportImage;

    final selectedValidCount = rows.asMap().entries.where((entry) {
      final pid = textOf(entry.value, 'product_id');
      if (pid.isEmpty || !_selected.contains(_rowKey(entry.value, entry.key))) {
        return false;
      }
      return (int.tryParse(_quantities[pid]?.text.trim() ?? '') ?? 0) > 0;
    }).length;
final matchedZones = widget.zones
          .where((z) => textOf(z, 'zone_code').toUpperCase() == _selectedZone.toUpperCase())
          .toList();
      final targets = matchedZones.isEmpty
          ? <Json>[]
          : asJsonList(matchedZones.first['target_config_json']);

      final response = await ref.read(apiClientProvider).dio.post<Json>(
            '/api/ms/ai-shelf-audit/analyze',
            data: {
              'image_base64': base64Encode(_reportImage!),
              'mime_type': _reportMime,
              'filename': _reportFilename,
              'confidence': double.parse(_confidence.toStringAsFixed(2)),
              if (_selectedZone != 'AUTO') 'zone_code': _selectedZone,
              if (targets.isNotEmpty) 'reference_targets': targets,
              if (widget.isAdmin && widget.storeId != null) 'store_id': widget.storeId,
            },
            options: Options(receiveTimeout: const Duration(seconds: 95)),
          );
    return AlertDialog(
      backgroundColor: Colors.white,
      titleTextStyle: Theme.of(context)
          .textTheme
          .headlineSmall
          ?.copyWith(color: const Color(0xff0f172a)),
      contentTextStyle: Theme.of(context)
          .textTheme
          .bodyMedium
          ?.copyWith(color: const Color(0xff0f172a)),
      title: Text(
        _isLocalMode
            ? 'Test ảnh lẻ bằng YOLO v3'
            : 'Báo cáo ${textOf(widget.report!, 'zone_code')} (YOLO v3)',
      ),
      content: SizedBox(
        width: 1020,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_loadingImages) const LinearProgressIndicator(),
              if (widget.viewOnly)
                _photo('Ảnh cuối ca', _reportImage, 'Chưa có ảnh')
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _photo(
                        'Ảnh mẫu đầy kệ ($matchedZone)',
                        _referenceImage,
                        'Chưa có ảnh mẫu Planogram',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _photo(
                        _showAnnotated && _annotatedImage != null
                            ? 'Ảnh đã quét YOLO ($modelName)'
                            : 'Ảnh cuối ca',
                        displayReportPhoto,
                        'Chưa có ảnh báo cáo',
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              if (!widget.viewOnly)
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_isLocalMode) ...[
                      SizedBox(
                        width: 320,
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(_selectedZone),
                          initialValue: widget.zones.any(
                            (z) => textOf(z, 'zone_code').toUpperCase() == _selectedZone,
                          )
                              ? _selectedZone
                              : 'AUTO',
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Khu kệ đối chiếu',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            const DropdownMenuItem(
                              value: 'AUTO',
                              child: Text('Tự nhận diện khu kệ'),
                            ),
                            for (final z in widget.zones)
                              DropdownMenuItem(
                                value: textOf(z, 'zone_code').toUpperCase(),
                                child: Text(
                                  '${textOf(z, 'zone_code')} · ${textOf(z, 'zone_name')}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _analyzing
                              ? null
                              : (val) async {
                                  if (val == null) return;
                                  setState(() => _selectedZone = val);
                                  await _loadReferenceForZone(val);
                                },
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _analyzing ? null : _pickLocalImage,
                        icon: const Icon(Icons.photo_library_outlined),
                        label: Text(_reportImage == null ? 'Chọn ảnh kệ' : 'Đổi ảnh kệ'),
                      ),
                    ],
                    SizedBox(
                      width: 220,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Confidence: ${_confidence.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Slider(
                            value: _confidence,
                            min: 0.10,
                            max: 0.80,
                            divisions: 14,
                            onChanged: _analyzing
                                ? null
                                : (val) => setState(() => _confidence = val),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _analyzing || _reportImage == null ? null : _analyzeYolo,
                      icon: const Icon(Icons.auto_awesome),
                      label: Text(
                        _analyzing ? 'Đang quét (${_elapsedSeconds}s)...' : 'Phân tích YOLO',
                      ),
                    ),
                    if (_annotatedImage != null)
                      TextButton.icon(
                        onPressed: () => setState(() => _showAnnotated = !_showAnnotated),
                        icon: const Icon(Icons.compare),
                        label: Text(_showAnnotated ? 'Xem ảnh gốc' : 'Xem ảnh đóng khung'),
                      ),
                  ],
                ),
              if (_analyzing) ...[
                const SizedBox(height: 8),
                const LinearProgressIndicator(),
              ],
              if (!widget.viewOnly && _result.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    Text('Model: $modelName'),
                    Text('Phát hiện: ${numberOf(_result, 'total_detections').round()}'),
                    Text('Thiếu: ${numberOf(_result, 'total_missing_count').round()}'),
                    Text('Thùng rỗng (không cộng đơn): $emptyCount'),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  fill == null
                      ? '% lấp đầy kệ: — (chưa có shelf_reference_profile.json trên Colab)'
                      : '% lấp đầy kệ: ${fill.toStringAsFixed(0)}%',
                ),
                if (fill != null) LinearProgressIndicator(value: fill / 100),
                const SizedBox(height: 12),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Chọn')),
                      DataColumn(label: Text('Sản phẩm / Class YOLO')),
                      DataColumn(label: Text('Chuẩn'), numeric: true),
                      DataColumn(label: Text('Hiện tại'), numeric: true),
                      DataColumn(label: Text('Thiếu'), numeric: true),
                      DataColumn(label: Text('Trạng thái')),
                      DataColumn(label: Text('Đề xuất nhập')),
                      DataColumn(label: Text('Conf')),
                    ],
                    rows: [
                      for (var i = 0; i < rows.length; i++)
                        _buildRow(rows[i], i),
                    ],
                  ),
                ),
                if (_ordered)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Đã tạo đơn nhập hàng từ báo cáo này.'),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _analyzing || _creatingOrder ? null : () => Navigator.pop(context),
          child: const Text('Đóng'),
        ),
        if (!widget.viewOnly && !widget.isAdmin)
          FilledButton(
            onPressed: _analyzing || _creatingOrder || _ordered || selectedValidCount == 0
                ? null
                : _createOrder,
            child: Text('Tạo đơn nhập hàng ($selectedValidCount)'),
          ),
      ],
    );
  }

  DataRow _buildRow(Json row, int index) {
    final key = _rowKey(row, index);
    final pid = textOf(row, 'product_id');
    final matched = pid.isNotEmpty;
    final refCount = numberOf(row, 'reference_count').round();
    final curCount = numberOf(row, 'current_count').round();
    final missing = numberOf(row, 'missing_count').round();
    final avgConf = row['avg_confidence'];
    final confText = avgConf == null
        ? '—'
        : '${(numberOf(row, 'avg_confidence') * 100).round()}%';

    return DataRow(
      cells: [
        DataCell(
          Checkbox(
            value: matched && _selected.contains(key),
            onChanged: !matched || widget.isAdmin || _ordered
                ? null
                : (checked) => setState(() {
                      if (checked == true) {
                        _selected.add(key);
                      } else {
                        _selected.remove(key);
                      }
                    }),
          ),
        ),
        DataCell(
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260),
            child: Text(
              matched
                  ? '${textOf(row, 'product_name')} (PLU ${textOf(row, 'plu')})'
                  : '${textOf(row, 'class_name')} (chưa khớp SKU)',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        DataCell(Text(refCount > 0 ? '$refCount' : '—')),
        DataCell(Text('$curCount')),
        DataCell(Text(refCount > 0 ? '$missing' : '—')),
        DataCell(_statusChip(textOf(row, 'status', 'NO_REFERENCE'))),
        DataCell(
          SizedBox(
            width: 170,
            child: matched && _quantities.containsKey(pid)
                ? Row(
                    children: [
                      SizedBox(
                        width: 60,
                        child: TextField(
                          controller: _quantities[pid],
                          enabled: !widget.isAdmin && !_ordered && !_creatingOrder,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          textOf(row, 'uom', 'thùng'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  )
                : Text('${numberOf(row, 'suggested_uom').round()}'),
          ),
        ),
        DataCell(Text(confText)),
      ],
    );
  }
}
