import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/widgets.dart';

String _isoDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

class _TransferLine {
  _TransferLine(this.product, {double quantity = 1, double? price})
    : quantity = TextEditingController(text: quantity.toString()),
      package = TextEditingController(
        text: (quantity / qtyPerUom(product)).toStringAsFixed(3),
      ),
      price = TextEditingController(
        text: (price ?? numberOf(product, 'selling_price')).toString(),
      );

  final Json product;
  final TextEditingController quantity;
  final TextEditingController package;
  final TextEditingController price;

  void dispose() {
    quantity.dispose();
    package.dispose();
    price.dispose();
  }
}

class TransferScreen extends ConsumerStatefulWidget {
  const TransferScreen({super.key});

  @override
  ConsumerState<TransferScreen> createState() => _TransferScreenState();
}

class _TransferScreenState extends ConsumerState<TransferScreen>
    with SingleTickerProviderStateMixin {
  final _reason = TextEditingController(text: 'Interstore transfer to Store');
  final _order = TextEditingController();
  final _remarks = TextEditingController();
  final _lines = <_TransferLine>[];
  List<Json> _stores = [];
  List<Json> _transfers = [];
  Timer? _timer;
  late final TabController _tabs;
  String? _toStore;
  String? _editingId;
  String? _editingNo;
  DateTime _postingDate = DateTime.now();
  DateTime _documentDate = DateTime.now();
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  String get _storeId =>
      ref.read(authControllerProvider).user?['store_id']?.toString() ?? '';

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _initialize();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tabs.dispose();
    _reason.dispose();
    _order.dispose();
    _remarks.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/stores/map');
      if (mounted) {
        setState(() {
          _stores = asJsonList(
            response.data,
          ).where((store) => store['is_warehouse'] != true).toList();
        });
      }
      if (mounted) await _refresh();
    } on DioException catch (error) {
      if (mounted) setState(() => _loadError = apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/transfers',
            queryParameters: {'ebt_only': 'true'},
          );
      if (mounted) {
        setState(() {
          _transfers = asJsonList(response.data);
          _loadError = null;
        });
      }
    } on DioException catch (error) {
      if (mounted) setState(() => _loadError = apiError(error));
    }
  }

  void _notice(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _reset() {
    for (final line in _lines) {
      line.dispose();
    }
    _lines.clear();
    _editingId = null;
    _editingNo = null;
    _toStore = null;
    _reason.text = 'Interstore transfer to Store';
    _order.clear();
    _remarks.clear();
    _postingDate = DateTime.now();
    _documentDate = DateTime.now();
  }

  void _edit(Json transfer) {
    setState(() {
      _reset();
      _editingId = textOf(transfer, 'id');
      _editingNo = textOf(transfer, 'doc_no');
      _toStore = textOf(transfer, 'to_store_id');
      _reason.text = textOf(transfer, 'reason');
      _order.text = textOf(transfer, 'order_no');
      _remarks.text = textOf(transfer, 'remarks');
      _postingDate =
          DateTime.tryParse(textOf(transfer, 'posting_date')) ?? DateTime.now();
      _documentDate =
          DateTime.tryParse(textOf(transfer, 'document_date')) ??
          DateTime.now();
      for (final item in asJsonList(transfer['items'])) {
        final product = <String, dynamic>{
          'id': item['product_id'],
          'plu': item['plu'],
          'name': item['product_name_snapshot'] ?? item['product_name'],
          'uom': item['package_uom'],
          'retail_unit': item['retail_uom'],
          'qty_per_uom': item['qty_per_uom'],
        };
        _lines.add(
          _TransferLine(
            product,
            quantity: numberOf(item, 'qty'),
            price: numberOf(item, 'unit_price'),
          ),
        );
      }
    });
    _tabs.animateTo(2);
  }

  Future<void> _chooseProduct() async {
    final product = await showDialog<Json>(
      context: context,
      builder: (_) => const _ProductPicker(),
    );
    if (product == null || !mounted) return;
    if (_lines.any((line) => line.product['id'] == product['id'])) {
      _notice('Sản phẩm đã có trong phiếu.');
      return;
    }
    setState(() => _lines.add(_TransferLine(product)));
  }

  Future<void> _save() async {
    if (_toStore == null || _lines.isEmpty || _reason.text.trim().isEmpty) {
      _notice('Chọn cửa hàng nhận, lý do và ít nhất một sản phẩm.');
      return;
    }
    final items = <Json>[];
    for (final line in _lines) {
      final quantity = double.tryParse(line.quantity.text);
      final price = double.tryParse(line.price.text);
      if (quantity == null ||
          !quantity.isFinite ||
          quantity <= 0 ||
          price == null ||
          !price.isFinite ||
          price < 0) {
        _notice('Kiểm tra số lượng và giá của từng sản phẩm.');
        return;
      }
      items.add({
        'product_id': line.product['id'],
        'qty': quantity,
        'unit_price': price,
      });
    }
    setState(() => _saving = true);
    try {
      final api = ref.read(apiClientProvider).dio;
      final data = {
        'to_store_id': _toStore,
        'reason': _reason.text.trim(),
        'posting_date': _isoDate(_postingDate),
        'document_date': _isoDate(_documentDate),
        'order_no': _order.text.trim(),
        'remarks': _remarks.text.trim(),
        'items': items,
      };
      if (_editingId == null) {
        await api.post<Json>('/api/transfers/drafts', data: data);
      } else {
        await api.patch<Json>('/api/transfers/drafts/$_editingId', data: data);
      }
      if (!mounted) return;
      setState(_reset);
      await _refresh();
      if (mounted) {
        _notice('Đã lưu phiếu nháp. Tồn kho chưa thay đổi.');
        _tabs.animateTo(1);
      }
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _action(Json transfer, {required bool accept}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(accept ? 'Nhận điều chuyển?' : 'Hủy phiếu nháp?'),
        content: Text(
          accept
              ? 'Add sẽ chuyển tồn kho ngay và khóa phiếu. Hãy xác nhận số lượng đã kiểm đếm.'
              : 'Phiếu nháp sẽ bị hủy và không làm thay đổi tồn kho.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Quay lại'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(accept ? 'Add' : 'Hủy phiếu'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _saving) return;
    setState(() => _saving = true);
    try {
      final api = ref.read(apiClientProvider).dio;
      final id = textOf(transfer, 'id');
      if (accept) {
        await api.post<Json>('/api/transfers/drafts/$id/add');
      } else {
        await api.delete<Json>('/api/transfers/drafts/$id');
      }
      await _refresh();
      if (mounted) {
        _notice(accept ? 'Đã nhận điều chuyển.' : 'Đã hủy phiếu nháp.');
      }
    } on DioException catch (error) {
      if (mounted) {
        _notice(apiError(error));
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _date(bool posting) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: posting ? _postingDate : _documentDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (selected != null) {
      setState(() {
        if (posting) {
          _postingDate = selected;
        } else {
          _documentDate = selected;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final incoming = _transfers
        .where(
          (transfer) =>
              textOf(transfer, 'status') == 'DRAFT' &&
              textOf(transfer, 'to_store_id') == _storeId,
        )
        .toList();
    final sent = _transfers
        .where(
          (transfer) =>
              textOf(transfer, 'from_store_id') == _storeId &&
              [
                'DRAFT',
                'POSTED',
                'CANCELLED',
              ].contains(textOf(transfer, 'status')),
        )
        .toList();
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeading(
            title: 'Điều chuyển',
            subtitle:
                'Phiếu nháp do cửa hàng gửi quản lý; chỉ chuyển tồn khi cửa hàng nhận Add.',
          ),
          if (_loadError != null)
            MaterialBanner(
              content: Text('Không tải được dữ liệu: $_loadError'),
              actions: [
                TextButton(
                  onPressed: _initialize,
                  child: const Text('Thử lại'),
                ),
              ],
            ),
          Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: _tabs,
                  isScrollable: true,
                  tabs: [
                    Tab(text: 'Chờ nhận (${incoming.length})'),
                    const Tab(text: 'Draft đã gửi'),
                    Tab(text: _editingId == null ? 'Tạo phiếu' : 'Sửa phiếu'),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Làm mới',
                onPressed: _refresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabs,
                    children: [
                      _list(incoming, incoming: true),
                      _list(sent, incoming: false),
                      _form(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _list(List<Json> entries, {required bool incoming}) {
    if (entries.isEmpty) {
      return Center(
        child: Text(
          incoming ? 'Không có phiếu chờ nhận.' : 'Chưa có phiếu điều chuyển.',
        ),
      );
    }
    return ListView.builder(
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final draft = textOf(entry, 'status') == 'DRAFT';
        return Card(
          child: ExpansionTile(
            title: Text(
              '${textOf(entry, 'doc_no')} · ${textOf(entry, 'status')}',
            ),
            subtitle: Text(
              '${textOf(entry, 'from_store_code')} → ${textOf(entry, 'to_store_code')} · ${money(numberOf(entry, 'total_amount'))}',
            ),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '${textOf(entry, 'reason')} · ${textOf(entry, 'remarks')}\n'
                    'Posting: ${formatDateVn(textOf(entry, 'posting_date'))} · '
                    'Document: ${formatDateVn(textOf(entry, 'document_date'))}',
                  ),
                ),
              ),
              for (final line in asJsonList(entry['items']))
                ListTile(
                  dense: true,
                  title: Text(
                    '${textOf(line, 'plu')} · ${textOf(line, 'product_name_snapshot', textOf(line, 'product_name'))}',
                  ),
                  subtitle: Text(
                    '${textOf(line, 'qty')} ${textOf(line, 'retail_uom')} × ${money(numberOf(line, 'unit_price'))}',
                  ),
                  trailing: Text(money(numberOf(line, 'line_total'))),
                ),
              if (draft)
                OverflowBar(
                  children: incoming
                      ? [
                          const Text(
                            'Chỉ xem · Liên hệ cửa hàng gửi nếu sai lệch',
                          ),
                          FilledButton(
                            onPressed: _saving
                                ? null
                                : () => _action(entry, accept: true),
                            child: const Text('Add'),
                          ),
                        ]
                      : [
                          TextButton(
                            onPressed: _saving
                                ? null
                                : () => _action(entry, accept: false),
                            child: const Text('Hủy phiếu'),
                          ),
                          FilledButton.tonal(
                            onPressed: _saving ? null : () => _edit(entry),
                            child: const Text('Update Draft'),
                          ),
                        ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _form() {
    final total = _lines.fold<double>(
      0,
      (sum, line) =>
          sum +
          (double.tryParse(line.quantity.text) ?? 0) *
              (double.tryParse(line.price.text) ?? 0),
    );
    return ListView(
      padding: const EdgeInsets.only(top: 16),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: 150,
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'No.'),
                child: Text(_editingNo ?? 'Tự sinh'),
              ),
            ),
            const SizedBox(
              width: 120,
              child: InputDecorator(
                decoration: InputDecoration(labelText: 'Status'),
                child: Text('DRAFT'),
              ),
            ),
            SizedBox(
              width: 260,
              child: InputDecorator(
                decoration: const InputDecoration(labelText: 'From Store'),
                child: Text(
                  '${ref.watch(authControllerProvider).user?['store_code'] ?? ''} · ${ref.watch(authControllerProvider).user?['store_name'] ?? ''}',
                ),
              ),
            ),
            SizedBox(
              width: 300,
              child: DropdownButtonFormField<String>(
                initialValue: _toStore,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'To Store'),
                items: [
                  for (final store in _stores.where(
                    (store) => textOf(store, 'id') != _storeId,
                  ))
                    DropdownMenuItem(
                      value: textOf(store, 'id'),
                      child: Text(
                        '${textOf(store, 'store_code').padLeft(5, '0')} · ${textOf(store, 'store_name')}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _editingId == null
                    ? (value) => setState(() => _toStore = value)
                    : null,
              ),
            ),
            SizedBox(
              width: 280,
              child: TextField(
                controller: _reason,
                decoration: const InputDecoration(labelText: 'Reason'),
              ),
            ),
            OutlinedButton(
              onPressed: () => _date(true),
              child: Text(
                'Posting Date: ${formatDateVn(_isoDate(_postingDate))}',
              ),
            ),
            OutlinedButton(
              onPressed: () => _date(false),
              child: Text(
                'Document Date: ${formatDateVn(_isoDate(_documentDate))}',
              ),
            ),
            SizedBox(
              width: 200,
              child: TextField(
                controller: _order,
                decoration: const InputDecoration(labelText: 'Order No.'),
              ),
            ),
            SizedBox(
              width: 260,
              child: TextField(
                controller: _remarks,
                decoration: const InputDecoration(labelText: 'Remarks'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                'Total Amount: ${money(total)}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            OutlinedButton.icon(
              onPressed: _chooseProduct,
              icon: const Icon(Icons.search),
              label: const Text('Chọn từ danh sách'),
            ),
          ],
        ),
        if (_lines.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text('Chưa có dòng hàng.'),
          ),
        for (final line in _lines)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${textOf(line.product, 'plu')} · ${textOf(line.product, 'name')}',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Xóa dòng',
                        onPressed: () => setState(() {
                          _lines.remove(line);
                          line.dispose();
                        }),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 145,
                        child: TextField(
                          controller: line.package,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText:
                                'Quantity (${textOf(line.product, 'uom')})',
                          ),
                          onChanged: (value) => setState(() {
                            final amount = double.tryParse(value);
                            if (amount != null) {
                              line.quantity.text =
                                  (amount * qtyPerUom(line.product))
                                      .toStringAsFixed(2);
                            }
                          }),
                        ),
                      ),
                      SizedBox(
                        width: 150,
                        child: TextField(
                          controller: line.quantity,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText:
                                'Quantity (I) · ${textOf(line.product, 'retail_unit')}',
                          ),
                          onChanged: (value) => setState(() {
                            final amount = double.tryParse(value);
                            if (amount != null) {
                              line.package.text =
                                  (amount / qtyPerUom(line.product))
                                      .toStringAsFixed(3);
                            }
                          }),
                        ),
                      ),
                      SizedBox(
                        width: 150,
                        child: TextField(
                          controller: line.price,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Price (I)',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      Text(
                        'Qty/UoM: ${qtyPerUom(line.product)} · Price: ${money((double.tryParse(line.price.text) ?? 0) * qtyPerUom(line.product))}',
                      ),
                      Text(
                        'Line Total: ${money((double.tryParse(line.quantity.text) ?? 0) * (double.tryParse(line.price.text) ?? 0))}',
                      ),
                      Text('Line Qty: ${line.quantity.text}'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(
                _editingId == null ? 'Save As Draft' : 'Update Draft',
              ),
            ),
            if (_editingId != null)
              TextButton(
                onPressed: () => setState(_reset),
                child: const Text('Hủy chỉnh sửa'),
              ),
          ],
        ),
      ],
    );
  }
}

class _ProductPicker extends ConsumerStatefulWidget {
  const _ProductPicker();

  @override
  ConsumerState<_ProductPicker> createState() => _ProductPickerState();
}

class _ProductPickerState extends ConsumerState<_ProductPicker> {
  final _find = TextEditingController();
  List<Json> _items = [];
  int _page = 0;
  bool _more = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<Json>(
            '/api/transfers/products',
            queryParameters: {'search': _find.text.trim(), 'page': _page},
          );
      final data = asJson(response.data);
      if (mounted) {
        setState(() {
          _items = asJsonList(data['items']);
          _more = data['has_more'] == true;
        });
      }
    } on DioException catch (error) {
      if (mounted) setState(() => _error = apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Chọn từ danh sách'),
    content: SizedBox(
      width: 650,
      height: 480,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _find,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Find'),
                  onSubmitted: (_) {
                    _page = 0;
                    _load();
                  },
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                onPressed: () {
                  _page = 0;
                  _load();
                },
                child: const Text('Filter'),
              ),
            ],
          ),
          const ListTile(
            dense: true,
            title: Text('Item Description'),
            trailing: Text('Item Code'),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text(_error!))
                : ListView.builder(
                    itemCount: _items.length,
                    itemBuilder: (context, index) {
                      final product = _items[index];
                      return ListTile(
                        title: Text(textOf(product, 'name')),
                        trailing: Text(textOf(product, 'plu')),
                        onTap: () => Navigator.pop(context, product),
                      );
                    },
                  ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _page == 0 || _loading
                    ? null
                    : () {
                        _page--;
                        _load();
                      },
                child: const Text('Trước'),
              ),
              Text('${_page + 1}'),
              TextButton(
                onPressed: !_more || _loading
                    ? null
                    : () {
                        _page++;
                        _load();
                      },
                child: const Text('Tiếp'),
              ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Đóng'),
      ),
    ],
  );
}
