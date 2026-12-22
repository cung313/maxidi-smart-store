import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/format.dart';
import '../core/widgets.dart';

class StoreCashRegisterScreen extends ConsumerStatefulWidget {
  const StoreCashRegisterScreen({super.key});

  @override
  ConsumerState<StoreCashRegisterScreen> createState() =>
      _StoreCashRegisterScreenState();
}

class _StoreCashRegisterScreenState
    extends ConsumerState<StoreCashRegisterScreen> {
  final _ending = TextEditingController();
  final _voucher = TextEditingController(text: '0');
  final _remarks = TextEditingController();
  Json? _summary;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _ending.dispose();
    _voucher.dispose();
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(apiClientProvider).dio;
    try {
      try {
        await api.post<Json>('/api/pos/registers/today/open');
      } on DioException catch (error) {
        if (error.response?.data is! Map ||
            (error.response!.data as Map)['code'] != 'REGISTER_CLOSED') {
          rethrow;
        }
      }
      final response = await api.get<Json>('/api/pos/registers/today');
      final summary = asJson(response.data);
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _voucher.text = numberOf(summary, 'voucher_total').toStringAsFixed(0);
        if (summary['ending_drawer_counted'] != null) {
          _ending.text = numberOf(
            summary,
            'ending_drawer_counted',
          ).toStringAsFixed(0);
        }
      });
    } on DioException catch (error) {
      if (mounted) setState(() => _error = apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _close() async {
    final counted = double.tryParse(_ending.text);
    final voucher = double.tryParse(_voucher.text);
    if (counted == null || counted < 0 || voucher == null || voucher < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nhập tiền đếm và voucher hợp lệ.')),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .post<Json>(
            '/api/pos/registers/today/close',
            data: {
              'ending_drawer_counted': counted,
              'voucher_total': voucher,
              if (_remarks.text.trim().isNotEmpty)
                'remarks': _remarks.text.trim(),
            },
          );
      if (mounted) await _reload();
    } on DioException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(apiError(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary ?? <String, dynamic>{};
    final closed = textOf(summary, 'status') == 'Closed';
    final cash = numberOf(summary, 'cash_sales_net');
    final qr = numberOf(summary, 'vietqr_sales_net');
    final discount = numberOf(summary, 'discount_total');
    final writeOff = numberOf(summary, 'write_off_total');
    final voucher = double.tryParse(_voucher.text) ?? 0;
    final gross = numberOf(summary, 'total_sales') + discount + voucher;
    final net = gross - discount - writeOff;
    final expected = numberOf(summary, 'expected_ending_cash');
    final counted = double.tryParse(_ending.text);
    final variance = counted == null ? null : counted - expected;
    final varianceLabel = variance == null
        ? 'Nhập tiền đếm cuối ca'
        : variance == 0
        ? 'Khớp 0 ₫'
        : variance < 0
        ? 'Thiếu ${money(variance)}'
        : 'Dư +${money(variance)}';
    final varianceColor = variance == null
        ? const Color(0xff475569)
        : variance == 0
        ? const Color(0xff15803d)
        : variance < 0
        ? const Color(0xffb91c1c)
        : const Color(0xffc2410c);

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        PageHeading(
          title: 'Kết ca & đối soát',
          subtitle: 'Doanh thu và tiền két trong ngày của cửa hàng.',
          trailing: IconButton(
            tooltip: 'Tải lại',
            onPressed: _busy ? null : _reload,
            icon: const Icon(Icons.refresh),
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          ListTile(
            title: Text(_error!),
            trailing: TextButton(
              onPressed: _reload,
              child: const Text('Thử lại'),
            ),
          )
        else if (_summary != null) ...[
          sectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Quỹ đầu ca: ${money(numberOf(summary, 'starting_drawer'))}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                const Text(
                  'PHYSICAL_POS: 1.500.000 ₫ mỗi máy theo cấu hình. '
                  'MOBILE_SIM: không gắn quỹ két.',
                ),
                Text(closed ? 'Trạng thái: Đã chốt' : 'Trạng thái: Đang mở'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          sectionCard(
            child: Column(
              children: [
                _line('1. Tiền mặt sau hoàn', money(cash)),
                _line(
                  'Hoàn tiền mặt hóa đơn ngày trước',
                  money(numberOf(summary, 'cash_refunds_previous_days')),
                ),
                _line('VietQR sau hoàn', money(qr)),
                _line(
                  'Hoàn VietQR hóa đơn ngày trước',
                  money(numberOf(summary, 'qr_refunds_previous_days')),
                ),
                _line(
                  'Số hóa đơn',
                  numberOf(summary, 'bill_count').toInt().toString(),
                ),
                _line('2. Doanh thu gộp', money(gross)),
                _line('Giảm giá', money(discount)),
                _line('Chi phí Write Off', money(writeOff)),
                _line('Doanh thu ròng', money(net), bold: true),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _voucher,
            enabled: !closed && !_busy,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Voucher (₫)'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ending,
            enabled: !closed && !_busy,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '3. Tiền mặt đếm cuối ca (₫)',
            ),
          ),
          const SizedBox(height: 8),
          _line('Két dự kiến · đầu ca + tiền mặt ròng', money(expected)),
          Align(
            alignment: Alignment.centerLeft,
            child: Chip(
              label: Text(
                varianceLabel,
                style: TextStyle(color: varianceColor),
              ),
              backgroundColor: varianceColor.withValues(alpha: .1),
              side: BorderSide.none,
            ),
          ),
          TextField(
            controller: _remarks,
            enabled: !closed && !_busy,
            decoration: const InputDecoration(labelText: 'Ghi chú'),
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: closed || _busy ? null : _close,
              icon: const Icon(Icons.lock_outline),
              label: Text(closed ? 'Đã chốt kết ca' : '4. Chốt kết ca'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _line(String label, String value, {bool bold = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Text(
          value,
          style: TextStyle(fontWeight: bold ? FontWeight.w700 : null),
        ),
      ],
    ),
  );
}
