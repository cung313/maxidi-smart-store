import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/widgets.dart';

const _imageLimit = 4 * 1024 * 1024;

String _imageMime(XFile file) {
  final name = file.name.toLowerCase();
  return file.mimeType ??
      (name.endsWith('.png')
          ? 'image/png'
          : name.endsWith('.webp')
          ? 'image/webp'
          : 'image/jpeg');
}

Future<({XFile file, Uint8List bytes})?> _pickImage(
  BuildContext context,
  ImageSource source,
) async {
  try {
    final file = await ImagePicker().pickImage(
      source: source,
      maxWidth: 1280,
      maxHeight: 1280,
      imageQuality: 78,
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (!context.mounted) return null;
    if (bytes.length > _imageLimit ||
        !const ['image/jpeg', 'image/png', 'image/webp'].contains(_imageMime(file))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Chọn ảnh JPEG, PNG hoặc WebP không quá 4 MB.')),
      );
      return null;
    }
    return (file: file, bytes: bytes);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Không thể chọn ảnh: $error')),
      );
    }
    return null;
  }
}

MultipartFile _multipart(({XFile file, Uint8List bytes}) image) =>
    MultipartFile.fromBytes(
      image.bytes,
      filename: image.file.name,
      contentType: DioMediaType.parse(_imageMime(image.file)),
    );

class ShiftShelfReportsScreen extends ConsumerStatefulWidget {
  const ShiftShelfReportsScreen({super.key});

  @override
  ConsumerState<ShiftShelfReportsScreen> createState() =>
      _ShiftShelfReportsScreenState();
}

