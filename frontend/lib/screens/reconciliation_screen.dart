import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' show authControllerProvider;
import '../core/format.dart';
import '../core/widgets.dart';

String _dateToday() {
  final now = DateTime.now();
  return '${now.year.toString().padLeft(4, '0')}-'
      '${now.month.toString().padLeft(2, '0')}-'
      '${now.day.toString().padLeft(2, '0')}';
}

class StoreCashRegisterScreen extends ConsumerStatefulWidget {
  const StoreCashRegisterScreen({super.key});

  @override
  ConsumerState<StoreCashRegisterScreen> createState() =>
      _StoreCashRegisterScreenState();
}

class _StoreCashRegisterScreenState
    extends ConsumerState<StoreCashRegisterScreen> {
  final _starting = TextEditingController();
  final _ending = TextEditingController();
  final _voucher = TextEditingController();
  final _remarks = TextEditingController();
  Json? _revenue;
  List<Json> _sales = [];
  String? _salesError;
  String? _revenueError;
  bool _loading = false;
  bool _breakdownValid = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _starting.dispose();
    _ending.dispose();
    _voucher.dispose();
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _revenue = null;
      _sales = [];
      _breakdownValid = false;
      _revenueError = null;
      _salesError = null;
    });
    final api = ref.read(apiClientProvider).dio;
    final date = _dateToday();
    try {
      final response = await api.get<Json>(
        '/api/ms/revenue',
        queryParameters: {'from': date, 'to': date},
      );
      _revenue = asJson(response.data);
      _revenueError = null;
    } on DioException catch (error) {
      _revenue = null;
      _revenueError = apiError(error);
    }

    try {
      final response = await api.get<List<dynamic>>(
        '/api/ms/sales',
        queryParameters: {'from': date, 'to': date},
      );
      _sales = asJsonList(response.data);
      final validRows = _sales.every((sale) {
        final method = textOf(sale, 'payment_method');
        final amount = sale['total_amount'];
        return (method == 'CASH' || method == 'VIETQR') &&
            (amount is num ||
                double.tryParse(amount?.toString() ?? '') != null);
      });
      final salesTotal = _sales.fold<double>(
        0,
        (total, sale) => total + numberOf(sale, 'total_amount'),
      );
      final revenue = _revenue ?? <String, dynamic>{};
      _breakdownValid =
          _revenue != null &&
          validRows &&
          _sales.length == numberOf(revenue, 'order_count').toInt() &&
          (salesTotal - numberOf(revenue, 'total_revenue')).abs() < 1;
      _salesError = null;
    } on DioException catch (error) {
      _sales = [];
      _breakdownValid = false;
      _salesError = apiError(error);
    }
    if (mounted) setState(() => _loading = false);
  }

  double? _amount(TextEditingController controller) {
    if (controller.text.trim().isEmpty) return null;
    return double.tryParse(controller.text.trim());
  }

  double get _cash => _sales
      .where((sale) => textOf(sale, 'payment_method') == 'CASH')
      .fold(0, (total, sale) => total + numberOf(sale, 'total_amount'));

  double get _qr => _sales
      .where((sale) => textOf(sale, 'payment_method') == 'VIETQR')
      .fold(0, (total, sale) => total + numberOf(sale, 'total_amount'));

  double? get _netCash {
    final start = _amount(_starting);
    final end = _amount(_ending);
    if (start == null || end == null) return null;
    return end - start;
  }

  double? get _totalCollected {
    final net = _netCash;
    final voucher = _amount(_voucher) ?? 0;
    if (net == null || !_breakdownValid || _salesError != null) return null;
    return net + _qr + voucher;
  }

  double? get _variance {
    final total = _totalCollected;
    if (total == null || _revenue == null) return null;
    return total - numberOf(_revenue!, 'total_revenue');
  }

  Future<void> _preview() async {
    final auth = ref.read(authControllerProvider);
    final storeCode = auth.user?['store_code']?.toString();
    final storeName = auth.user?['store_name']?.toString();
    final variance = _variance;
    final receipt = [
      'MAXIDI · PHIẾU KẾT CA',
      'Cửa hàng: ${storeCode?.isNotEmpty == true ? storeCode : 'Không có trong hồ sơ'}'
          ' · ${storeName?.isNotEmpty == true ? storeName : 'Không có trong hồ sơ'}',
      'Ngày: ${formatDateVn(_dateToday())}',
      'Tiền đầu ca: ${_amount(_starting) == null ? '—' : money(_amount(_starting)!)}',
      'Tiền kiểm két cuối ca: ${_amount(_ending) == null ? '—' : money(_amount(_ending)!)}',
      'Tiền mặt thu ròng: ${_netCash == null ? '—' : money(_netCash!)}',
      'Tiền mặt POS (CASH): ${_breakdownValid ? money(_cash) : 'Không khả dụng'}',
      'VietQR: ${_breakdownValid ? money(_qr) : 'Không khả dụng'}',
      'Voucher: ${money(_amount(_voucher) ?? 0)}',
      'Tổng thực thu: ${_totalCollected == null ? 'Không khả dụng' : money(_totalCollected!)}',
      'Doanh thu POS: ${_revenue == null ? 'Không khả dụng' : money(numberOf(_revenue!, 'total_revenue'))}',
      'Số hóa đơn: ${_revenue == null ? 'Không khả dụng' : numberOf(_revenue!, 'order_count').toInt()}',
      'Chênh lệch két: ${variance == null ? 'Không khả dụng' : money(variance)}',
      if (_remarks.text.trim().isNotEmpty) 'Ghi chú: ${_remarks.text.trim()}',
    ].join('\n');
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Phiếu kết ca'),
        content: SizedBox(width: 440, child: SelectableText(receipt)),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: receipt));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Đã sao chép phiếu kết ca.')),
                );
              }
            },
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Sao chép'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final storeCode = auth.user?['store_code']?.toString();
    final storeName = auth.user?['store_name']?.toString();
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        PageHeading(
          title: 'Kết ca & đối soát doanh thu',
          subtitle: 'Đối chiếu két cửa hàng với doanh thu POS trong ngày.',
          trailing: IconButton(
            tooltip: 'Tải lại dữ liệu',
            onPressed: _loading ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ),
        sectionCard(
          child: Wrap(
            spacing: 28,
            runSpacing: 12,
            children: [
              _ReadOnlyValue(
                label: 'Store Code',
                value: storeCode?.isNotEmpty == true
                    ? storeCode!
                    : 'Không có trong hồ sơ tài khoản',
              ),
              _ReadOnlyValue(
                label: 'Store Name',
                value: storeName?.isNotEmpty == true
                    ? storeName!
                    : 'Không có trong hồ sơ tài khoản',
              ),
              _ReadOnlyValue(
                label: 'Ngày kết ca',
                value: formatDateVn(_dateToday()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_revenueError != null)
          _DataWarning(
            message: 'Không tải được doanh thu POS: $_revenueError',
            onRetry: _reload,
          )
        else
          sectionCard(
            child: Wrap(
              spacing: 28,
              runSpacing: 12,
              children: [
                _ReadOnlyValue(
                  label: 'Doanh thu POS hệ thống',
                  value: _revenue == null
                      ? 'Đang tải…'
                      : money(numberOf(_revenue!, 'total_revenue')),
                ),
                _ReadOnlyValue(
                  label: 'Tiền mặt CASH',
                  value: _salesError != null || !_breakdownValid
                      ? 'Không khả dụng'
                      : money(_cash),
                ),
                _ReadOnlyValue(
                  label: 'Thanh toán VIETQR',
                  value: _salesError != null || !_breakdownValid
                      ? 'Không khả dụng'
                      : money(_qr),
                ),
                _ReadOnlyValue(
                  label: 'Số hóa đơn',
                  value: _revenue == null
                      ? '—'
                      : numberOf(_revenue!, 'order_count').toInt().toString(),
                ),
              ],
            ),
          ),
        if (_salesError != null || !_breakdownValid)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _DataWarning(
              message:
                  _salesError ??
                  'Dữ liệu sales thiếu trường thanh toán hoặc không khớp tổng '
                      'doanh thu và số hóa đơn; không thể đối chiếu CASH/VIETQR.',
            ),
          ),
        const SizedBox(height: 18),
        Text('Thông tin két', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth > 720
                ? (constraints.maxWidth - 16) / 2
                : constraints.maxWidth;
            return Wrap(
              spacing: 16,
              runSpacing: 14,
              children: [
                SizedBox(
                  width: width,
                  child: _moneyInput(
                    controller: _starting,
                    label: 'Tiền đầu ca (Starting Drawer)',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _moneyInput(
                    controller: _ending,
                    label: 'Tiền kiểm két cuối ca (Ending Drawer)',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _moneyInput(controller: _voucher, label: 'Voucher'),
                ),
                SizedBox(
                  width: width,
                  child: TextField(
                    controller: _remarks,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Ghi chú (Remarks)',
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        sectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Đối soát', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 14),
              _SummaryLine(
                label: 'Tiền mặt thu ròng · Ending − Starting',
                value: _netCash == null
                    ? 'Nhập số tiền đầu và cuối ca'
                    : money(_netCash!),
              ),
              _SummaryLine(
                label: 'Tổng thực thu · Net Cash + QR Pay + Voucher',
                value: _totalCollected == null
                    ? 'Không khả dụng nếu thiếu payment breakdown'
                    : money(_totalCollected!),
              ),
              _SummaryLine(
                label: 'Chênh lệch két · Total − POS',
                value: _variance == null ? 'Không khả dụng' : money(_variance!),
                color: _variance == null
                    ? null
                    : _variance!.abs() < 1
                    ? const Color(0xff16804a)
                    : const Color(0xffb42318),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: _preview,
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Xem trước Phiếu Kết Ca'),
          ),
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }

  Widget _moneyInput({
    required TextEditingController controller,
    required String label,
  }) => TextField(
    controller: controller,
    onChanged: (_) => setState(() {}),
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
    ],
    decoration: InputDecoration(labelText: label),
  );
}

class _ReadOnlyValue extends StatelessWidget {
  const _ReadOnlyValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 240,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
      ],
    ),
  );
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({required this.label, required this.value, this.color});

  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(fontWeight: FontWeight.w700, color: color),
          ),
        ),
      ],
    ),
  );
}

class _DataWarning extends StatelessWidget {
  const _DataWarning({required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xfffff7e6),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: const Color(0xffffd17a)),
    ),
    child: Row(
      children: [
        const Icon(Icons.info_outline, color: Color(0xff8a5700)),
        const SizedBox(width: 10),
        Expanded(child: Text(message)),
        if (onRetry != null)
          TextButton(onPressed: onRetry, child: const Text('Thử lại')),
      ],
    ),
  );
}
