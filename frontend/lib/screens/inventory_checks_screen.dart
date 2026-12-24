import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/detail_dialog.dart';
import '../core/widgets.dart';
import 'ms_screens.dart' show ShelfAuditScreen;

class InventoryChecksScreen extends StatelessWidget {
  const InventoryChecksScreen({super.key});

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, 0),
          child: PageHeading(
            title: 'Kiểm kê hàng hóa',
            subtitle: 'Ghi nhận kiểm kê tháng và sai lệch hàng nhập theo STO.',
          ),
        ),
        const TabBar(
          tabs: [
            Tab(text: 'Kiểm kê quầy kệ hàng tháng'),
            Tab(text: 'Kiểm kê đơn hàng nhập (STO)'),
          ],
        ),
        const Expanded(
          child: TabBarView(
            children: [
              _InventoryCheckTab(sto: false),
              _InventoryCheckTab(sto: true),
            ],
          ),
        ),
      ],
    ),
  );
}

class _InventoryCheckTab extends ConsumerStatefulWidget {
  const _InventoryCheckTab({required this.sto});
  final bool sto;

  @override
  ConsumerState<_InventoryCheckTab> createState() => _InventoryCheckTabState();
}

class _InventoryCheckTabState extends ConsumerState<_InventoryCheckTab>
    with AutomaticKeepAliveClientMixin {
  final _search = TextEditingController();
  final _plu = TextEditingController();
  final _uom = TextEditingController();
  final _expected = TextEditingController();
  final _actual = TextEditingController();
  final _reason = TextEditingController();
  final _note = TextEditingController();
  final _stoNumber = TextEditingController();
  final _actualFocus = FocusNode();
  final _expectedFocus = FocusNode();
  final _picker = ImagePicker();
  final List<Json> _draft = [];
  List<Json> _stores = [];
  List<Json> _products = [];
  List<Json> _history = [];
  String? _storeId;
  String? _photo;
  Uint8List? _photoBytes;
  bool _busy = false;
  bool _loading = true;

  String get _kind => widget.sto ? 'sto' : 'monthly';
  bool get _admin => ref.read(authControllerProvider).role == 'ADMIN';
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    final id = textOf(ref.read(authControllerProvider).user ?? {}, 'store_id');
    _storeId = id.isEmpty ? null : id;
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _plu.dispose();
    _uom.dispose();
    _expected.dispose();
    _actual.dispose();
    _reason.dispose();
    _note.dispose();
    _stoNumber.dispose();
    _actualFocus.dispose();
    _expectedFocus.dispose();
    super.dispose();
  }

  void _notice(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _load() async {
    final selected = _storeId;
    try {
      final api = ref.read(apiClientProvider).dio;
      final results = await Future.wait([
        if (_admin) api.get<List<dynamic>>('/api/admin/stores'),
        api.get<List<dynamic>>('/api/inventory-checks/$_kind'),
        if (selected != null)
          api.get<List<dynamic>>(
            '/api/inventory-checks/products',
            queryParameters: {'store_id': selected},
          ),
      ]);
      if (!mounted || selected != _storeId) return;
      var index = 0;
      setState(() {
        if (_admin) {
          _stores = asJsonList(results[index++].data)
              .where(
                (store) =>
                    store['is_active'] == true && store['is_warehouse'] != true,
              )
              .toList();
        }
        _history = asJsonList(results[index++].data);
        _products = selected == null ? [] : asJsonList(results[index].data);
        _loading = false;
      });
    } on DioException catch (error) {
      if (mounted) {
        setState(() => _loading = false);
        _notice(apiError(error));
      }
    }
  }

  void _updateUom(String code) {
    final matches = _products.where((row) => textOf(row, 'plu') == code.trim());
    _uom.text = matches.isEmpty ? '' : textOf(matches.first, 'uom');
  }

  double? _quantity(String text) {
    final value = double.tryParse(text.trim());
    if (value == null ||
        !value.isFinite ||
        value < 0 ||
        value > 1000000 ||
        (value * 100 - (value * 100).round()).abs() > 0.000001) {
      return null;
    }
    return value;
  }

  void _add() {
    final products = _products.where(
      (product) => textOf(product, 'plu') == _plu.text.trim(),
    );
    final actual = _quantity(_actual.text);
    final expected = widget.sto ? _quantity(_expected.text) : null;
    if (products.isEmpty ||
        actual == null ||
        (widget.sto && expected == null)) {
      _notice('Chọn PLU và nhập số lượng hợp lệ (tối đa 2 chữ số thập phân).');
      return;
    }
    final product = products.first;
    if (!widget.sto && product['book_qty'] == null) {
      _notice('Sản phẩm chưa có tồn sổ tại cửa hàng.');
      return;
    }
    if (_draft.any((item) => item['plu'] == product['plu'])) {
      _notice('Sản phẩm đã có trong danh sách tạm.');
      return;
    }
    if (_draft.length >= 200) {
      _notice('Mỗi biên bản tối đa 200 sản phẩm.');
      return;
    }
    setState(() {
      _draft.add({
        'plu': textOf(product, 'plu'),
        'name': textOf(product, 'name'),
        'uom': textOf(product, 'uom'),
        'book_qty': widget.sto ? expected : numberOf(product, 'book_qty'),
        'actual_qty': actual,
        'reason': _reason.text.trim(),
      });
      _search.clear();
      _plu.clear();
      _uom.clear();
      _expected.clear();
      _actual.clear();
      _reason.clear();
    });
  }

  Future<void> _pick(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 1600,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final mime =
          file.mimeType ??
          (file.name.toLowerCase().endsWith('.png')
              ? 'image/png'
              : 'image/jpeg');
      final encoded = base64Encode(bytes);
      if (!mounted) return;
      if (!const ['image/png', 'image/jpeg', 'image/webp'].contains(mime) ||
          encoded.length + mime.length + 20 > 3000000) {
        _notice('Ảnh phải là PNG, JPEG hoặc WebP và nhỏ hơn giới hạn 3 MB.');
        return;
      }
      setState(() {
        _photo = 'data:$mime;base64,$encoded';
        _photoBytes = bytes;
      });
    } on PlatformException catch (error) {
      if (mounted) {
        _notice('Không thể chọn ảnh: ${error.message ?? error.code}');
      }
    } on UnsupportedError {
      if (mounted) _notice('Thiết bị này không hỗ trợ chọn ảnh.');
    }
  }

  Future<void> _save() async {
    if (_storeId == null ||
        _draft.isEmpty ||
        (widget.sto && _stoNumber.text.trim().isEmpty)) {
      _notice('Chọn cửa hàng, thêm sản phẩm và nhập số STO nếu cần.');
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/inventory-checks/$_kind',
            data: {
              if (_admin) 'store_id': _storeId,
              'note': _note.text.trim(),
              if (widget.sto) 'sto_number': _stoNumber.text.trim(),
              if (widget.sto && _photo != null) 'photo_base64': _photo,
              'items': [
                for (final item in _draft)
                  {
                    'plu': item['plu'],
                    'actual_qty': item['actual_qty'],
                    if (widget.sto) 'expected_qty': item['book_qty'],
                    if (widget.sto) 'reason': item['reason'],
                  },
              ],
            },
          );
      if (!mounted) return;
      setState(() {
        _draft.clear();
        _note.clear();
        _stoNumber.clear();
        _photo = null;
        _photoBytes = null;
      });
      _notice('Đã lưu biên bản.');
      await _load();
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _detail(Json row) async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<Json>('/api/inventory-checks/$_kind/${textOf(row, 'id')}');
      final detail = asJson(response.data);
      if (!mounted) return;
      Uint8List? bytes;
      final image = textOf(detail, 'photo_base64');
      if (image.startsWith('data:image/') && image.contains(',')) {
        try {
          bytes = base64Decode(image.substring(image.indexOf(',') + 1));
        } on FormatException {
          _notice('Không đọc được ảnh biên bản.');
        }
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => DetailDialog(
          title: widget.sto
              ? 'STO ${textOf(detail, 'sto_number')}'
              : 'Biên bản kiểm kê tháng',
          status: textOf(detail, 'status'),
          metadata: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${textOf(detail, 'store_code')} · ${textOf(detail, 'store_name')}',
              ),
              Text(formatDateTimeVn(textOf(detail, 'created_at'))),
              if (textOf(detail, 'note').isNotEmpty)
                Text(textOf(detail, 'note')),
              if (bytes != null)
                Image.memory(
                  bytes,
                  height: 200,
                  errorBuilder: (_, _, _) =>
                      const Text('Không đọc được ảnh biên bản.'),
                ),
            ],
          ),
          children: [
            for (final item in asJsonList(detail['items']))
              ListTile(
                title: Text(
                  '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
                ),
                subtitle: Wrap(
                  spacing: 12,
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text(
                        '${widget.sto ? 'Trên STO' : 'Tồn sổ'}: ${numberOf(item, widget.sto ? 'expected_qty' : 'book_qty')}',
                        textAlign: TextAlign.right,
                      ),
                    ),
                    SizedBox(
                      width: 110,
                      child: Text(
                        'Thực: ${numberOf(item, 'actual_qty')} ${textOf(item, 'uom')}',
                        textAlign: TextAlign.right,
                      ),
                    ),
                    if (textOf(item, 'reason').isNotEmpty)
                      Text(textOf(item, 'reason')),
                  ],
                ),
                trailing: StatusBadge(
                  numberOf(item, 'diff_qty') == 0
                      ? 'MATCHED'
                      : numberOf(item, 'diff_qty') < 0
                      ? 'SHORTAGE'
                      : 'DRAFT',
                  label: 'Lệch: ${numberOf(item, 'diff_qty')}',
                ),
              ),
          ],
        ),
      );
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (_admin)
          DropdownButtonFormField<String>(
            initialValue: _storeId,
            decoration: const InputDecoration(
              labelText: 'Cửa hàng tạo biên bản',
            ),
            items: [
              for (final store in _stores)
                DropdownMenuItem(
                  value: textOf(store, 'id'),
                  child: Text(
                    '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                  ),
                ),
            ],
            onChanged: _busy || _draft.isNotEmpty
                ? null
                : (value) {
                    setState(() {
                      _storeId = value;
                      _products = [];
                      _loading = true;
                    });
                    _load();
                  },
          ),
        if (widget.sto)
          TextField(
            controller: _stoNumber,
            decoration: const InputDecoration(labelText: 'Số hiệu STO'),
          ),
        MaxidiSmartSearchBar(
          controller: _search,
          items: _products,
          hintText: 'Tìm tên sản phẩm / mã PLU',
          onSelected: (product) {
            _plu.text = textOf(product, 'plu');
            _updateUom(_plu.text);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                (widget.sto ? _expectedFocus : _actualFocus).requestFocus();
              }
            });
          },
        ),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            SizedBox(
              width: 140,
              child: TextField(
                controller: _plu,
                onChanged: _updateUom,
                decoration: const InputDecoration(labelText: 'Mã PLU'),
              ),
            ),
            SizedBox(
              width: 120,
              child: TextField(
                controller: _uom,
                readOnly: true,
                decoration: const InputDecoration(
                  labelText: 'Đơn vị',
                  filled: true,
                ),
              ),
            ),
            if (widget.sto)
              SizedBox(
                width: 150,
                child: TextField(
                  controller: _expected,
                  focusNode: _expectedFocus,
                  onChanged: (_) => setState(() {}),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'SL trên STO'),
                ),
              ),
            SizedBox(
              width: 150,
              child: TextField(
                controller: _actual,
                focusNode: _actualFocus,
                onChanged: (_) => setState(() {}),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onSubmitted: (_) => _add(),
                decoration: const InputDecoration(labelText: 'SL thực đếm'),
              ),
            ),
            if (widget.sto &&
                _quantity(_actual.text) != null &&
                _quantity(_expected.text) != null)
              Text(
                'Chênh lệch: ${(_quantity(_actual.text)! - _quantity(_expected.text)!).toStringAsFixed(2)}',
              ),
            if (widget.sto)
              SizedBox(
                width: 180,
                child: TextField(
                  controller: _reason,
                  decoration: const InputDecoration(
                    labelText: 'Lý do sai lệch',
                  ),
                ),
              ),
            OutlinedButton(
              onPressed: _busy ? null : _add,
              child: const Text('Thêm dòng'),
            ),
          ],
        ),
        if (widget.sto)
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _pick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('Chụp ảnh'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.image_outlined),
                label: const Text('Chọn ảnh'),
              ),
              if (_photoBytes != null) Image.memory(_photoBytes!, height: 80),
            ],
          ),
        const SizedBox(height: 12),
        Text('Danh sách tạm (${_draft.length})'),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            columns: [
              const DataColumn(label: Text('PLU')),
              const DataColumn(label: Text('Sản phẩm')),
              DataColumn(label: Text(widget.sto ? 'SL trên STO' : 'Tồn sổ')),
              const DataColumn(label: Text('Thực đếm')),
              const DataColumn(label: Text('Chênh lệch')),
              const DataColumn(label: Text('Đơn vị')),
              const DataColumn(label: Text('Xóa')),
            ],
            rows: [
              for (final item in _draft)
                DataRow(
                  cells: [
                    DataCell(Text(textOf(item, 'plu'))),
                    DataCell(Text(textOf(item, 'name'))),
                    DataCell(Text(numberOf(item, 'book_qty').toString())),
                    DataCell(Text(numberOf(item, 'actual_qty').toString())),
                    DataCell(
                      Text(
                        (numberOf(item, 'actual_qty') -
                                numberOf(item, 'book_qty'))
                            .toStringAsFixed(2),
                      ),
                    ),
                    DataCell(Text(textOf(item, 'uom'))),
                    DataCell(
                      IconButton(
                        tooltip: 'Xóa dòng',
                        onPressed: _busy
                            ? null
                            : () => setState(() => _draft.remove(item)),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        TextField(
          controller: _note,
          decoration: const InputDecoration(labelText: 'Ghi chú chung'),
        ),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(
            widget.sto ? 'Lưu biên bản STO' : 'Lưu biên bản kiểm kê tháng',
          ),
        ),
        const SizedBox(height: 20),
        const Text('Nhấn đúp vào dòng để xem chi tiết'),
        if (_loading) const LinearProgressIndicator(),
        for (final row in _history)
          Card(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: () => _detail(row),
              child: ListTile(
                onTap: () => _detail(row),
                onLongPress: () => _detail(row),
                title: Text(
                  widget.sto
                      ? 'STO ${textOf(row, 'sto_number')}'
                      : 'Biên bản ${formatDateTimeVn(textOf(row, 'created_at'))}',
                ),
                subtitle: Text(
                  '${textOf(row, 'store_code')} · ${textOf(row, 'store_name')} · ${numberOf(row, 'item_count').toInt()} dòng',
                ),
                trailing: IconButton(
                  tooltip: 'Xem chi tiết',
                  icon: const Icon(Icons.open_in_new),
                  onPressed: () => _detail(row),
                ),
              ),
            ),
          ),
        if (!widget.sto && !_admin)
          const ExpansionTile(
            title: Text('Kiểm kê đơn lẻ (cũ)'),
            children: [SizedBox(height: 700, child: ShelfAuditScreen())],
          ),
      ],
    );
  }
}