class _ShiftShelfReportsScreenState
    extends ConsumerState<ShiftShelfReportsScreen> {
  List<Json> _stores = [];
  List<Json> _zones = [];
  List<Json> _reports = [];
  String? _storeId;
  String? _zone;
  String? _filterZone;
  String? _status;
  DateTime? _date;
  ({XFile file, Uint8List bytes})? _image;
  bool _busy = false;

  bool get _admin => ref.read(authControllerProvider).role == 'ADMIN';
  bool get _pos => ref.read(authControllerProvider).role == 'POS';
  Map<String, dynamic> get _storeQuery =>
      _admin ? {'store_id': _storeId} : <String, dynamic>{};

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _initialize() async {
    try {
      if (_admin) {
        final response = await ref.read(apiClientProvider).dio.get<List<dynamic>>('/api/admin/stores');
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
      if (mounted) setState(() {});
      return;
    }
    setState(() => _busy = true);
    try {
      final dio = ref.read(apiClientProvider).dio;
      final zones = await dio.get<List<dynamic>>('/api/planograms', queryParameters: _storeQuery);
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
        if (!_zones.any((z) => z['zone_code'] == _zone)) _zone = null;
        if (!_zones.any((z) => z['zone_code'] == _filterZone)) _filterZone = null;
      });
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    if (_image == null || _zone == null) {
      _notice('Vui lòng chọn khu kệ và ảnh trước khi gửi.');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).dio.post<Json>(
        '/api/shift-reports',
        data: FormData.fromMap({
          ..._storeQuery,
          'zone_code': _zone,
          'image': _multipart(_image!),
        }),
      );
      _notice('Đã gửi báo cáo. Ảnh được lưu tối đa 7 ngày.');
      if (mounted) setState(() => _image = null);
      await _load();
    } on DioException catch (error) {
      _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editPlan(Json? plan) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _PlanDialog(plan: plan, storeId: _storeId),
    );
    if (mounted) await _load();
  }

  Future<void> _openReport(Json report) async {
    final zone = _zones.where((item) => item['zone_code'] == report['zone_code']).toList();
    await showDialog<void>(
      context: context,
      builder: (_) => _ReportDialog(
        report: report,
        plan: _pos || zone.isEmpty ? null : zone.first,
        viewOnly: _pos,
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (_pos)
          const PageHeading(
            title: 'Chụp báo cáo kệ cuối ca',
            subtitle: 'Ảnh báo cáo được lưu trong 7 ngày.',
          ),
        if (_admin)
          DropdownButtonFormField<String>(
            key: ValueKey(_storeId),
            initialValue: _storeId,
            decoration: const InputDecoration(labelText: 'Cửa hàng'),
            items: [
              for (final store in _stores)
                DropdownMenuItem(
                  value: textOf(store, 'id'),
                  child: Text('${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}'),
                ),
            ],
            onChanged: _busy ? null : (value) {
              setState(() {
                _storeId = value;
                _zone = null;
                _filterZone = null;
                _zones = [];
                _reports = [];
              });
              _load();
            },
          ),
        if (_pos) ...[
          DropdownButtonFormField<String>(
            key: ValueKey(_zone),
            initialValue: _zone,
            decoration: const InputDecoration(labelText: 'Khu kệ'),
            items: [
              for (final zone in _zones)
                DropdownMenuItem(
                  value: textOf(zone, 'zone_code'),
                  child: Text(textOf(zone, 'zone_name')),
                ),
            ],
            onChanged: _busy ? null : (value) => setState(() => _zone = value),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : () async {
                final picked = await _pickImage(context, ImageSource.camera);
                if (mounted && picked != null) setState(() => _image = picked);
              },
              icon: const Icon(Icons.photo_camera),
              label: const Text('Chụp ảnh'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : () async {
                final picked = await _pickImage(context, ImageSource.gallery);
                if (mounted && picked != null) setState(() => _image = picked);
              },
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('Chọn ảnh'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : _send,
              icon: const Icon(Icons.send),
              label: const Text('Gửi báo cáo'),
            ),
          ]),
          if (_image != null) Image.memory(_image!.bytes, height: 200),
        ] else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: _busy || (_admin && _storeId == null) ? null : () => _managePlans(),
              icon: const Icon(Icons.photo_library),
              label: const Text('Quản lý ảnh mẫu kệ đầy'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : () async {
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
              label: Text(_date == null ? 'Lọc ngày' : _date!.toIso8601String().substring(0, 10)),
            ),
            if (_date != null)
              TextButton(onPressed: _busy ? null : () { setState(() => _date = null); _load(); }, child: const Text('Xóa ngày')),
            DropdownButton<String>(
              value: _filterZone,
              hint: const Text('Tất cả khu kệ'),
              items: [
                for (final zone in _zones)
                  DropdownMenuItem(value: textOf(zone, 'zone_code'), child: Text(textOf(zone, 'zone_name'))),
              ],
              onChanged: _busy ? null : (value) { setState(() => _filterZone = value); _load(); },
            ),
            if (_filterZone != null)
              TextButton(onPressed: _busy ? null : () { setState(() => _filterZone = null); _load(); }, child: const Text('Xóa khu')),
            DropdownButton<String>(
              value: _status,
              hint: const Text('Tất cả trạng thái'),
              items: const [
                DropdownMenuItem(value: 'PENDING', child: Text('Chờ phân tích')),
                DropdownMenuItem(value: 'ANALYZED', child: Text('Đã phân tích')),
                DropdownMenuItem(value: 'FAILED', child: Text('Lỗi')),
              ],
              onChanged: _busy ? null : (value) { setState(() => _status = value); _load(); },
            ),
            if (_status != null)
              TextButton(onPressed: _busy ? null : () { setState(() => _status = null); _load(); }, child: const Text('Xóa trạng thái')),
          ]),
        ],
        const SizedBox(height: 16),
        if (_busy) const LinearProgressIndicator(),
        Text(_pos ? 'Báo cáo đã gửi' : 'Báo cáo cuối ca', style: Theme.of(context).textTheme.titleLarge),
        if (!_busy && _reports.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Chưa có báo cáo.')),
        for (final report in _reports)
          Card(
            child: ListTile(
              title: Text(textOf(report, 'zone_code')),
              subtitle: Text('${textOf(report, 'shift_date').split('T').first} · ${textOf(report, 'analysis_status')}'),
              trailing: Text(_remaining(report)),
              onTap: () => _openReport(report),
            ),
          ),
      ],
    );
  }

  String _remaining(Json report) {
    final expires = DateTime.tryParse(textOf(report, 'expires_at'))?.toLocal();
    if (expires == null) return '';
    final hours = expires.difference(DateTime.now()).inHours;
    final days = ((hours + 23) / 24).floor().clamp(0, 7);
    return 'Còn $days ngày';
  }

  Future<void> _managePlans() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Colors.white,
        title: const Text('Quản lý ảnh mẫu kệ đầy'),
        content: SizedBox(
          width: 650,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final plan in _zones)
                ListTile(
                  title: Text(textOf(plan, 'zone_name')),
                  subtitle: Text('${textOf(plan, 'zone_code')} · ${plan['has_image'] == true ? 'Đã có ảnh' : 'Chưa có ảnh'}'),
                  trailing: Wrap(children: [
                    const Icon(Icons.edit),
                    IconButton(
                      tooltip: 'Xóa khu kệ',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        Navigator.pop(dialogContext);
                        await _deletePlan(plan);
                      },
                    ),
                  ]),
                  onTap: () { Navigator.pop(dialogContext); _editPlan(plan); },
                ),
              OutlinedButton.icon(
                onPressed: () { Navigator.pop(dialogContext); _editPlan(null); },
                icon: const Icon(Icons.add),
                label: const Text('Thêm khu kệ'),
              ),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Đóng'))],
      ),
    );
  }

  Future<void> _deletePlan(Json plan) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Xóa khu kệ?'),
        content: const Text('Báo cáo cũ sẽ không còn liên kết với ảnh mẫu này.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Xóa')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref.read(apiClientProvider).dio.delete<void>('/api/planograms/${textOf(plan, 'id')}');
      if (mounted) {
        if (_filterZone == plan['zone_code']) setState(() => _filterZone = null);
        await _load();
      }
    } on DioException catch (error) {
      _notice(apiError(error));
    }
  }
}

