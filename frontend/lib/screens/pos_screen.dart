import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/barcode.dart';
import '../core/format.dart';
import '../core/widgets.dart';

class PosScreen extends ConsumerStatefulWidget {
  const PosScreen({super.key});

  @override
  ConsumerState<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends ConsumerState<PosScreen> {
  final _search = TextEditingController();
  final _discount = TextEditingController(text: '0');
  final _cashReceived = TextEditingController();
  final _scannerFocus = FocusNode(debugLabel: 'Barcode scanner');
  final _scanBuffer = StringBuffer();
  Timer? _searchTimer;
  String? _dispo;
  int _tab = 0;
  String _payment = 'CASH';
  bool _loading = false;
  List<Json> _products = [];
  List<Json> _transactions = [];
  final Map<String, _PosCartLine> _cart = {};
  Json? _summary;

  @override
  void initState() {
    super.initState();
    _loadProducts();
    _refreshSummary();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scannerFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _discount.dispose();
    _cashReceived.dispose();
    _scannerFocus.dispose();
    _searchTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadProducts({String? search, String? dispo}) async {
    final filterDispo = dispo ?? _dispo;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/pos/products',
            queryParameters: {
              if ((search ?? _search.text).trim().isNotEmpty)
                'search': (search ?? _search.text).trim(),
              if (filterDispo != null && filterDispo.isNotEmpty)
                'dispo_code': filterDispo,
            },
          );
      if (mounted) setState(() => _products = asJsonList(response.data));
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  Future<void> _lookup(String code, {required String mode}) async {
    final value = code.trim();
    if (value.isEmpty) return;
    final weighted = parseWeightedEan(value);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/pos/products/lookup',
            queryParameters: {'q': value},
          );
      final found = asJsonList(response.data);
      if (found.isEmpty) {
        await _loadProducts(search: value);
        _notice('Không tìm thấy sản phẩm phù hợp.');
        return;
      }
      final product = found.first;
      final qty = numberOf(product, 'weighed_qty', weighted?.quantity ?? 1);
      await _addToCart(
        product,
        quantity: qty > 0 ? qty : 1,
        mode: weighted != null ? 'WEIGHT_TAG' : mode,
      );
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  Future<void> _addToCart(
    Json product, {
    double quantity = 1,
    String mode = 'PLU',
  }) async {
    final id = textOf(product, 'id');
    final stock = numberOf(product, 'current_qty');
    if (id.isEmpty) return;
    final existing = _cart[id];
    final newQty = (existing?.quantity ?? 0) + quantity;
    if (stock <= 0 || newQty > stock) {
      _notice('Tồn kệ không đủ. Hiện còn ${stock.toStringAsFixed(3)}.');
      return;
    }
    double price = existing?.unitPrice ?? numberOf(product, 'selling_price');
    if (existing == null && (product['missing_price'] == true || price <= 0)) {
      final controller = TextEditingController();
      final entered = await showDialog<double>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Nhập giá bán · ${textOf(product, 'plu')}'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Giá bán (đồng)',
              suffixText: '₫',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () {
                final value = double.tryParse(controller.text);
                Navigator.pop(
                  context,
                  value != null && value > 0 ? value : null,
                );
              },
              child: const Text('Thêm vào giỏ'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (entered == null) return;
      price = entered;
    }
    if (!mounted) return;
    setState(() {
      _cart[id] = _PosCartLine(
        product: product,
        quantity: newQty,
        unitPrice: price,
        scanMode: mode,
      );
    });
  }

  void _onScanKey(KeyEvent event) {
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.enter) {
      final scanned = _scanBuffer.toString();
      _scanBuffer.clear();
      if (scanned.trim().isNotEmpty) {
        unawaited(_lookup(scanned, mode: 'HID_SCANNER'));
      }
      return;
    }
    if (event is KeyDownEvent && event.character != null) {
      _scanBuffer.write(event.character);
    }
  }

  Future<void> _openCamera() async {
    if (!kIsWeb &&
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      _notice('Quét camera được hỗ trợ trên Web và Android/iOS.');
      return;
    }
    final code = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .72,
        child: MobileScanner(
          onDetect: (capture) {
            final value = capture.barcodes
                .map((barcode) => barcode.rawValue)
                .whereType<String>()
                .firstOrNull;
            if (value != null && context.mounted) {
              Navigator.of(context).pop(value);
            }
          },
        ),
      ),
    );
    if (code != null && mounted) await _lookup(code, mode: 'BARCODE');
  }

