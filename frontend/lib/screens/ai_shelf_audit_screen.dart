import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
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
  Json? _analysis;
  Set<String> _selected = {};
  List<Json> _stores = [];
  String? _storeId;
  double _confidence = 0.25;
  bool _busy = false;
  bool _creatingOrder = false;
  int _elapsedSeconds = 0;
  Timer? _timer;

  bool get _isAdmin => ref.read(authControllerProvider).role == 'ADMIN';

  @override
  void initState() {
    super.initState();
    if (_isAdmin) unawaited(_loadStores());
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final controller in _quantities.values) {
      controller.dispose();
    }
    super.dispose();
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

  void _notice(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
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
      final mime = file.mimeType ??
          (file.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : file.name.toLowerCase().endsWith('.webp')
                  ? 'image/webp'
                  : 'image/jpeg');
      if (!const ['image/jpeg', 'image/png', 'image/webp'].contains(mime)) {
        _notice('Ảnh phải có định dạng JPEG, PNG hoặc WebP.');
        return;
      }
      if (!mounted) return;
      setState(() {
        _image = file;
        _imageBytes = bytes;
        _analysis = null;
        _selected.clear();
        _clearQuantities();
      });
    } on PlatformException catch (error) {
      if (mounted) _notice(error.message ?? 'Không thể mở thư viện ảnh.');
    }
  }

  void _clearQuantities() {
    for (final controller in _quantities.values) {
      controller.dispose();
    }
    _quantities.clear();
  }

  Future<void> _analyze() async {
    final image = _image;
    final bytes = _imageBytes;
    if (image == null || bytes == null) {
      _notice('Vui lòng chọn ảnh kệ hàng trước khi phân tích.');
      return;
    }
    if (_isAdmin && _storeId == null) {
      _notice('Chọn cửa hàng để phân tích.');
      return;
    }
    setState(() {
      _busy = true;
      _elapsedSeconds = 0;
    });
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsedSeconds++);
    });
    try {
      final mime = image.mimeType ??
          (image.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : image.name.toLowerCase().endsWith('.webp')
                  ? 'image/webp'
                  : 'image/jpeg');
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          bytes,
          filename: image.name,
          contentType: DioMediaType.parse(mime),
        ),
        'conf': _confidence.toStringAsFixed(2),
        if (_isAdmin) 'store_id': _storeId,
      });
      final response = await ref.read(apiClientProvider).dio.post<Json>(
        '/api/ms/shelf-audit/analyze',
        data: form,
        options: Options(
          sendTimeout: const Duration(seconds: 90),
          receiveTimeout: const Duration(seconds: 100),
        ),
      );
      final result = asJson(response.data);
      final suggestions = asJsonList(result['order_suggestions']);
      _clearQuantities();
      for (final suggestion in suggestions) {
        final plu = textOf(suggestion, 'plu');
        _quantities[plu] = TextEditingController(
          text: numberOf(suggestion, 'suggested_uom').ceil().toString(),
        );
      }
      if (mounted) {
        setState(() {
          _analysis = result;
          _selected = suggestions.map((row) => textOf(row, 'plu')).toSet();
        });
      }
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      _timer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createOrder(List<Json> suggestions) async {
    final items = <Json>[];
    for (final suggestion in suggestions) {
      final plu = textOf(suggestion, 'plu');
      final quantity = int.tryParse(_quantities[plu]?.text.trim() ?? '') ?? 0;
      final productId = textOf(suggestion, 'product_id');
      if (_selected.contains(plu) && quantity > 0 && productId.isNotEmpty) {
        items.add({'product_id': productId, 'ordered_uom_qty': quantity});
      }
    }
    if (items.isEmpty) {
      _notice('Chọn ít nhất một sản phẩm và nhập số thùng lớn hơn 0.');
      return;
    }
    setState(() => _creatingOrder = true);
    try {
      await ref.read(apiClientProvider).dio.post<Json>(
        '/api/ms/warehouse-orders',
        data: {
          'note': 'Đơn nhập hàng tạo từ gợi ý AI quét kệ.',
          'items': items,
        },
      );
      if (mounted) {
        _notice('Đã tạo đơn nhập hàng PENDING để Admin duyệt.');
        setState(() {
          _analysis = null;
          _selected.clear();
          _clearQuantities();
        });
      }
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _creatingOrder = false);
    }
  }

  Widget _metric(String label, String value, IconData icon) => SizedBox(
        width: 180,
        child: MetricCard(
          label: label,
          value: value,
          icon: icon,
          tint: const Color(0xffe7edf4),
        ),
      );

  Widget _imagePreview(String title, Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(
            bytes,
            height: 260,
            width: double.infinity,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const SizedBox(
              height: 120,
              child: Center(child: Text('Không thể hiển thị ảnh.')),
            ),
          ),
        ),
      ],
    );
  }

  Uint8List? _annotatedBytes(Json? result) {
    final encoded = textOf(result ?? {}, 'annotated_image_base64');
    if (encoded.isEmpty) return null;
    final base64Data = encoded.contains(',') ? encoded.split(',').last : encoded;
    try {
      return base64Decode(base64Data);
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _analysis;
    final suggestions = result == null
        ? <Json>[]
        : asJsonList(result['order_suggestions']);
    final emptyCarton = asJson(result?['empty_carton']);
    final estimatedMissing =
        numberOf(emptyCarton, 'estimated_missing_units');
    final detectedQty = suggestions
        .where((suggestion) => textOf(suggestion, 'source') == 'AI_DETECTED')
        .fold<double>(
      0,
      (total, suggestion) =>
          total + numberOf(suggestion, 'detected_qty'),
    );
    final emptyPercent = detectedQty + estimatedMissing <= 0
        ? null
        : estimatedMissing / (detectedQty + estimatedMissing) * 100;
    final lowConfidence = result?['low_confidence_warning'] == true;
    final annotated = _annotatedBytes(result);

    return Container(
      color: const Color(0xfff4f6f9),
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          PageHeading(
            title: 'Quét kệ AI & Gợi ý nhập',
            subtitle: _isAdmin
                ? 'Chế độ xem trước quản trị · Đơn nhập hàng chỉ tạo bởi MS.'
                : 'Phân tích ảnh kệ và lập đề xuất bổ sung từ Kho tổng.',
          ),
          sectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_isAdmin) ...[
                  DropdownButtonFormField<String>(
                    initialValue: _storeId,
                    decoration: const InputDecoration(labelText: 'Cửa hàng'),
                    items: [
                      for (final store in _stores)
                        DropdownMenuItem(
                          value: textOf(store, 'id'),
                          child: Text(
                            '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() => _storeId = value),
                  ),
                  const SizedBox(height: 12),
                ],
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickImage,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: Text(_image?.name ?? 'Chọn ảnh kệ (tối đa 10 MB)'),
                    ),
                    SizedBox(
                      width: 320,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Ngưỡng confidence: ${_confidence.toStringAsFixed(2)}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Slider(
                            value: _confidence,
                            min: 0.05,
                            max: 0.95,
                            divisions: 18,
                            onChanged: _busy
                                ? null
                                : (value) =>
                                    setState(() => _confidence = value),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _busy ? null : _analyze,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.auto_awesome),
                      label: Text(_busy ? 'Đang phân tích…' : 'Phân tích ảnh'),
                    ),
                  ],
                ),
                if (_imageBytes != null || annotated != null) ...[
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final original = _imagePreview('Ảnh gốc', _imageBytes);
                      final marked =
                          _imagePreview('Kết quả AI', annotated);
                      if (constraints.maxWidth < 700) {
                        return Column(
                          children: [
                            if (_imageBytes != null)
                              _imagePreview('Ảnh gốc', _imageBytes),
                            if (annotated != null)
                              _imagePreview('Kết quả AI', annotated),
                          ],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_imageBytes != null) Expanded(child: original),
                          if (_imageBytes != null && annotated != null)
                            const SizedBox(width: 16),
                          if (annotated != null) Expanded(child: marked),
                        ],
                      );
                    },
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  Text(
                    'Đang gửi ảnh đến dịch vụ AI… ${_elapsedSeconds}s · '
                    'Thông thường mất khoảng 20–40 giây.',
                    style: const TextStyle(color: Color(0xff526579)),
                  ),
                ],
              ],
            ),
          ),
          if (result != null) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _metric(
                  'Phát hiện',
                  numberOf(result, 'total_detections').toInt().toString(),
                  Icons.center_focus_strong_outlined,
                ),
                _metric(
                  'Thùng rỗng',
                  numberOf(emptyCarton, 'count').toInt().toString(),
                  Icons.inventory_2_outlined,
                ),
                _metric(
                  'Tỷ lệ trống ước tính',
                  emptyPercent == null
                      ? '—'
                      : '${emptyPercent.toStringAsFixed(1)}%',
                  Icons.percent_outlined,
                ),
                _metric(
                  'Thiếu ước tính',
                  estimatedMissing.toStringAsFixed(
                    estimatedMissing % 1 == 0 ? 0 : 1,
                  ),
                  Icons.remove_shopping_cart_outlined,
                ),
              ],
            ),
            if (lowConfidence) ...[
              const SizedBox(height: 12),
              const _WarningBanner(
                message:
                    'Ảnh có ít phát hiện hoặc confidence thấp. Hãy kiểm tra lại ảnh và xem thêm các mặt hàng tồn dưới mức tối thiểu.',
              ),
            ],
            const SizedBox(height: 16),
            sectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Gợi ý nhập hàng',
                    style: TextStyle(
                      color: Color(0xff0f2942),
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (suggestions.isEmpty)
                    const Text('Không có sản phẩm phù hợp để đề xuất.')
                  else
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columns: const [
                          DataColumn(label: Text('Chọn')),
                          DataColumn(label: Text('Sản phẩm')),
                          DataColumn(label: Text('Nguồn')),
                          DataColumn(label: Text('Đã phát hiện')),
                          DataColumn(label: Text('Đang về')),
                          DataColumn(label: Text('SP/thùng')),
                          DataColumn(label: Text('Thùng nhập')),
                        ],
                        rows: [
                          for (final suggestion in suggestions)
                            DataRow(
                              cells: [
                                DataCell(
                                  Checkbox(
                                    value: _selected
                                        .contains(textOf(suggestion, 'plu')),
                                    onChanged: _isAdmin
                                        ? null
                                        : (checked) => setState(() {
                                              final plu = textOf(
                                                suggestion,
                                                'plu',
                                              );
                                              if (checked == true) {
                                                _selected.add(plu);
                                              } else {
                                                _selected.remove(plu);
                                              }
                                            }),
                                  ),
                                ),
                                DataCell(
                                  SizedBox(
                                    width: 210,
                                    child: Text(
                                      '${textOf(suggestion, 'plu')} · '
                                      '${textOf(suggestion, 'product_name')}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    textOf(suggestion, 'source') ==
                                            'LOW_STOCK_DB'
                                        ? 'Tồn kho thấp'
                                        : 'AI Phát hiện',
                                  ),
                                ),
                                DataCell(
                                  Text(numberOf(suggestion, 'detected_qty')
                                      .toStringAsFixed(0)),
                                ),
                                DataCell(
                                  Text(numberOf(
                                    suggestion,
                                    'in_transit_qty',
                                  ).toStringAsFixed(0)),
                                ),
                                DataCell(
                                  Text(numberOf(suggestion, 'qty_per_uom')
                                      .toStringAsFixed(0)),
                                ),
                                DataCell(
                                  SizedBox(
                                    width: 90,
                                    child: TextField(
                                      controller: _quantities[
                                          textOf(suggestion, 'plu')],
                                      enabled: !_isAdmin,
                                      keyboardType: TextInputType.number,
                                      decoration: const InputDecoration(
                                        isDense: true,
                                        contentPadding: EdgeInsets.all(8),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (!_isAdmin)
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton.icon(
                        onPressed: _creatingOrder || suggestions.isEmpty
                            ? null
                            : () => _createOrder(suggestions),
                        icon: _creatingOrder
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.add_shopping_cart_outlined),
                        label: Text(
                          _creatingOrder
                              ? 'Đang tạo đơn…'
                              : 'Tạo đơn nhập hàng từ gợi ý AI',
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WarningBanner extends StatelessWidget {
  const _WarningBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xfffff4d6),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xfff2d48a)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xff8a5600)),
            const SizedBox(width: 10),
            Expanded(child: Text(message)),
          ],
        ),
      );
}