class _TargetRow {
  _TargetRow(Json item)
      : name = TextEditingController(text: textOf(item, 'product_name')),
        plu = TextEditingController(text: textOf(item, 'plu')),
        layers = TextEditingController(text: '${item['target_layers'] ?? 1}'),
        uom = TextEditingController(text: textOf(item, 'uom').isEmpty ? 'THUNG' : textOf(item, 'uom'));
  final TextEditingController name, plu, layers, uom;
  void dispose() { name.dispose(); plu.dispose(); layers.dispose(); uom.dispose(); }
}

class _PlanDialog extends ConsumerStatefulWidget {
  const _PlanDialog({required this.plan, required this.storeId});
  final Json? plan;
  final String? storeId;
  @override
  ConsumerState<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends ConsumerState<_PlanDialog> {
  late final TextEditingController _code;
  late final TextEditingController _name;
  late final List<_TargetRow> _rows;
  ({XFile file, Uint8List bytes})? _image;
  Uint8List? _existingImage;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _code = TextEditingController(text: textOf(widget.plan ?? {}, 'zone_code'));
    _name = TextEditingController(text: textOf(widget.plan ?? {}, 'zone_name'));
    _rows = asJsonList(widget.plan?['target_config_json']).map(_TargetRow.new).toList();
    if (_rows.isEmpty) _rows.add(_TargetRow({}));
    if (widget.plan?['has_image'] == true) _loadImage();
  }