  double get _subtotal =>
      _cart.values.fold(0, (sum, line) => sum + line.unitPrice * line.quantity);

  double get _discountValue => double.tryParse(_discount.text) ?? 0;

  double get _cashTotal {
    final discounted = math.max(0.0, _subtotal - _discountValue);
    final remainder = discounted % 1000;
    return discounted - remainder + (remainder >= 500 ? 1000 : 0);
  }

  Future<void> _refreshSummary() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<Json>('/api/pos/summary/today');
      if (mounted) setState(() => _summary = asJson(response.data));
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  Future<void> _loadTransactions() async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>(
            '/api/pos/transactions',
            queryParameters: {'limit': 100},
          );
      if (mounted) setState(() => _transactions = asJsonList(response.data));
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty || _loading) return;
    final discount = _discountValue;
    final cash = double.tryParse(_cashReceived.text) ?? _cashTotal;
    setState(() => _loading = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/pos/checkout',
            data: {
              'payment_method': _payment,
              'pos_terminal': 'POS 1',
              'discount_amount': discount,
              if (_payment == 'CASH') 'cash_received': cash,
              'items': _cart.values
                  .map(
                    (line) => {
                      'product_id': textOf(line.product, 'id'),
                      'qty': line.quantity,
                      'unit_price': line.unitPrice,
                    },
                  )
                  .toList(),
            },
          );
      final receipt = asJson(response.data);
      setState(() {
        _cart.clear();
        _discount.text = '0';
        _cashReceived.clear();
      });
      await _loadProducts();
      await _refreshSummary();
      if (receipt['payment_status'] == 'PENDING') {
        await _showPendingQr(receipt);
      } else {
        await _showReceipt(receipt);
      }
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showPendingQr(Json transaction) async {
    final configured = transaction['vietqr_configured'] == true;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Thanh toán VietQR'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Hóa đơn ${textOf(transaction, 'tx_number')}'),
              const SizedBox(height: 8),
              Text(money(numberOf(transaction, 'total_amount'))),
              const SizedBox(height: 14),
              if (configured && transaction['vietqr_image_url'] is String)
                Image.network(
                  textOf(transaction, 'vietqr_image_url'),
                  width: 220,
                  height: 220,
                  errorBuilder: (_, _, _) =>
                      const Text('Không tải được mã QR.'),
                )
              else
                const Text(
                  'Chưa cấu hình VietQR. Giao dịch vẫn đang chờ xác nhận.',
                ),
              const SizedBox(height: 8),
              const Text(
                'Sau khi kiểm tra giao dịch ngân hàng, xác nhận đã nhận tiền tại đây.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Để sau'),
          ),
          FilledButton.icon(
            onPressed: configured ? () => Navigator.pop(context, true) : null,
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Đã nhận tiền'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _confirmTransfer(transaction);
  }

  Future<void> _confirmTransfer(Json transaction) async {
    setState(() => _loading = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/pos/transactions/${textOf(transaction, 'id')}/confirm-transfer',
          );
      if (mounted) {
        _notice('Đã xác nhận thanh toán VietQR.');
        await _showReceipt({...transaction, 'payment_status': 'PAID'});
      }
      await _loadTransactions();
      await _refreshSummary();
      await _loadProducts();
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _showReceipt(Json receipt) async {
    final auth = ref.read(authControllerProvider);
    final storeCode = textOf(
      auth.user ?? {},
      'store_code',
      textOf(receipt, 'store_id'),
    );
    final storeName = textOf(auth.user ?? {}, 'store_name');
    final items = receipt['items'] is List
        ? asJsonList(receipt['items'])
        : <Json>[];
    final text = StringBuffer()
      ..writeln('!M MAXIDI')
      ..writeln('$storeCode · $storeName')
      ..writeln('POS 1')
      ..writeln('Hóa đơn: ${textOf(receipt, 'tx_number')}')
      ..writeln('--------------------------------');
    for (final item in items) {
      final name = textOf(item, 'productName', textOf(item, 'product_name'));
      final quantity = numberOf(item, 'qty');
      final unitPrice = numberOf(
        item,
        'unitPrice',
        numberOf(item, 'unit_price'),
      );
      final lineTotal = numberOf(
        item,
        'lineTotal',
        numberOf(item, 'line_total'),
      );
      text.writeln(
        '$name  ${quantity.toStringAsFixed(3)} × ${money(unitPrice)}',
      );
      text.writeln('  ${money(lineTotal)}');
    }
    text
      ..writeln('--------------------------------')
      ..writeln('VAT V08: ${money(numberOf(receipt, 'vat_amount'))}')
      ..writeln('Làm tròn: ${money(numberOf(receipt, 'rounding_diff'))}')
      ..writeln('Tổng: ${money(numberOf(receipt, 'total_amount'))}')
      ..writeln('Đã nhận: ${money(numberOf(receipt, 'cash_received'))}')
      ..writeln('Tiền thối: ${money(numberOf(receipt, 'change_amount'))}')
      ..writeln(
        'Thanh toán: ${textOf(receipt, 'payment_method')} · ${textOf(receipt, 'payment_status')}',
      );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hóa đơn MAXIDI'),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(child: SelectableText(text.toString())),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hoàn tất'),
          ),
        ],
      ),
    );
  }

  Future<void> _refundItem(Json transaction, Json item) async {
    final remaining = numberOf(item, 'qty') - numberOf(item, 'refunded_qty');
    if (remaining <= 0) return;
    final controller = TextEditingController(text: remaining.toString());
    final qty = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hoàn hàng'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Số lượng (còn $remaining)'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, double.tryParse(controller.text)),
            child: const Text('Xác nhận hoàn'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (qty == null || qty <= 0 || qty > remaining || !mounted) return;
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/pos/transactions/${textOf(transaction, 'id')}/refund',
            data: {
              'items': [
                {'item_id': textOf(item, 'id'), 'qty': qty},
              ],
            },
          );
      _notice(
        'Đã hoàn ${qty.toStringAsFixed(3)} ${textOf(item, 'product_name')}.',
      );
      await _loadTransactions();
      await _refreshSummary();
      await _loadProducts();
    } on DioException catch (error) {
      if (mounted) _notice(apiError(error));
    }
  }

  void _notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => KeyboardListener(
    focusNode: _scannerFocus,
    onKeyEvent: _onScanKey,
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageHeading(
            title: 'Bán hàng POS',
            subtitle: 'Quét mã, quản lý ca và xử lý hoàn hàng tại quầy.',
          ),
          Wrap(
            spacing: 8,
            children: [
              _tabButton('Bán hàng', 0),
              _tabButton('Doanh thu ca', 1),
              _tabButton('Hóa đơn & hoàn hàng', 2),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: switch (_tab) {
              1 => _shiftView(),
              2 => _refundView(),
              _ => _checkoutView(),
            },
          ),
        ],
      ),
    ),
  );

  Widget _tabButton(String title, int value) => ChoiceChip(
    label: Text(title),
    selected: _tab == value,
    onSelected: (_) {
      setState(() => _tab = value);
      if (value == 1) _refreshSummary();
      if (value == 2) _loadTransactions();
      if (value == 0) _scannerFocus.requestFocus();
    },
  );

  Widget _checkoutView() => Column(
    children: [
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              onChanged: (_) {
                _searchTimer?.cancel();
                _searchTimer = Timer(
                  const Duration(milliseconds: 350),
                  () => _loadProducts(),
                );
              },
              onSubmitted: (value) => _lookup(value, mode: 'PLU'),
              decoration: InputDecoration(
                hintText: 'Quét mã vạch hoặc tìm PLU / tên sản phẩm',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'Quét bằng camera',
                  onPressed: _openCamera,
                  icon: const Icon(Icons.qr_code_scanner),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _openCamera,
            icon: const Icon(Icons.photo_camera_outlined),
            label: const Text('Camera'),
          ),
        ],
      ),
      const SizedBox(height: 10),
      Expanded(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final products = _productPicker();
            final cart = _cartPanel();
            if (constraints.maxWidth > 900) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 6, child: products),
                  const SizedBox(width: 14),
                  Expanded(flex: 4, child: cart),
                ],
              );
            }
            return Column(
              children: [
                Expanded(flex: 5, child: products),
                const SizedBox(height: 8),
                Expanded(flex: 5, child: cart),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget _productPicker() {
    final categories =
        _products
            .map((product) => textOf(product, 'dispo_code'))
            .where((code) => code.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return Column(
      children: [
        SizedBox(
          height: 40,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: const Text('Tất cả'),
                  selected: _dispo == null,
                  onSelected: (_) {
                    setState(() => _dispo = null);
                    _loadProducts(dispo: '');
                  },
                ),
              ),
              for (final code in categories)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('Dispo $code'),
                    selected: _dispo == code,
                    onSelected: (_) {
                      setState(() => _dispo = code);
                      _loadProducts(dispo: code);
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _products.isEmpty
              ? const Center(child: Text('Nhập PLU hoặc tên để tìm sản phẩm.'))
              : GridView.builder(
                  itemCount: _products.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: MediaQuery.sizeOf(context).width > 1100
                        ? 3
                        : MediaQuery.sizeOf(context).width > 700
                        ? 2
                        : 1,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 2.8,
                  ),
                  itemBuilder: (context, index) {
                    final product = _products[index];
                    final missing = product['missing_price'] == true;
                    return Card(
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => _addToCart(product),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                '${textOf(product, 'plu')} · ${textOf(product, 'name')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                '${missing ? 'Chưa có giá · nhập thủ công' : money(numberOf(product, 'selling_price'))} · Còn ${numberOf(product, 'current_qty')}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _cartPanel() => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Giỏ hàng',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
              const Chip(label: Text('Đầu ca 3.000.000 ₫')),
            ],
          ),
          const Divider(height: 18),
          Expanded(
            child: _cart.isEmpty
                ? const Center(
                    child: Text('Quét hoặc chọn sản phẩm để bắt đầu.'),
                  )
                : ListView(
                    children: [
                      for (final entry in _cart.entries)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            textOf(entry.value.product, 'name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${entry.value.quantity} × ${money(entry.value.unitPrice)}',
                          ),
                          trailing: IconButton(
                            onPressed: () =>
                                setState(() => _cart.remove(entry.key)),
                            icon: const Icon(Icons.close),
                          ),
                        ),
                    ],
                  ),
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _discount,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Giảm giá (₫)'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _cashReceived,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Khách đưa (₫)'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Tiền mặt'),
                selected: _payment == 'CASH',
                onSelected: (_) => setState(() => _payment = 'CASH'),
              ),
              ChoiceChip(
                label: const Text('VietQR'),
                selected: _payment == 'VIETQR',
                onSelected: (_) => setState(() => _payment = 'VIETQR'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('Tạm tính: ${money(_subtotal)} · VAT V08 đã gồm trong giá'),
          Text('Giảm giá: ${money(_discountValue)}'),
          Text(
            'Thanh toán: ${money(_payment == 'CASH' ? _cashTotal : math.max(0, _subtotal - _discountValue))}',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _loading || _cart.isEmpty ? null : _checkout,
            icon: _loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.payments_outlined),
            label: Text(
              _payment == 'CASH' ? 'Thanh toán tiền mặt' : 'Tạo mã VietQR',
            ),
          ),
        ],
      ),
    ),
  );

  Widget _shiftView() {
    final summary = _summary ?? {};
    return ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        const Card(
          child: ListTile(
            leading: Icon(Icons.account_balance_wallet_outlined),
            title: Text('Tiền đầu ca'),
            trailing: Text(
              '3.000.000 ₫',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ),
        for (final entry in <(String, String)>[
          ('Doanh thu ca', money(numberOf(summary, 'total_sales'))),
          ('Số hóa đơn', numberOf(summary, 'bill_count').toInt().toString()),
          ('Tiền mặt', money(numberOf(summary, 'cash_total'))),
          ('VietQR', money(numberOf(summary, 'qr_total'))),
          ('Giảm giá', money(numberOf(summary, 'discount_total'))),
          (
            'Số lượng đã bán',
            numberOf(summary, 'items_sold_count').toInt().toString(),
          ),
          (
            'Giá trị giỏ trung bình',
            money(numberOf(summary, 'average_basket')),
          ),
          ('Trạng thái ca', textOf(summary, 'status', 'Open')),
        ])
          Card(
            child: ListTile(
              title: Text(entry.$1),
              trailing: Text(
                entry.$2,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: _refreshSummary,
            icon: const Icon(Icons.refresh),
            label: const Text('Làm mới'),
          ),
        ),
      ],
    );
  }

  Widget _refundView() => Column(
    children: [
      Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton.icon(
          onPressed: _loadTransactions,
          icon: const Icon(Icons.refresh),
          label: const Text('Làm mới hóa đơn'),
        ),
      ),
      Expanded(
        child: _transactions.isEmpty
            ? const Center(child: Text('Chưa có hóa đơn trong danh sách.'))
            : ListView.builder(
                itemCount: _transactions.length,
                itemBuilder: (context, index) {
                  final tx = _transactions[index];
                  final items = asJsonList(tx['items']);
                  final pending = textOf(tx, 'payment_status') == 'PENDING';
                  return Card(
                    child: ExpansionTile(
                      title: Text(
                        '${textOf(tx, 'tx_number')} · ${money(numberOf(tx, 'total_amount'))}',
                      ),
                      subtitle: Text(
                        '${textOf(tx, 'payment_method')} · ${textOf(tx, 'payment_status')} · ${textOf(tx, 'created_at')}',
                      ),
                      trailing: pending
                          ? IconButton(
                              tooltip: 'Xác nhận đã nhận VietQR',
                              onPressed: () => _showPendingQr(tx),
                              icon: const Icon(Icons.qr_code_2),
                            )
                          : null,
                      children: [
                        for (final item in items)
                          ListTile(
                            title: Text(
                              '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
                            ),
                            subtitle: Text(
                              '${numberOf(item, 'qty')} × ${money(numberOf(item, 'unit_price'))} · Đã hoàn ${numberOf(item, 'refunded_qty')}',
                            ),
                            trailing:
                                !pending &&
                                    textOf(tx, 'payment_status') != 'REFUNDED'
                                ? TextButton(
                                    onPressed: () => _refundItem(tx, item),
                                    child: const Text('Hoàn'),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  );
                },
              ),
      ),
    ],
  );
}

class _PosCartLine {
  const _PosCartLine({
    required this.product,
    required this.quantity,
    required this.unitPrice,
    required this.scanMode,
  });

  final Json product;
  final double quantity;
  final double unitPrice;
  final String scanMode;
}
