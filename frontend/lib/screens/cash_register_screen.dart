import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/format.dart';
import '../core/widgets.dart';

String _dateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

class DailyCashRegisterScreen extends ConsumerStatefulWidget {
  const DailyCashRegisterScreen({super.key});

  @override
  ConsumerState<DailyCashRegisterScreen> createState() =>
      _DailyCashRegisterScreenState();
}

class _DailyCashRegisterScreenState
    extends ConsumerState<DailyCashRegisterScreen> {
  final _starting = TextEditingController(text: '3000000');
  final _ending = TextEditingController();
  final _qr = TextEditingController(text: '0');
  final _voucher = TextEditingController(text: '0');
  final _remarks = TextEditingController();
  DateTime _date = DateTime.now();
  List<Json> _rows = [];
  Json? _selected;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _starting.dispose();
    _ending.dispose();
    _qr.dispose();
    _voucher.dispose();
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/store-cash-registers');
      if (!mounted) return;
      setState(() {
        _rows = asJsonList(response.data);
        _selectDate(_date);
      });
    } on DioException catch (error) {
      if (mounted) setState(() => _error = apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _selectDate(DateTime date) {
    _date = date;
    final key = _dateKey(date);
    final matches = _rows.where(
      (row) => textOf(row, 'register_date').startsWith(key),
    );
    _selected = matches.isEmpty ? null : matches.first;
    final row = _selected;
    _starting.text = row == null ? '3000000' : textOf(row, 'starting_drawer');
    _ending.text = row == null ? '' : textOf(row, 'ending_drawer');
    _qr.text = row == null ? '0' : textOf(row, 'qr_pay_total');
    _voucher.text = row == null ? '0' : textOf(row, 'voucher_total');
    _remarks.text = row == null ? '' : textOf(row, 'remarks');
  }

  Future<void> _chooseDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (date != null) setState(() => _selectDate(date));
  }

  Future<void> _save({required bool close}) async {
    final starting = double.tryParse(_starting.text);
    final ending = _ending.text.trim().isEmpty
        ? null
        : double.tryParse(_ending.text);
    final qr = double.tryParse(_qr.text);
    final voucher = double.tryParse(_voucher.text);
    if (starting == null ||
        !starting.isFinite ||
        starting < 0 ||
        (_ending.text.trim().isNotEmpty &&
            (ending == null || !ending.isFinite || ending < 0)) ||
        qr == null ||
        !qr.isFinite ||
        qr < 0 ||
        voucher == null ||
        !voucher.isFinite ||
        voucher < 0 ||
        (close && ending == null)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Nhập các khoản tiền hợp lệ; cần tiền đếm cuối ngày để đóng két.',
          ),
        ),
      );
      return;
    }
    if (close) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Đóng két tiền?'),
          content: const Text('Két đã đóng không thể chỉnh sửa.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Quay lại'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Đóng két'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final api = ref.read(apiClientProvider).dio;
      final payload = {
        'register_date': _dateKey(_date),
        'starting_drawer': starting,
        'ending_drawer': ending,
        'qr_pay_total': qr,
        'voucher_total': voucher,
        'remarks': _remarks.text.trim(),
        'status': close ? 'Closed' : 'Open',
      };
      final id = _selected?['id'];
      if (id == null) {
        await api.post<Json>('/api/store-cash-registers', data: payload);
      } else {
        await api.put<Json>('/api/store-cash-registers/$id', data: payload);
      }
      if (!mounted) return;
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Đã lưu két tiền.')));
      }
    } on DioException catch (error) {
      if (mounted) setState(() => _error = apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final starting = double.tryParse(_starting.text);
    final ending = double.tryParse(_ending.text);
    final qr = double.tryParse(_qr.text);
    final voucher = double.tryParse(_voucher.text);
    final net = starting == null || ending == null ? null : ending - starting;
    final total = net == null || qr == null || voucher == null
        ? null
        : net + qr + voucher;
    final closed = _selected?['status'] == 'Closed';
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        PageHeading(
          title: 'Store Cash Registers',
          subtitle: 'Két tiền theo ngày; không thay thế đối soát POS.',
          trailing: IconButton(
            tooltip: 'Làm mới',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          MaterialBanner(
            content: Text(_error!),
            actions: [
              TextButton(onPressed: _load, child: const Text('Thử lại')),
            ],
          ),
        if (_selected?['has_source_conflict'] == true)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Có dữ liệu POS hoặc doanh thu khác cùng ngày. Báo cáo ưu tiên nguồn giao dịch để tránh cộng trùng; hãy đối chiếu trước khi sử dụng.',
            ),
          ),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _chooseDate,
              icon: const Icon(Icons.event),
              label: Text(formatDateVn(_dateKey(_date))),
            ),
            Text('No. ${textOf(_selected ?? {}, 'doc_no', 'Tự sinh')}'),
            Text('Status: ${textOf(_selected ?? {}, 'status', 'Open')}'),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _amountField('Starting Drawer', _starting, closed),
            _amountField('Ending Drawer', _ending, closed),
            _amountField('QR Pay', _qr, closed),
            _amountField('Voucher', _voucher, closed),
            SizedBox(
              width: 300,
              child: TextField(
                controller: _remarks,
                enabled: !closed && !_busy,
                decoration: const InputDecoration(labelText: 'Remarks'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          'Net Cash Receipt = Ending Drawer − Starting Drawer: ${net == null ? '—' : money(net)}',
        ),
        const SizedBox(height: 6),
        Text(
          'Total Sales = Net Cash Receipt + QR Pay + Voucher: ${total == null ? '—' : money(total)}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 16),
        if (!closed)
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _busy ? null : () => _save(close: false),
                child: const Text('Lưu két'),
              ),
              OutlinedButton(
                onPressed: _busy ? null : () => _save(close: true),
                child: const Text('Đóng két'),
              ),
            ],
          ),
        const SizedBox(height: 24),
        const Text(
          'Các ngày đã lưu',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        for (final row in _rows)
          ListTile(
            title: Text(
              '${formatDateVn(textOf(row, 'register_date'))} · ${textOf(row, 'doc_no', 'Không có số phiếu')}',
            ),
            subtitle: Text(
              '${textOf(row, 'status')} · ${row['total_sales'] == null ? '—' : money(numberOf(row, 'total_sales'))}',
            ),
            trailing: row['has_source_conflict'] == true
                ? const Icon(
                    Icons.warning_amber,
                    semanticLabel: 'Có nguồn dữ liệu trùng ngày',
                  )
                : null,
            onTap: () {
              final date = DateTime.tryParse(textOf(row, 'register_date'));
              if (date != null) setState(() => _selectDate(date));
            },
          ),
      ],
    );
  }

  Widget _amountField(
    String label,
    TextEditingController controller,
    bool closed,
  ) => SizedBox(
    width: 210,
    child: TextField(
      controller: controller,
      enabled: !closed && !_busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => setState(() {}),
    ),
  );
}