  Future<void> _loadImage() async {
    try {
      final response = await ref.read(apiClientProvider).dio.get<List<int>>(
        '/api/planograms/${textOf(widget.plan!, 'id')}/image',
        options: Options(responseType: ResponseType.bytes),
      );
      if (mounted && response.data != null) setState(() => _existingImage = Uint8List.fromList(response.data!));
    } on DioException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(apiError(error))));
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    for (final row in _rows) { row.dispose(); }
    super.dispose();
  }

  Future<void> _save() async {
    final targets = <Json>[];
    for (final row in _rows) {
      final layers = int.tryParse(row.layers.text.trim());
      if (row.name.text.trim().isEmpty || row.uom.text.trim().isEmpty || layers == null || layers < 0 || layers > 1000) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Nhập tên, đơn vị và số tầng từ 0 đến 1000.')));
        return;
      }
      targets.add({
        'product_name': row.name.text.trim(),
        'plu': row.plu.text.trim().isEmpty ? null : row.plu.text.trim(),
        'target_layers': layers,
        'uom': row.uom.text.trim(),
      });
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).dio.put<Json>(
        '/api/planograms',
        data: FormData.fromMap({
          if (widget.storeId != null) 'store_id': widget.storeId,
          'zone_code': _code.text.trim(),
          'zone_name': _name.text.trim(),
          'target_config_json': jsonEncode(targets),
          if (_image != null) 'image': _multipart(_image!),
        }),
      );
      if (mounted) Navigator.pop(context);
    } on DioException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(apiError(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _hasDuplicateProduct(Json picked, {_TargetRow? ignoreRow}) {
    final pickedPlu = textOf(picked, 'plu').trim();
    final pickedName = textOf(picked, 'name').trim().toLowerCase();
    return _rows.any((row) {
      if (row == ignoreRow) return false;
      final plu = row.plu.text.trim();
      final name = row.name.text.trim().toLowerCase();
      return (pickedPlu.isNotEmpty && plu == pickedPlu) ||
          (pickedName.isNotEmpty && name == pickedName);
    });
  }

  Future<void> _pickProductForRow(_TargetRow row) async {
    final picked = await showDialog<Json>(
      context: context,
      builder: (_) => _ProductPickerDialog(initialQuery: row.name.text.trim()),
    );
    if (picked == null || !mounted) return;
    if (_hasDuplicateProduct(picked, ignoreRow: row)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sản phẩm hoặc mã PLU này đã có trong danh sách.')),
      );
      return;
    }
    setState(() {
      row.name.text = textOf(picked, 'name');
      row.plu.text = textOf(picked, 'plu');
      final uom = textOf(picked, 'uom').trim();
      row.uom.text = uom.isEmpty ? 'THUNG' : uom;
    });
  }

  Future<void> _addProductFromCatalog() async {
    final picked = await showDialog<Json>(
      context: context,
      builder: (_) => const _ProductPickerDialog(),
    );
    if (picked == null || !mounted) return;
    if (_hasDuplicateProduct(picked)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sản phẩm hoặc mã PLU này đã có trong danh sách.')),
      );
      return;
    }
    setState(() {
      _rows.add(_TargetRow({
        'product_name': textOf(picked, 'name'),
        'plu': textOf(picked, 'plu'),
        'target_layers': 1,
        'uom': textOf(picked, 'uom').trim().isEmpty ? 'THUNG' : textOf(picked, 'uom').trim(),
      }));
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = _image?.bytes ?? _existingImage;
    return AlertDialog(
      backgroundColor: Colors.white,
      title: Text(widget.plan == null ? 'Thêm khu kệ' : 'Chỉnh ảnh mẫu và định mức'),
      content: SizedBox(
        width: 820,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _code, enabled: widget.plan == null, decoration: const InputDecoration(labelText: 'Mã khu kệ (A-Z, 0-9, _)')),
            TextField(controller: _name, decoration: const InputDecoration(labelText: 'Tên khu kệ')),
            const SizedBox(height: 12),
            if (preview != null) ...[
              Image.memory(preview, height: 160),
              const SizedBox(height: 8),
            ],
            OutlinedButton.icon(
              onPressed: _busy ? null : () async {
                final picked = await _pickImage(context, ImageSource.gallery);
                if (mounted && picked != null) setState(() => _image = picked);
              },
              icon: const Icon(Icons.upload),
              label: const Text('Tải ảnh mẫu'),
            ),
            const SizedBox(height: 12),
            const Text('Định mức: bấm biểu tượng kính lúp hoặc "Thêm từ danh mục" để chọn nhanh'),
            const SizedBox(height: 4),
            for (final row in _rows)
              Padding(
                key: ObjectKey(row),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: 250,
                    child: TextField(
                      controller: row.name,
                      decoration: InputDecoration(
                        labelText: 'Tên SKU',
                        suffixIcon: IconButton(
                          tooltip: 'Tìm trong danh mục',
                          icon: const Icon(Icons.search),
                          onPressed: _busy ? null : () => _pickProductForRow(row),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 110, child: TextField(controller: row.plu, decoration: const InputDecoration(labelText: 'PLU'))),
                  SizedBox(width: 100, child: TextField(controller: row.layers, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Tầng chuẩn'))),
                  SizedBox(width: 100, child: TextField(controller: row.uom, decoration: const InputDecoration(labelText: 'Đơn vị'))),
                  IconButton(
                    onPressed: _rows.length <= 1 ? null : () => setState(() { _rows.remove(row); row.dispose(); }),
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Xóa dòng',
                  ),
                ]),
              ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _addProductFromCatalog,
                icon: const Icon(Icons.search),
                label: const Text('Thêm từ danh mục'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => setState(() => _rows.add(_TargetRow({}))),
                icon: const Icon(Icons.add),
                label: const Text('Thêm dòng trống'),
              ),
            ]),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Hủy')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Lưu')),
      ],
    );
  }
}
class _ProductPickerDialog extends ConsumerStatefulWidget {
  const _ProductPickerDialog({this.initialQuery = ''});
  final String initialQuery;

  @override
  ConsumerState<_ProductPickerDialog> createState() => _ProductPickerDialogState();
}

