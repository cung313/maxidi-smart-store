import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_saver/file_saver.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/format.dart';
import '../core/detail_dialog.dart';
import '../core/widgets.dart';
import 'warehouse_order_details.dart';

void _adminNotice(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

String _dateValue(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

class AdminRevenueScreen extends ConsumerStatefulWidget {
  const AdminRevenueScreen({super.key});

  @override
  ConsumerState<AdminRevenueScreen> createState() => _AdminRevenueScreenState();
}

class _AdminRevenueScreenState extends ConsumerState<AdminRevenueScreen> {
  late DateTime _from;
  late DateTime _to;
  int? _presetDays = 1;
  bool _exporting = false;
  late Future<List<Object?>> _data;

  @override
  void initState() {
    super.initState();
    _from = DateTime.now();
    _to = DateTime.now();
    _data = _load();
  }

  Future<List<Object?>> _load() async {
    final api = ref.read(apiClientProvider).dio;
    final query = {'from': _dateValue(_from), 'to': _dateValue(_to)};
    final results = await Future.wait([
      api.get<Json>('/api/admin/revenue', queryParameters: query),
      api.get<List<dynamic>>(
        '/api/admin/revenue/by-store',
        queryParameters: query,
      ),
      api.get<List<dynamic>>(
        '/api/admin/revenue/top-products',
        queryParameters: query,
      ),
    ]);
    return results.map((response) => response.data).toList();
  }

  void _reload() => setState(() => _data = _load());

  void _setPreset(int days) {
    final today = DateTime.now();
    setState(() {
      _presetDays = days;
      _to = DateTime(today.year, today.month, today.day);
      _from = _to.subtract(Duration(days: days - 1));
      _data = _load();
    });
  }

  Future<void> _selectDate({required bool from}) async {
    final initial = from ? _from : _to;
    final selected = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (selected == null) return;
    setState(() {
      _presetDays = null;
      if (from) {
        _from = selected;
        if (_from.isAfter(_to)) _to = _from;
      } else {
        _to = selected;
        if (_to.isBefore(_from)) _from = _to;
      }
      _data = _load();
    });
  }

  Future<void> _export() async {
    setState(() => _exporting = true);
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<int>>(
            '/api/admin/revenue/export',
            queryParameters: {'from': _dateValue(_from), 'to': _dateValue(_to)},
            options: Options(responseType: ResponseType.bytes),
          );
      await FileSaver.instance.saveFile(
        name: 'maxidi-admin-revenue-${_dateValue(_from)}-${_dateValue(_to)}',
        bytes: Uint8List.fromList(response.data ?? const <int>[]),
        ext: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      if (mounted) _adminNotice(context, 'Đã xuất báo cáo Excel.');
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Object?>>(
    future: _data,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final totals = asJson(snapshot.data![0]);
      final stores = asJsonList(snapshot.data![1]);
      final products = asJsonList(snapshot.data![2]);
      final topProducts = products.take(50).toList();
      final totalRevenue = numberOf(totals, 'total_revenue');
      final orderCount = numberOf(totals, 'order_count');
      final maxRevenue = stores
          .map((row) => numberOf(row, 'total_revenue'))
          .fold<double>(0, (a, b) => a > b ? a : b);
      final dispoRevenue = <String, double>{};
      for (final product in topProducts) {
        final dispo = textOf(product, 'dispo_code', 'Không rõ');
        dispoRevenue.update(
          dispo,
          (revenue) => revenue + numberOf(product, 'revenue'),
          ifAbsent: () => numberOf(product, 'revenue'),
        );
      }
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          PageHeading(
            title: 'Doanh thu toàn chuỗi',
            subtitle: 'So sánh doanh thu từng cửa hàng và sản phẩm bán chạy.',
            trailing: IconButton(
              tooltip: 'Làm mới',
              onPressed: _reload,
              icon: const Icon(Icons.refresh),
            ),
          ),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final days in const [1, 7, 30])
                ChoiceChip(
                  label: Text(switch (days) {
                    1 => 'Hôm nay',
                    7 => '7 ngày',
                    _ => '30 ngày',
                  }),
                  selected: _presetDays == days,
                  onSelected: (_) => _setPreset(days),
                ),
              OutlinedButton.icon(
                onPressed: () => _selectDate(from: true),
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text('Từ ${formatDateVn(_dateValue(_from))}'),
              ),
              OutlinedButton.icon(
                onPressed: () => _selectDate(from: false),
                icon: const Icon(Icons.event_outlined),
                label: Text('Đến ${formatDateVn(_dateValue(_to))}'),
              ),
              OutlinedButton.icon(
                onPressed: _exporting ? null : _export,
                icon: const Icon(Icons.download_outlined),
                label: const Text('Xuất báo cáo Excel'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) => GridView.count(
              crossAxisCount: constraints.maxWidth > 900
                  ? 3
                  : constraints.maxWidth > 560
                  ? 2
                  : 1,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 2.7,
              children: [
                MetricCard(
                  label: 'Doanh thu ròng',
                  value: money(totalRevenue),
                  icon: Icons.payments_outlined,
                  tint: const Color(0xffe7edf4),
                ),
                MetricCard(
                  label: 'Đơn POS',
                  value: orderCount.toInt().toString(),
                  icon: Icons.receipt_long_outlined,
                ),
                MetricCard(
                  label: 'Giá trị đơn trung bình · AOV',
                  value: orderCount == 0
                      ? '—'
                      : money(totalRevenue / orderCount),
                  icon: Icons.calculate_outlined,
                  detail: orderCount == 0
                      ? 'Không có hóa đơn'
                      : 'Tổng / số hóa đơn',
                ),
                const MetricCard(
                  label: 'Tỷ lệ thanh toán VietQR',
                  value: '—',
                  icon: Icons.qr_code_2_outlined,
                  detail: 'Payload admin không có payment breakdown',
                ),
                MetricCard(
                  label: 'Cửa hàng có doanh thu',
                  value: numberOf(totals, 'store_count').toInt().toString(),
                  icon: Icons.storefront_outlined,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          LayoutBuilder(
            builder: (context, constraints) {
              Widget unavailable(String title, String detail) => sectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 12),
                    Text(detail),
                    const SizedBox(height: 16),
                    const SizedBox(
                      height: 72,
                      child: Center(
                        child: Icon(Icons.bar_chart_outlined, size: 32),
                      ),
                    ),
                  ],
                ),
              );
              final daily = unavailable(
                'Doanh thu theo ngày',
                'Payload hiện được giao diện sử dụng chỉ có tổng theo khoảng ngày; '
                    'không có chuỗi theo ngày.',
              );
              final payment = unavailable(
                'Cơ cấu CASH và VIETQR',
                'API doanh thu admin không cung cấp tổng theo phương thức thanh toán; '
                    'tỷ lệ VietQR không khả dụng.',
              );
              if (constraints.maxWidth > 760) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: daily),
                    const SizedBox(width: 14),
                    Expanded(child: payment),
                  ],
                );
              }
              return Column(
                children: [daily, const SizedBox(height: 12), payment],
              );
            },
          ),
          const SizedBox(height: 12),
          sectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'So sánh doanh thu cửa hàng',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 24),
                SizedBox(
                  height: 300,
                  child: stores.isEmpty
                      ? const Center(child: Text('Chưa có dữ liệu.'))
                      : BarChart(
                          BarChartData(
                            maxY: maxRevenue <= 0 ? 1 : maxRevenue * 1.2,
                            barGroups: [
                              for (
                                var index = 0;
                                index < stores.length;
                                index++
                              )
                                BarChartGroupData(
                                  x: index,
                                  barRods: [
                                    BarChartRodData(
                                      toY: numberOf(
                                        stores[index],
                                        'total_revenue',
                                      ),
                                      color: const Color(0xff0f2942),
                                      width: 28,
                                      borderRadius: BorderRadius.circular(5),
                                    ),
                                  ],
                                ),
                            ],
                            gridData: const FlGridData(show: true),
                            borderData: FlBorderData(show: false),
                            titlesData: FlTitlesData(
                              topTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              rightTitles: const AxisTitles(
                                sideTitles: SideTitles(showTitles: false),
                              ),
                              leftTitles: const AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  reservedSize: 58,
                                ),
                              ),
                              bottomTitles: AxisTitles(
                                sideTitles: SideTitles(
                                  showTitles: true,
                                  getTitlesWidget: (value, meta) {
                                    final index = value.toInt();
                                    if (index < 0 || index >= stores.length) {
                                      return const SizedBox.shrink();
                                    }
                                    return SideTitleWidget(
                                      meta: meta,
                                      child: Text(
                                        textOf(stores[index], 'store_code'),
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Phân tích đóng góp theo Dispo / mặt hàng',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          const Text(
            'Top 50 mặt hàng tối đa theo API top-products. Tỷ trọng tính trên '
            'tổng doanh thu; nhóm Dispo chỉ cộng các mặt hàng trong danh sách này.',
          ),
          const SizedBox(height: 8),
          if (dispoRevenue.isNotEmpty)
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Nhóm Dispo')),
                    DataColumn(label: Text('Doanh thu trong top-items')),
                    DataColumn(label: Text('% Tỷ trọng doanh thu')),
                  ],
                  rows: [
                    for (final entry in dispoRevenue.entries)
                      DataRow(
                        cells: [
                          DataCell(Text('Dispo ${entry.key}')),
                          DataCell(Text(money(entry.value))),
                          DataCell(
                            SizedBox(
                              width: 184,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: LinearProgressIndicator(
                                      value: totalRevenue <= 0
                                          ? 0
                                          : (entry.value / totalRevenue)
                                                .clamp(0, 1)
                                                .toDouble(),
                                      color: const Color(0xff0f2942),
                                      backgroundColor: const Color(0xffe2e8f0),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    totalRevenue <= 0
                                        ? '—'
                                        : '${(entry.value / totalRevenue * 100).toStringAsFixed(1)}%',
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          if (products.isNotEmpty) const SizedBox(height: 8),
          if (topProducts.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(18),
                child: Text('Không có dữ liệu mặt hàng trong kỳ đã chọn.'),
              ),
            )
          else
            Card(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Mã PLU')),
                    DataColumn(label: Text('Tên mặt hàng')),
                    DataColumn(label: Text('Dispo')),
                    DataColumn(label: Text('Số lượng'), numeric: true),
                    DataColumn(label: Text('Doanh thu'), numeric: true),
                    DataColumn(label: Text('% Tỷ trọng doanh thu')),
                  ],
                  rows: [
                    for (final product in topProducts)
                      DataRow(
                        cells: [
                          DataCell(Text(textOf(product, 'plu'))),
                          DataCell(Text(textOf(product, 'name'))),
                          DataCell(Text(textOf(product, 'dispo_code'))),
                          DataCell(
                            Text(numberOf(product, 'qty_sold').toString()),
                          ),
                          DataCell(Text(money(numberOf(product, 'revenue')))),
                          DataCell(
                            SizedBox(
                              width: 184,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: LinearProgressIndicator(
                                      value: totalRevenue <= 0
                                          ? 0
                                          : (numberOf(product, 'revenue') /
                                                    totalRevenue)
                                                .clamp(0, 1)
                                                .toDouble(),
                                      color: const Color(0xffc8102e),
                                      backgroundColor: const Color(0xffe2e8f0),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    totalRevenue <= 0
                                        ? '—'
                                        : '${(numberOf(product, 'revenue') / totalRevenue * 100).toStringAsFixed(1)}%',
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class AdminAccountsScreen extends ConsumerStatefulWidget {
  const AdminAccountsScreen({super.key});

  @override
  ConsumerState<AdminAccountsScreen> createState() =>
      _AdminAccountsScreenState();
}

class _AdminAccountsScreenState extends ConsumerState<AdminAccountsScreen> {
  late Future<List<Object?>> _data;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Object?>> _load() async {
    final api = ref.read(apiClientProvider).dio;
    final result = await Future.wait([
      api.get<List<dynamic>>('/api/admin/stores'),
      api.get<List<dynamic>>(
        '/api/admin/users',
        queryParameters: {
          if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
        },
      ),
    ]);
    return result.map((response) => response.data).toList();
  }

  void _reload() => setState(() => _data = _load());

  Future<void> _createStore() => _showStoreDialog();

  Future<void> _editStore(Json store) => _showStoreDialog(store);

  Future<void> _showStoreDialog([Json? store]) async {
    final editing = store != null;
    final code = TextEditingController(text: textOf(store ?? {}, 'store_code'));
    final name = TextEditingController(text: textOf(store ?? {}, 'store_name'));
    final address = TextEditingController(text: textOf(store ?? {}, 'address'));
    final latitude = TextEditingController(
      text: textOf(store ?? {}, 'latitude'),
    );
    final longitude = TextEditingController(
      text: textOf(store ?? {}, 'longitude'),
    );
    final region = TextEditingController(text: textOf(store ?? {}, 'region'));
    var isWarehouse = store?['is_warehouse'] == true;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(editing ? 'Chỉnh sửa cửa hàng' : 'Tạo cửa hàng MS'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: code,
                      decoration: const InputDecoration(
                        labelText: 'Mã cửa hàng',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: name,
                      decoration: const InputDecoration(
                        labelText: 'Tên cửa hàng',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: address,
                      decoration: const InputDecoration(labelText: 'Địa chỉ'),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: latitude,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Vĩ độ',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: longitude,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Kinh độ',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: region,
                      decoration: const InputDecoration(labelText: 'Khu vực'),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: isWarehouse,
                      title: const Text('Đây là kho trung tâm'),
                      onChanged: (value) =>
                          setDialogState(() => isWarehouse = value ?? false),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(editing ? 'Lưu thay đổi' : 'Tạo'),
              ),
            ],
          ),
        );
      },
    );
    if (saved == true && mounted) {
      try {
        final payload = {
          'store_code': code.text.trim(),
          'store_name': name.text.trim(),
          'address': address.text.trim().isEmpty ? null : address.text.trim(),
          'latitude': double.tryParse(latitude.text.trim()),
          'longitude': double.tryParse(longitude.text.trim()),
          'region': region.text.trim().isEmpty ? null : region.text.trim(),
          'is_warehouse': isWarehouse,
        };
        final api = ref.read(apiClientProvider).dio;
        if (editing) {
          await api.patch<Json>(
            '/api/admin/stores/${textOf(store, 'id')}',
            data: payload,
          );
        } else {
          await api.post<Json>('/api/admin/stores', data: payload);
        }
        if (mounted) {
          _adminNotice(
            context,
            editing ? 'Đã cập nhật cửa hàng.' : 'Đã tạo cửa hàng.',
          );
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _adminNotice(context, apiError(error));
      }
    }
    code.dispose();
    name.dispose();
    address.dispose();
    latitude.dispose();
    longitude.dispose();
    region.dispose();
  }

  Future<void> _createAccount(List<Json> stores, {required String role}) async {
    late final List<Json> existingUsers;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<List<dynamic>>('/api/admin/users');
      existingUsers = asJsonList(response.data);
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
      return;
    }
    if (!mounted) return;
    final occupiedStoreIds = existingUsers
        .where((user) => user['role'] == 'MS' && user['store_id'] != null)
        .map((user) => textOf(user, 'store_id'))
        .toSet();
    final availableStores = stores
        .where(
          (store) =>
              store['is_active'] != false &&
              (role == 'POS' ||
                  !occupiedStoreIds.contains(textOf(store, 'id'))),
        )
        .toList();
    final username = TextEditingController();
    final email = TextEditingController();
    final fullName = TextEditingController();
    final password = TextEditingController();
    String? storeId;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text('Tạo tài khoản $role'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InputDecorator(
                    decoration: const InputDecoration(labelText: 'Vai trò'),
                    child: Text(role),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: storeId,
                    decoration: const InputDecoration(labelText: 'Cửa hàng'),
                    items: [
                      for (final store in availableStores)
                        DropdownMenuItem(
                          value: textOf(store, 'id'),
                          child: Text(
                            '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                          ),
                        ),
                    ],
                    onChanged: (value) => update(() => storeId = value),
                  ),
                  if (availableStores.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: Text(
                        'Mọi cửa hàng đang hoạt động đã có tài khoản MS. Tạo cửa hàng mới trước khi thêm tài khoản.',
                      ),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: username,
                    decoration: const InputDecoration(labelText: 'Username'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: email,
                    decoration: const InputDecoration(labelText: 'Email'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: fullName,
                    decoration: const InputDecoration(labelText: 'Họ tên'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: password,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Mật khẩu (tối thiểu 8 ký tự)',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: storeId == null
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Tạo tài khoản'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .post<Json>(
              '/api/admin/users',
              data: {
                'store_id': storeId,
                'role': role,
                'username': username.text.trim(),
                'email': email.text.trim(),
                'full_name': fullName.text.trim(),
                'password': password.text,
              },
            );
        if (mounted) {
          _adminNotice(context, 'Đã tạo tài khoản MS.');
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _adminNotice(context, apiError(error));
      }
    }
    username.dispose();
    email.dispose();
    fullName.dispose();
    password.dispose();
  }

  Future<void> _setActive(Json user) async {
    final active = user['is_active'] != true;
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>(
            '/api/admin/users/${textOf(user, 'id')}/active',
            data: {'is_active': active},
          );
      if (mounted) {
        _adminNotice(
          context,
          active ? 'Đã mở tài khoản.' : 'Đã khóa tài khoản.',
        );
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    }
  }

  Future<void> _setDeviceMode(Json user) async {
    final nextMode = textOf(user, 'device_mode') == 'PHYSICAL_POS'
        ? 'MOBILE_SIM'
        : 'PHYSICAL_POS';
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>(
            '/api/admin/users/${textOf(user, 'id')}/device-mode',
            data: {'device_mode': nextMode},
          );
      if (mounted) {
        _adminNotice(
          context,
          nextMode == 'PHYSICAL_POS'
              ? 'Đã chuyển sang máy POS vật lý.'
              : 'Đã chuyển sang giả lập điện thoại, không mở quỹ két.',
        );
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Object?>>(
    future: _data,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final stores = asJsonList(snapshot.data![0]);
      final users = asJsonList(snapshot.data![1]);
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          PageHeading(
            title: 'Cửa hàng & tài khoản',
            subtitle: 'Mỗi tài khoản MS được gắn với một cửa hàng.',
            trailing: Wrap(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _createStore,
                  icon: const Icon(Icons.add_business_outlined),
                  label: const Text('Tạo cửa hàng'),
                ),
                FilledButton.icon(
                  onPressed: () => _createAccount(stores, role: 'MS'),
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('Tạo tài khoản MS'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _createAccount(stores, role: 'POS'),
                  icon: const Icon(Icons.point_of_sale_outlined),
                  label: const Text('Tạo tài khoản POS'),
                ),
              ],
            ),
          ),
          TextField(
            controller: _search,
            onSubmitted: (_) => _reload(),
            decoration: InputDecoration(
              labelText: 'Tìm username, email hoặc tên',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: IconButton(
                onPressed: _reload,
                icon: const Icon(Icons.search),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'Cửa hàng (${stores.length})',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final store in stores)
            Card(
              child: ListTile(
                leading: Icon(
                  store['is_active'] == true
                      ? Icons.storefront
                      : Icons.store_outlined,
                ),
                title: Text(
                  '${textOf(store, 'store_code')} · ${textOf(store, 'store_name')}',
                ),
                subtitle: Text(
                  '${textOf(store, 'address', 'Chưa có địa chỉ')} · ${numberOf(store, 'user_count').toInt()} tài khoản',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (store['is_warehouse'] == true)
                      const Padding(
                        padding: EdgeInsets.only(right: 6),
                        child: Chip(label: Text('Kho trung tâm')),
                      ),
                    Chip(
                      label: Text(
                        store['is_active'] == true ? 'Hoạt động' : 'Đã khóa',
                      ),
                    ),
                    IconButton(
                      tooltip: 'Chỉnh sửa cửa hàng',
                      onPressed: () => _editStore(store),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 18),
          Text(
            'Tài khoản cửa hàng (${users.where((row) => row['role'] == 'MS' || row['role'] == 'POS').length})',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final user in users.where(
            (row) => row['role'] == 'MS' || row['role'] == 'POS',
          ))
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(textOf(user, 'username', '?').characters.first),
                ),
                title: Text(
                  '${textOf(user, 'role')} · ${textOf(user, 'full_name')} · ${textOf(user, 'username')}',
                ),
                subtitle: Text(
                  '${textOf(user, 'email')} · ${textOf(user, 'store_code')} ${textOf(user, 'store_name')}'
                  '${user['role'] == 'POS' ? ' · ${textOf(user, 'pos_terminal', 'POS 1')} · Quỹ ${money(numberOf(user, 'default_float_amount'))}' : ''}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (user['role'] == 'POS')
                      Tooltip(
                        message: textOf(user, 'device_mode') == 'PHYSICAL_POS'
                            ? 'Chuyển sang giả lập điện thoại'
                            : 'Chuyển sang máy POS vật lý',
                        child: IconButton(
                          onPressed: () => _setDeviceMode(user),
                          icon: Icon(
                            textOf(user, 'device_mode') == 'PHYSICAL_POS'
                                ? Icons.phone_android_outlined
                                : Icons.point_of_sale_outlined,
                          ),
                        ),
                      ),
                    Chip(
                      label: Text(
                        user['role'] == 'POS'
                            ? textOf(user, 'device_mode') == 'PHYSICAL_POS'
                                  ? 'Máy POS thật'
                                  : 'Giả lập'
                            : user['is_active'] == true
                            ? 'Đang mở'
                            : 'Đã khóa',
                      ),
                      backgroundColor: user['is_active'] == true
                          ? user['role'] == 'POS' &&
                                    textOf(user, 'device_mode') == 'MOBILE_SIM'
                                ? const Color(0xfffce7f3)
                                : const Color(0xffe0f2fe)
                          : const Color(0xffffe8e7),
                    ),
                    IconButton(
                      tooltip: user['is_active'] == true ? 'Khóa' : 'Mở khóa',
                      onPressed: () => _setActive(user),
                      icon: Icon(
                        user['is_active'] == true
                            ? Icons.lock_outline
                            : Icons.lock_open_outlined,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class AdminCatalogScreen extends ConsumerStatefulWidget {
  const AdminCatalogScreen({super.key});

  @override
  ConsumerState<AdminCatalogScreen> createState() => _AdminCatalogScreenState();
}

class _AdminCatalogScreenState extends ConsumerState<AdminCatalogScreen> {
  final _search = TextEditingController();
  String? _dispo;
  late Future<List<Object?>> _data;

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Object?>> _load() async {
    final api = ref.read(apiClientProvider).dio;
    final results = await Future.wait([
      api.get<List<dynamic>>('/api/admin/dispo-groups'),
      api.get<List<dynamic>>(
        '/api/admin/products',
        queryParameters: {
          if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
          if (_dispo != null) 'dispo_code': _dispo,
        },
      ),
    ]);
    return results.map((response) => response.data).toList();
  }

  void _reload() => setState(() => _data = _load());

  Future<void> _editProduct(List<Json> groups, [Json? product]) async {
    final plu = TextEditingController(text: textOf(product ?? {}, 'plu'));
    final name = TextEditingController(text: textOf(product ?? {}, 'name'));
    final uom = TextEditingController(
      text: textOf(product ?? {}, 'uom', 'thùng'),
    );
    final qty = TextEditingController(
      text: numberOf(product ?? {}, 'qty_per_uom', 1).toString(),
    );
    final retail = TextEditingController(
      text: textOf(product ?? {}, 'retail_unit', 'sp'),
    );
    final price = TextEditingController(
      text: numberOf(product ?? {}, 'selling_price').toString(),
    );
    final barcode = TextEditingController();
    String dispo = textOf(
      product ?? {},
      'dispo_code',
      groups.isEmpty ? '' : textOf(groups.first, 'dispo_code'),
    );
    bool weighted = product?['is_weighted'] == true;
    bool active = product?['is_active'] != false;
    final isCreate = product == null;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(isCreate ? 'Thêm sản phẩm' : 'Sửa sản phẩm'),
          content: SizedBox(
            width: 540,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: plu,
                    decoration: const InputDecoration(labelText: 'PLU'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'Tên sản phẩm',
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: dispo.isEmpty ? null : dispo,
                    decoration: const InputDecoration(labelText: 'Dispo'),
                    items: [
                      for (final group in groups)
                        DropdownMenuItem(
                          value: textOf(group, 'dispo_code'),
                          child: Text(
                            '${textOf(group, 'dispo_code')} · ${textOf(group, 'name')}',
                          ),
                        ),
                    ],
                    onChanged: (value) => update(() => dispo = value ?? ''),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: uom,
                          decoration: const InputDecoration(labelText: 'UoM'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: qty,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Qty / UoM',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: retail,
                          decoration: const InputDecoration(
                            labelText: 'Đơn vị bán lẻ',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: price,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Giá bán',
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (isCreate) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: barcode,
                      decoration: const InputDecoration(
                        labelText: 'Mã vạch chính (tùy chọn)',
                      ),
                    ),
                  ],
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: weighted,
                    onChanged: (value) => update(() => weighted = value),
                    title: const Text('Sản phẩm cân'),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: active,
                    onChanged: (value) => update(() => active = value),
                    title: const Text('Đang kinh doanh'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Lưu'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      final body = <String, dynamic>{
        'plu': plu.text.trim(),
        'dispo_code': dispo,
        'name': name.text.trim(),
        'uom': uom.text.trim(),
        'qty_per_uom': double.tryParse(qty.text) ?? 1,
        'retail_unit': retail.text.trim(),
        'is_weighted': weighted,
        'selling_price': double.tryParse(price.text) ?? 0,
        'is_active': active,
      };
      try {
        final api = ref.read(apiClientProvider).dio;
        if (isCreate) {
          body['barcodes'] = barcode.text.trim().isEmpty
              ? <String>[]
              : [barcode.text.trim()];
          await api.post<Json>('/api/admin/products', data: body);
        } else {
          await api.patch<Json>(
            '/api/admin/products/${textOf(product, 'id')}',
            data: body,
          );
        }
        if (mounted) {
          _adminNotice(context, 'Đã lưu sản phẩm.');
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _adminNotice(context, apiError(error));
      }
    }
    for (final controller in [plu, name, uom, qty, retail, price, barcode]) {
      controller.dispose();
    }
  }

  Future<void> _addBarcode(Json product) async {
    final controller = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Thêm mã vạch · ${textOf(product, 'plu')}'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Mã vạch'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Thêm'),
          ),
        ],
      ),
    );
    if (saved == true && mounted && controller.text.trim().isNotEmpty) {
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .post<Json>(
              '/api/admin/products/${textOf(product, 'id')}/barcodes',
              data: {
                'barcodes': [
                  {'barcode': controller.text.trim(), 'is_primary': false},
                ],
              },
            );
        if (mounted) {
          _adminNotice(context, 'Đã thêm mã vạch.');
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _adminNotice(context, apiError(error));
      }
    }
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Object?>>(
    future: _data,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final groups = asJsonList(snapshot.data![0]);
      final products = asJsonList(snapshot.data![1]);
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
            child: PageHeading(
              title: 'Sản phẩm & Dispo',
              subtitle:
                  'Danh mục sản phẩm, PLU và mã vạch được lấy trực tiếp từ API.',
              trailing: FilledButton.icon(
                onPressed: () => _editProduct(groups),
                icon: const Icon(Icons.add),
                label: const Text('Thêm sản phẩm'),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                SizedBox(
                  width: 420,
                  child: MaxidiSmartSearchBar(
                    controller: _search,
                    items: products,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _reload(),
                    onSelected: (product) => _editProduct(groups, product),
                  ),
                ),
                DropdownButton<String?>(
                  value: _dispo,
                  hint: const Text('Mọi nhóm Dispo'),
                  items: [
                    const DropdownMenuItem(
                      value: null,
                      child: Text('Mọi nhóm Dispo'),
                    ),
                    for (final group in groups)
                      DropdownMenuItem(
                        value: textOf(group, 'dispo_code'),
                        child: Text(
                          '${textOf(group, 'dispo_code')} · ${textOf(group, 'name')}',
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _dispo = value;
                    _data = _load();
                  }),
                ),
                Chip(label: Text('${groups.length} nhóm Dispo')),
                Chip(label: Text('${products.length} sản phẩm')),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: products.isEmpty
                ? const Center(child: Text('Không có sản phẩm phù hợp.'))
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowHeight: 40,
                        dataRowMinHeight: 38,
                        dataRowMaxHeight: 46,
                        columns: const [
                          DataColumn(label: Text('PLU')),
                          DataColumn(label: Text('Barcode')),
                          DataColumn(label: Text('Tên sản phẩm')),
                          DataColumn(label: Text('Dispo')),
                          DataColumn(label: Text('Quy cách')),
                          DataColumn(label: Text('Giá bán'), numeric: true),
                          DataColumn(label: Text('Trạng thái')),
                          DataColumn(label: Text('Thao tác')),
                        ],
                        rows: [
                          for (final product in products)
                            DataRow(
                              cells: [
                                DataCell(Text(textOf(product, 'plu'))),
                                DataCell(
                                  Text(
                                    asJsonList(product['barcodes'])
                                        .map(
                                          (barcode) =>
                                              textOf(barcode, 'barcode'),
                                        )
                                        .join(', '),
                                  ),
                                ),
                                DataCell(Text(textOf(product, 'name'))),
                                DataCell(Text(textOf(product, 'dispo_code'))),
                                DataCell(
                                  Text(
                                    '${qtyPerUom(product)} ${textOf(product, 'uom')}',
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    money(numberOf(product, 'selling_price')),
                                  ),
                                ),
                                DataCell(
                                  Text(
                                    product['is_active'] == false
                                        ? 'Ngừng bán'
                                        : 'Đang bán',
                                  ),
                                ),
                                DataCell(
                                  Wrap(
                                    children: [
                                      IconButton(
                                        tooltip: 'Thêm mã vạch',
                                        onPressed: () => _addBarcode(product),
                                        icon: const Icon(Icons.qr_code_2),
                                      ),
                                      IconButton(
                                        tooltip: 'Sửa sản phẩm',
                                        onPressed: () =>
                                            _editProduct(groups, product),
                                        icon: const Icon(Icons.edit_outlined),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      );
    },
  );
}

class AdminOrdersScreen extends StatefulWidget {
  const AdminOrdersScreen({super.key});

  @override
  State<AdminOrdersScreen> createState() => _AdminOrdersScreenState();
}

class _AdminOrdersScreenState extends State<AdminOrdersScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
        child: PageHeading(
          title: 'Đơn hàng & báo cáo thiếu',
          subtitle: 'Theo dõi lệnh cấp kho và xử lý báo cáo thiếu từ cửa hàng.',
          trailing: IconButton(
            onPressed: () => setState(() {}),
            tooltip: 'Làm mới',
            icon: const Icon(Icons.refresh),
          ),
        ),
      ),
      TabBar(
        controller: _tabs,
        tabs: const [
          Tab(text: 'Đơn cửa hàng gửi'),
          Tab(text: 'Báo cáo thiếu hàng'),
        ],
      ),
      Expanded(
        child: TabBarView(
          controller: _tabs,
          children: const [_AdminOrderList(), _ShortageList()],
        ),
      ),
    ],
  );
}

class _AdminOrderList extends ConsumerStatefulWidget {
  const _AdminOrderList();

  @override
  ConsumerState<_AdminOrderList> createState() => _AdminOrderListState();
}

class _AdminOrderListState extends ConsumerState<_AdminOrderList> {
  late Future<WarehouseOrderListResult> _orders;
  final Set<String> _updating = {};
  String _status = '';

  @override
  void initState() {
    super.initState();
    _orders = _load();
  }

  Future<WarehouseOrderListResult> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>('/api/admin/warehouse-orders');
    return WarehouseOrderListResult(
      asJsonList(response.data),
      deliveryMigrationRequired(response),
    );
  }

  void _reload() => setState(() => _orders = _load());

  Future<void> _updateStatus(Json order, String status) async {
    final id = textOf(order, 'id');
    String? reason;
    if (status == 'REJECTED' || status == 'CANCELLED') {
      final controller = TextEditingController();
      reason = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(status == 'REJECTED' ? 'Lý do từ chối' : 'Lý do hủy'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 2000,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Đóng'),
            ),
            FilledButton(
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(context, controller.text.trim());
                }
              },
              child: Text(status == 'REJECTED' ? 'Từ chối' : 'Hủy đơn'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (reason == null || !mounted) return;
    }
    setState(() => _updating.add(id));
    try {
      final data = <String, dynamic>{'status': status};
      if (reason != null) data['reason'] = reason;
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>('/api/admin/warehouse-orders/$id/status', data: data);
      if (mounted) {
        _adminNotice(context, switch (status) {
          'APPROVED' => 'Đã duyệt đơn hàng.',
          'REJECTED' => 'Đã từ chối đơn hàng.',
          'CANCELLED' => 'Đã hủy đơn hàng.',
          _ => 'Đã xuất kho, đơn đang giao.',
        });
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _updating.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<WarehouseOrderListResult>(
    future: _orders,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      return ListView(
        padding: const EdgeInsets.all(18),
        children: [
          if (snapshot.data!.migrationRequired)
            const WarehouseDeliveryWarning(),
          DropdownButton<String>(
            value: _status,
            items: [
              const DropdownMenuItem(
                value: '',
                child: Text('Tất cả trạng thái'),
              ),
              for (final status in [
                'PENDING',
                'APPROVED',
                'IN_TRANSIT',
                'DELIVERED',
                'RECEIVED_OK',
                'REJECTED',
                'CANCELLED',
              ])
                DropdownMenuItem(
                  value: status,
                  enabled:
                      status != 'DELIVERED' ||
                      !snapshot.data!.migrationRequired,
                  child: Text(warehouseStatusVn(status)),
                ),
            ],
            onChanged: (value) => setState(() => _status = value ?? ''),
          ),
          const Text('Nhấn đúp vào dòng để xem chi tiết'),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Đơn hàng')),
                DataColumn(label: Text('Cửa hàng')),
                DataColumn(label: Text('Ngày đặt')),
                DataColumn(label: Text('Giao dự kiến')),
                DataColumn(label: Text('Trạng thái')),
                DataColumn(label: Text('Thao tác')),
              ],
              rows: [
                for (final order in snapshot.data!.orders.where(
                  (row) =>
                      _status.isEmpty ||
                      textOf(row, 'status') == _status ||
                      (_status == 'IN_TRANSIT' &&
                          textOf(row, 'status') == 'SENT_TO_WH') ||
                      (_status == 'RECEIVED_OK' &&
                          textOf(row, 'status') == 'RECEIVED_ISSUE'),
                ))
                  DataRow(
                    cells: [
                      for (final value in [
                        textOf(order, 'po_code'),
                        '${textOf(order, 'store_code')} · ${textOf(order, 'store_name')}',
                        formatDateVn(textOf(order, 'order_date')),
                        formatDateVn(textOf(order, 'expected_delivery_date')),
                      ])
                        DataCell(
                          Text(value),
                          onDoubleTap: () => showWarehouseOrderDetails(
                            context,
                            ref.read(apiClientProvider).dio,
                            '/api/admin/warehouse-orders/${textOf(order, 'id')}',
                          ),
                        ),
                      DataCell(
                        StatusBadge(
                          textOf(order, 'status'),
                          label: warehouseStatusVn(textOf(order, 'status')),
                        ),
                        onTap: () => showWarehouseOrderDetails(
                          context,
                          ref.read(apiClientProvider).dio,
                          '/api/admin/warehouse-orders/${textOf(order, 'id')}',
                        ),
                      ),
                      DataCell(
                        const ['PENDING', 'APPROVED'].contains(order['status'])
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TextButton(
                                    onPressed:
                                        _updating.contains(textOf(order, 'id'))
                                        ? null
                                        : () =>
                                              _updateStatus(order, 'CANCELLED'),
                                    child: const Text('Hủy đơn'),
                                  ),
                                  TextButton(
                                    onPressed:
                                        _updating.contains(textOf(order, 'id'))
                                        ? null
                                        : () =>
                                              _updateStatus(order, 'REJECTED'),
                                    child: const Text('Từ chối'),
                                  ),
                                  FilledButton(
                                    onPressed:
                                        _updating.contains(textOf(order, 'id'))
                                        ? null
                                        : () => _updateStatus(
                                            order,
                                            order['status'] == 'PENDING'
                                                ? 'APPROVED'
                                                : 'IN_TRANSIT',
                                          ),
                                    child: Text(
                                      order['status'] == 'PENDING'
                                          ? 'Duyệt đơn'
                                          : 'Xuất kho',
                                    ),
                                  ),
                                ],
                              )
                            : TextButton(
                                onPressed: () => showWarehouseOrderDetails(
                                  context,
                                  ref.read(apiClientProvider).dio,
                                  '/api/admin/warehouse-orders/${textOf(order, 'id')}',
                                ),
                                child: const Text('Xem'),
                              ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _ShortageList extends ConsumerStatefulWidget {
  const _ShortageList();

  @override
  ConsumerState<_ShortageList> createState() => _ShortageListState();
}

class _ShortageListState extends ConsumerState<_ShortageList> {
  late Future<Map<String, List<Json>>> _reports;

  @override
  void initState() {
    super.initState();
    _reports = _load();
  }

  Future<Map<String, List<Json>>> _load() async {
    final dio = ref.read(apiClientProvider).dio;
    final results = await Future.wait<List<Json>>([
      dio
          .get<List<dynamic>>('/api/admin/warehouse-order-discrepancies')
          .then((r) => asJsonList(r.data)),
      dio
          .get<List<dynamic>>('/api/admin/shortage-reports')
          .then((r) => asJsonList(r.data))
          .catchError((_) => <Json>[]),
    ]);
    return {'discrepancies': results[0], 'shortages': results[1]};
  }

  void _reload() => setState(() => _reports = _load());

  Future<void> _reviewDiscrepancy(Json item) async {
    final updated = await showDialog<bool>(
      context: context,
      builder: (context) => _DiscrepancyReviewDialog(discrepancy: item),
    );
    if (updated == true && mounted) {
      _reload();
      _adminNotice(context, 'Đã xử lý phiếu báo sai sót.');
    }
  }

  Future<void> _details(Json report) async {
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .get<Json>('/api/admin/shortage-reports/${textOf(report, 'id')}');
      final detail = asJson(response.data);
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) =>
              _ShortageDetailDialog(report: detail, onSaved: _reload),
        );
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    }
  }

  String _discrepancyLabel(String status) => switch (status) {
    'PENDING' => 'Chờ duyệt sai sót',
    'APPROVED' => 'Đã duyệt & trừ tồn',
    'REJECTED' => 'Đã từ chối',
    _ => status,
  };

  Color _discrepancyBg(String status) => switch (status) {
    'PENDING' => const Color(0xffffe8e7),
    'APPROVED' => const Color(0xffe6f4f1),
    _ => const Color(0xfff1f5f9),
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, List<Json>>>(
    future: _reports,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final discrepancies = snapshot.data!['discrepancies'] ?? const <Json>[];
      final shortages = snapshot.data!['shortages'] ?? const <Json>[];
      if (discrepancies.isEmpty && shortages.isEmpty) {
        return const Center(child: Text('Chưa có báo cáo thiếu hàng.'));
      }
      return ListView(
        padding: const EdgeInsets.all(18),
        children: [
          for (final item in discrepancies) ...[
            Builder(
              builder: (context) {
                final rawItems = item['items_json'];
                final lines = rawItems is List
                    ? asJsonList(rawItems)
                    : const <Json>[];
                final status = textOf(item, 'status');
                final note = textOf(item, 'note');
                return Card(
                  color: status == 'PENDING' ? const Color(0xfffff5f5) : null,
                  child: ListTile(
                    onTap: () => _reviewDiscrepancy(item),
                    leading: Icon(
                      status == 'PENDING'
                          ? Icons.warning_amber_rounded
                          : Icons.fact_check_outlined,
                      color: status == 'PENDING'
                          ? const Color(0xffb42318)
                          : const Color(0xff0f5132),
                    ),
                    title: Text(
                      '${textOf(item, 'po_code')} · ${textOf(item, 'store_code')} ${textOf(item, 'store_name')}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${lines.length} mặt hàng báo thiếu/hỏng · ${textOf(item, 'reported_by_username')} · ${formatDateTimeVn(textOf(item, 'created_at'))}'
                      '${note.isNotEmpty ? '\nGhi chú: $note' : ''}',
                    ),
                    trailing: Chip(
                      label: Text(_discrepancyLabel(status)),
                      backgroundColor: _discrepancyBg(status),
                    ),
                  ),
                );
              },
            ),
          ],
          for (final report in shortages)
            Card(
              child: ListTile(
                onTap: () => _details(report),
                leading: const Icon(Icons.report_gmailerrorred_outlined),
                title: Text(
                  '${textOf(report, 'po_code')} · ${textOf(report, 'store_code')} ${textOf(report, 'store_name')}',
                ),
                subtitle: Text(
                  '${numberOf(report, 'item_count').toInt()} mặt hàng · ${textOf(report, 'reported_by_username')} · ${formatDateTimeVn(textOf(report, 'created_at'))}',
                ),
                trailing: Chip(
                  label: Text(textOf(report, 'status')),
                  backgroundColor: report['status'] == 'RESOLVED'
                      ? const Color(0xffe6f4f1)
                      : const Color(0xffffe8e7),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _DiscrepancyReviewDialog extends ConsumerStatefulWidget {
  const _DiscrepancyReviewDialog({required this.discrepancy});

  final Json discrepancy;

  @override
  ConsumerState<_DiscrepancyReviewDialog> createState() =>
      _DiscrepancyReviewDialogState();
}

class _DiscrepancyReviewDialogState
    extends ConsumerState<_DiscrepancyReviewDialog> {
  final _noteController = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _submit(String action) async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final orderId = textOf(widget.discrepancy, 'wh_order_id');
      final note = _noteController.text.trim();
      await ref
          .read(apiClientProvider)
          .dio
          .post<dynamic>(
            '/api/admin/warehouse-orders/$orderId/discrepancy/review',
            data: {
              'action': action,
              if (note.isNotEmpty) 'review_note': note,
            },
          );
      if (mounted) Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (mounted) {
        setState(() {
          _error = apiError(error);
          _submitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.discrepancy;
    final status = textOf(item, 'status');
    final isPending = status == 'PENDING';
    final rawItems = item['items_json'];
    final lines = rawItems is List ? asJsonList(rawItems) : const <Json>[];
    final overallNote = textOf(item, 'note');
    final reviewNote = textOf(item, 'review_note');

    return AlertDialog(
      title: Text('Kiểm duyệt sai sót · ${textOf(item, 'po_code')}'),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${textOf(item, 'store_code')} · ${textOf(item, 'store_name')}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                'Người báo: ${textOf(item, 'reported_by_username')} · ${formatDateTimeVn(textOf(item, 'created_at'))}',
              ),
              if (overallNote.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('Ghi chú cửa hàng: $overallNote'),
              ],
              const SizedBox(height: 12),
              const Text(
                'Danh sách mặt hàng báo thiếu / hư hỏng:',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              for (final line in lines) ...[
                Builder(
                  builder: (context) {
                    final qty = numberOf(line, 'missing_qty');
                    final qtyText = qty == qty.roundToDouble()
                        ? qty.toInt().toString()
                        : qty.toString();
                    final lineNote = textOf(line, 'note');
                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xfffff5f5),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xfffecdca)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${textOf(line, 'plu')} · ${textOf(line, 'product_name')}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Báo thiếu / hỏng: -$qtyText (sẽ trừ khỏi tồn kho cửa hàng nếu duyệt)',
                            style: const TextStyle(color: Color(0xffb42318)),
                          ),
                          if (lineNote.isNotEmpty) Text('Lý do: $lineNote'),
                        ],
                      ),
                    );
                  },
                ),
              ],
              if (isPending) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _noteController,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Ghi chú kiểm duyệt (tùy chọn)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ] else if (reviewNote.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Ghi chú duyệt: $reviewNote'),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(color: Color(0xffb42318)),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(false),
          child: const Text('Đóng'),
        ),
        if (isPending) ...[
          OutlinedButton(
            onPressed: _submitting ? null : () => _submit('REJECT'),
            child: const Text('Từ chối'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xffb42318),
            ),
            onPressed: _submitting ? null : () => _submit('APPROVE'),
            child: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('Duyệt & trừ tồn'),
          ),
        ],
      ],
    );
  }
}

class _ShortageDetailDialog extends ConsumerStatefulWidget {
  const _ShortageDetailDialog({required this.report, required this.onSaved});

  final Json report;
  final VoidCallback onSaved;

  @override
  ConsumerState<_ShortageDetailDialog> createState() =>
      _ShortageDetailDialogState();
}

class _ShortageDetailDialogState extends ConsumerState<_ShortageDetailDialog> {
  final _note = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _update() async {
    setState(() => _busy = true);
    final status = widget.report['status'] == 'RESOLVED' ? 'OPEN' : 'RESOLVED';
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>(
            '/api/admin/shortage-reports/${textOf(widget.report, 'id')}',
            data: {
              'status': status,
              if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
            },
          );
      if (mounted) {
        Navigator.pop(context);
        widget.onSaved();
        _adminNotice(
          context,
          status == 'RESOLVED' ? 'Đã xử lý báo cáo.' : 'Đã mở lại báo cáo.',
        );
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = asJsonList(widget.report['items']);
    return DetailDialog(
      title: 'Báo cáo ${textOf(widget.report, 'po_code')}',
      allowClose: !_busy,
      status: textOf(widget.report, 'status'),
      metadata: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${textOf(widget.report, 'store_code')} · ${textOf(widget.report, 'store_name')}',
          ),
          if (textOf(widget.report, 'note').isNotEmpty)
            Text(textOf(widget.report, 'note')),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: _busy ? null : _update,
          child: Text(
            widget.report['status'] == 'RESOLVED'
                ? 'Mở lại báo cáo'
                : 'Đánh dấu đã xử lý',
          ),
        ),
      ],
      children: [
        for (final item in items)
          ListTile(
            title: Text(
              '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
            ),
            subtitle: Text(textOf(item, 'reason')),
            trailing: StatusBadge(
              'SHORTAGE',
              label: 'Thiếu: ${numberOf(item, 'missing_qty')}',
            ),
          ),
        TextField(
          controller: _note,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Ghi chú xử lý'),
        ),
      ],
    );
  }
}
