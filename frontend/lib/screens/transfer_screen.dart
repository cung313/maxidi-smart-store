import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/detail_dialog.dart';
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
  final _search = TextEditingController();
  final _lines = <_TransferLine>[];
  List<Json> _stores = [];
  List<Json> _transfers = [];
  Timer? _timer;
  Timer? _searchTimer;
  DateTime? _fromDate;
  DateTime? _toDate;
  String? _filterStatus;
  String? _filterFromStore;
  String? _filterToStore;
  int _refreshId = 0;
  int _page = 1;
  int _lastTab = 0;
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
    _tabs.addListener(_tabChanged);
    _initialize();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _searchTimer?.cancel();
    _tabs.removeListener(_tabChanged);
    _tabs.dispose();
    _search.dispose();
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
    final requestId = ++_refreshId;
    final incoming = _tabs.index == 0;
    final outgoing = _tabs.index == 1;
    if ((incoming && _filterToStore != null && _filterToStore != _storeId) ||
        (outgoing &&
            _filterFromStore != null &&
            _filterFromStore != _storeId) ||
        (incoming && _filterStatus != null && _filterStatus != 'DRAFT')) {
      if (mounted) {
        setState(() {
          _transfers = [];
          _loadError = null;
        });
      }
      return;
    }
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/transfers',
            queryParameters: {
              if (_search.text.trim().isNotEmpty) 'q': _search.text.trim(),
              if (_fromDate != null) 'from_date': _isoDate(_fromDate!),
              if (_toDate != null) 'to_date': _isoDate(_toDate!),
              if (incoming || _filterStatus != null)
                'status': incoming ? 'DRAFT' : _filterStatus,
              if (outgoing || _filterFromStore != null)
                'from_store_id': outgoing ? _storeId : _filterFromStore,
              if (incoming || _filterToStore != null)
                'to_store_id': incoming ? _storeId : _filterToStore,
              'page': _page,
              'limit': 50,
            },
          );
      if (mounted && requestId == _refreshId) {
        setState(() {
          _transfers = asJsonList(response.data);
          _loadError = null;
        });
      }
    } on DioException catch (error) {
      if (mounted && requestId == _refreshId) {
        setState(() => _loadError = apiError(error));
      }
    }
  }

  void _tabChanged() {
    if (!mounted) return;
    if (_lastTab != _tabs.index) {
      _lastTab = _tabs.index;
      if (_lastTab != 2) {
        _filterRefresh();
        return;
      }
    }
    setState(() {});
  }

  void _filterRefresh() {
    setState(() => _page = 1);
    _refresh();
  }

  Future<void> _filterDate(bool from) async {
    final now = DateTime.now().toUtc().add(const Duration(hours: 7));
    final date = await showDatePicker(
      context: context,
      initialDate: (from ? _fromDate : _toDate) ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (date == null || !mounted) return;
    setState(() {
      if (from) {
        _fromDate = date;
        if (_toDate != null && _toDate!.isBefore(date)) _toDate = date;
      } else {
        _toDate = date;
        if (_fromDate != null && _fromDate!.isAfter(date)) _fromDate = date;
      }
    });
    _filterRefresh();
  }

  void _quickDates(int days) {
    final now = DateTime.now().toUtc().add(const Duration(hours: 7));
    final today = DateTime(now.year, now.month, now.day);
    setState(() {
      _toDate = today;
      _fromDate = days == 0
          ? DateTime(today.year, today.month)
          : today.subtract(Duration(days: days - 1));
    });
    _filterRefresh();
  }

  Widget _filters() => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 250),
    child: SingleChildScrollView(
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 260,
            child: TextField(
              controller: _search,
              decoration: const InputDecoration(
                labelText: 'Tìm phiếu, cửa hàng, hàng hóa',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (_) {
                _searchTimer?.cancel();
                _searchTimer = Timer(
                  const Duration(milliseconds: 350),
                  _filterRefresh,
                );
              },
            ),
          ),
          OutlinedButton(
            onPressed: () => _filterDate(true),
            child: Text(
              'Từ ngày: ${_fromDate == null ? 'Tất cả' : formatDateVn(_isoDate(_fromDate!))}',
            ),
          ),
          OutlinedButton(
            onPressed: () => _filterDate(false),
            child: Text(
              'Đến ngày: ${_toDate == null ? 'Tất cả' : formatDateVn(_isoDate(_toDate!))}',
            ),
          ),
          for (final option in [
            (1, 'Hôm nay'),
            (7, '7 ngày'),
            (0, 'Tháng này'),
          ])
            TextButton(
              onPressed: () => _quickDates(option.$1),
              child: Text(option.$2),
            ),
          SizedBox(
            width: 145,
            child: DropdownButtonFormField<String>(
              initialValue: _filterStatus,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Trạng thái'),
              items: [
                const DropdownMenuItem(value: null, child: Text('Tất cả')),
                for (final value in ['DRAFT', 'PENDING', 'POSTED', 'CANCELLED'])
                  DropdownMenuItem(value: value, child: Text(value)),
              ],
              onChanged: (value) {
                setState(() => _filterStatus = value);
                _filterRefresh();
              },
            ),
          ),
          for (final sender in [true, false])
            SizedBox(
              width: 190,
              child: DropdownButtonFormField<String>(
                initialValue: sender ? _filterFromStore : _filterToStore,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: sender ? 'Cửa hàng gửi' : 'Cửa hàng nhận',
                ),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Tất cả')),
                  for (final store in _stores)
                    DropdownMenuItem(
                      value: textOf(store, 'id'),
                      child: Text(
                        '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) {
                  setState(() {
                    if (sender) {
                      _filterFromStore = value;
                    } else {
                      _filterToStore = value;
                    }
                  });
                  _filterRefresh();
                },
              ),
            ),
          TextButton(
            onPressed: () {
              _searchTimer?.cancel();
              setState(() {
                _search.clear();
                _fromDate = null;
                _toDate = null;
                _filterStatus = null;
                _filterFromStore = null;
                _filterToStore = null;
              });
              _filterRefresh();
            },
            child: const Text('Xóa lọc'),
          ),
        ],
      ),
    ),
  );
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
                'PENDING',
                'POSTED',
                'CANCELLED',
                'APPROVED',
                'IN_TRANSIT',
                'RECEIVED',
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
                    const Tab(text: 'Phiếu đã gửi'),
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
          if (_tabs.index != 2) _filters(),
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
          if (_tabs.index != 2)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _page > 1
                      ? () {
                          setState(() => _page--);
                          _refresh();
                        }
                      : null,
                  child: const Text('Trang trước'),
                ),
                Text('Trang $_page'),
                TextButton(
                  onPressed: _transfers.length == 50
                      ? () {
                          setState(() => _page++);
                          _refresh();
                        }
                      : null,
                  child: const Text('Trang sau'),
                ),
              ],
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
            title: Text(textOf(entry, 'doc_no')),
            subtitle: Text(
              '${textOf(entry, 'from_store_code')} → ${textOf(entry, 'to_store_code')} · ${formatDateVn(textOf(entry, 'posting_date', textOf(entry, 'created_at')))} · ${moneyOrDash(entry, 'total_amount')} · ${asJsonList(entry['items']).length} dòng',
            ),
            leading: StatusBadge(textOf(entry, 'status')),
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
                    '${textOf(line, 'qty')} ${textOf(line, 'retail_uom')} × ${moneyOrDash(line, 'unit_price')}',
                  ),
                  trailing: Text(moneyOrDash(line, 'line_total')),
                ),
              TextButton(
                onPressed: () => _details(entry),
                child: const Text('Xem chi tiết'),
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

  void _details(Json entry) {
    showDialog<void>(
      context: context,
      builder: (context) => DetailDialog(
        title: 'Phiếu ${textOf(entry, 'doc_no')}',
        status: textOf(entry, 'status'),
        metadata: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${textOf(entry, 'from_store_code')} · ${textOf(entry, 'from_store_name')} → ${textOf(entry, 'to_store_code')} · ${textOf(entry, 'to_store_name')}',
            ),
            Text(
              'Ngày: ${formatDateVn(textOf(entry, 'posting_date', textOf(entry, 'created_at')))}',
            ),
            Text(textOf(entry, 'reason')),
            if (textOf(entry, 'remarks').isNotEmpty)
              Text(textOf(entry, 'remarks')),
            Text('Tổng: ${moneyOrDash(entry, 'total_amount')}'),
          ],
        ),
        children: [
          for (final line in asJsonList(entry['items']))
            ListTile(
              title: Text(
                '${textOf(line, 'plu')} · ${textOf(line, 'product_name_snapshot', textOf(line, 'product_name'))}',
              ),
              subtitle: Text(
                '${numberOf(line, 'qty')} ${textOf(line, 'retail_uom')} × ${moneyOrDash(line, 'unit_price')}',
              ),
              trailing: Text(
                moneyOrDash(line, 'line_total'),
                textAlign: TextAlign.right,
              ),
            ),
        ],
      ),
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