class _ProductPickerDialogState extends ConsumerState<_ProductPickerDialog> {
  late final TextEditingController _search;
  Timer? _debounce;
  List<Json> _items = [];
  bool _loading = false;
  String? _error;
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController(text: widget.initialQuery);
    _load(widget.initialQuery);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load(String query) async {
    final reqId = ++_requestId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final trimmed = query.trim();
      final response = await ref.read(apiClientProvider).dio.get<List<dynamic>>(
        '/api/planograms/product-options',
        queryParameters: trimmed.isEmpty ? null : {'search': trimmed},
      );
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _items = asJsonList(response.data);
        _loading = false;
      });
    } on DioException catch (error) {
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _error = apiError(error);
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      title: const Text('Chọn sản phẩm từ danh mục'),
      content: SizedBox(
        width: 560,
        height: 430,
        child: Column(
          children: [
            TextField(
              controller: _search,
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Gõ tên (vd: ensure, susu, mi) hoặc mã PLU...',
                border: const OutlineInputBorder(),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Xóa từ khóa',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _search.clear();
                          _debounce?.cancel();
                          _load('');
                        },
                      ),
              ),
              onChanged: (value) {
                setState(() {});
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 280), () => _load(value));
              },
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(child: Text(_error!, textAlign: TextAlign.center))
                      : _items.isEmpty
                          ? const Center(child: Text('Không tìm thấy sản phẩm phù hợp.'))
                          : ListView.separated(
                              itemCount: _items.length,
                              separatorBuilder: (_, __) => const Divider(height: 1),
                              itemBuilder: (_, index) {
                                final item = _items[index];
                                final uom = textOf(item, 'uom').trim().isEmpty
                                    ? 'THUNG'
                                    : textOf(item, 'uom').trim();
                                return ListTile(
                                  dense: true,
                                  title: Text(textOf(item, 'name'), maxLines: 1, overflow: TextOverflow.ellipsis),
                                  subtitle: Text('PLU: ${textOf(item, 'plu')}  ·  Dispo: ${textOf(item, 'dispo_code')}  ·  Đơn vị: $uom'),
                                  onTap: () => Navigator.pop(context, item),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Đóng')),
      ],
    );
  }
}
class _ReportDialog extends ConsumerStatefulWidget {
  const _ReportDialog({required this.report, required this.plan, required this.viewOnly});
  final Json report;
  final Json? plan;
  final bool viewOnly;
  @override
  ConsumerState<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends ConsumerState<_ReportDialog> {
  Uint8List? _reference;
  Uint8List? _reportImage;
  late Json _result;
  final Map<String, TextEditingController> _quantities = {};
  bool _busy = false;
  bool _ordered = false;

  @override
  void initState() {
    super.initState();
    _result = asJson(widget.report['analysis_result_json']);
    _ordered = widget.report['suggested_order_id'] != null;
    _setQuantities();
    _loadImages();
  }

  void _setQuantities() {
    for (final controller in _quantities.values) { controller.dispose(); }
    _quantities.clear();
    for (final item in asJsonList(_result['items'])) {
      final id = textOf(item, 'product_id');
      if (id.isNotEmpty) {
        _quantities[id] = TextEditingController(text: '${item['suggested_order_qty'] ?? 0}');
      }
    }
  }

  Future<void> _loadImages() async {
    final dio = ref.read(apiClientProvider).dio;
    try {
      final report = await dio.get<List<int>>(
        '/api/shift-reports/${textOf(widget.report, 'id')}/image',
        options: Options(responseType: ResponseType.bytes),
      );
      if (!mounted) return;
      setState(() => _reportImage = Uint8List.fromList(report.data!));
      if (widget.plan?['has_image'] == true && widget.plan?['id'] == widget.report['planogram_id']) {
        final reference = await dio.get<List<int>>(
          '/api/planograms/${textOf(widget.plan!, 'id')}/image',
          options: Options(responseType: ResponseType.bytes),
        );
        if (mounted) setState(() => _reference = Uint8List.fromList(reference.data!));
      }
    } on DioException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(apiError(error))));
    }
  }

  @override
  void dispose() {
    for (final controller in _quantities.values) { controller.dispose(); }
    super.dispose();
  }

  Future<void> _analyze() async {
    setState(() => _busy = true);
    try {
      final response = await ref.read(apiClientProvider).dio.post<Json>(
        '/api/shift-reports/${textOf(widget.report, 'id')}/analyze',
        options: Options(receiveTimeout: const Duration(seconds: 75)),
      );
      if (!mounted) return;
      setState(() { _result = asJson(response.data); _setQuantities(); });
    } on DioException catch (error) {
      if (mounted) {
        setState(() { _result = {}; _setQuantities(); });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(apiError(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createOrder() async {
    final items = <Json>[];
    for (final entry in _quantities.entries) {
      final value = int.tryParse(entry.value.text.trim());
      if (value == null || value < 0 || value > 1000000) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Số lượng phải là số nguyên từ 0 đến 1.000.000.')));
        return;
      }
      if (value > 0) items.add({'product_id': entry.key, 'ordered_uom_qty': value});
    }
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Chọn ít nhất một sản phẩm đã khớp và số lượng lớn hơn 0.')));
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(apiClientProvider).dio.post<Json>(
        '/api/shift-reports/${textOf(widget.report, 'id')}/create-order',
        data: {'items': items},
      );
      if (mounted) {
        setState(() => _ordered = true);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã tạo đơn kho chờ duyệt.')));
      }
    } on DioException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(apiError(error))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _photo(String label, Uint8List? bytes) => Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xfff1f5f9),
          border: Border.all(color: const Color(0xffcbd5e1)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(children: [
          Text(label, style: const TextStyle(color: Color(0xff0f172a), fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (bytes == null)
            const SizedBox(height: 150, child: Center(child: Text('Chưa có ảnh')))
          else
            Image.memory(bytes, height: 200, fit: BoxFit.contain),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final items = asJsonList(_result['items']);
    final fill = numberOf(_result, 'shelf_fill_percent').clamp(0, 100).toDouble();
    return AlertDialog(
      backgroundColor: Colors.white,
      titleTextStyle: Theme.of(context).textTheme.headlineSmall?.copyWith(color: const Color(0xff0f172a)),
      contentTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(color: const Color(0xff0f172a)),
      title: Text('Báo cáo ${textOf(widget.report, 'zone_code')}'),
      content: SizedBox(
        width: 1000,
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            if (widget.viewOnly)
              _photo('Ảnh cuối ca', _reportImage)
            else
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _photo('Ảnh mẫu đầy kệ', _reference)),
                const SizedBox(width: 12),
                Expanded(child: _photo('Ảnh cuối ca', _reportImage)),
              ]),
            const SizedBox(height: 12),
            if (!widget.viewOnly)
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(onPressed: _busy ? null : _analyze, icon: const Icon(Icons.auto_awesome), label: const Text('Phân tích AI')),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (!widget.viewOnly && _result.isNotEmpty) ...[
              Text(textOf(_result, 'summary')),
              const Text('Số tầng thiếu chỉ là gợi ý; kiểm tra đơn vị và số lượng trước khi đặt hàng.'),
              const SizedBox(height: 8),
              Text('% lấp đầy kệ: ${fill.toStringAsFixed(0)}%'),
              LinearProgressIndicator(value: fill / 100),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Sản phẩm')),
                    DataColumn(label: Text('Tầng chuẩn')),
                    DataColumn(label: Text('Tầng hiện tại')),
                    DataColumn(label: Text('Thiếu')),
                    DataColumn(label: Text('Đề xuất nhập')),
                    DataColumn(label: Text('Độ tin cậy')),
                  ],
                  rows: [
                    for (final item in items)
                      DataRow(cells: [
                        DataCell(Text('${textOf(item, 'product_name')}${item['product_id'] == null ? ' (chưa khớp SKU)' : ''}')),
                        DataCell(Text('${item['reference_layers']}')),
                        DataCell(Text('${item['current_layers']}')),
                        DataCell(Text('${item['missing_layers']}')),
                        DataCell(SizedBox(
                          width: 130,
                          child: item['product_id'] == null
                              ? const Text('—')
                              : Row(children: [
                                  Expanded(child: TextField(
                                    controller: _quantities[textOf(item, 'product_id')],
                                    keyboardType: TextInputType.number,
                                    enabled: !_ordered && !_busy,
                                  )),
                                  const SizedBox(width: 4),
                                  Text(textOf(item, 'uom')),
                                ]),
                        )),
                        DataCell(Text('${(numberOf(item, 'confidence') * 100).toStringAsFixed(0)}%')),
                      ]),
                  ],
                ),
              ),
              if (_ordered) const Text('Báo cáo này đã tạo đơn nhập hàng.'),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Đóng')),
        if (!widget.viewOnly)
          FilledButton(onPressed: _busy || _ordered || items.isEmpty ? null : _createOrder, child: const Text('Tạo đơn nhập hàng')),
      ],
    );
  }
}
