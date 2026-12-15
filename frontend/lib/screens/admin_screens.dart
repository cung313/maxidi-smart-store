import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/format.dart';
import '../core/widgets.dart';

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

  Future<void> _selectDate({required bool from}) async {
    final initial = from ? _from : _to;
    final selected = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (selected == null) return;
    setState(() {
      if (from) {
        _from = selected;
      } else {
        _to = selected;
      }
      _data = _load();
    });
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
      final maxRevenue = stores
          .map((row) => numberOf(row, 'total_revenue'))
          .fold<double>(0, (a, b) => a > b ? a : b);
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
              OutlinedButton.icon(
                onPressed: () => _selectDate(from: true),
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text('Từ ${_dateValue(_from)}'),
              ),
              OutlinedButton.icon(
                onPressed: () => _selectDate(from: false),
                icon: const Icon(Icons.event_outlined),
                label: Text('Đến ${_dateValue(_to)}'),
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
                  label: 'Tổng doanh thu',
                  value: money(numberOf(totals, 'total_revenue')),
                  icon: Icons.payments_outlined,
                  tint: const Color(0xfffff1df),
                ),
                MetricCard(
                  label: 'Đơn POS',
                  value: numberOf(totals, 'order_count').toInt().toString(),
                  icon: Icons.receipt_long_outlined,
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
                                      color: const Color(0xff08766e),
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
            'Sản phẩm bán chạy',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final product in products.take(12))
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: const Color(0xffe6f4f1),
                  child: Text('${products.indexOf(product) + 1}'),
                ),
                title: Text(
                  '${textOf(product, 'plu')} · ${textOf(product, 'name')}',
                ),
                subtitle: Text(
                  '${numberOf(product, 'qty_sold')} sp · ${textOf(product, 'dispo_code')}',
                ),
                trailing: Text(money(numberOf(product, 'revenue'))),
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

  Future<void> _createStore() async {
    final code = TextEditingController();
    final name = TextEditingController();
    final address = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Tạo cửa hàng MS'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: code,
              decoration: const InputDecoration(labelText: 'Mã cửa hàng'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Tên cửa hàng'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: address,
              decoration: const InputDecoration(
                labelText: 'Địa chỉ (không bắt buộc)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Tạo'),
          ),
        ],
      ),
    );
    if (saved == true && mounted) {
      try {
        await ref
            .read(apiClientProvider)
            .dio
            .post<Json>(
              '/api/admin/stores',
              data: {
                'store_code': code.text.trim(),
                'store_name': name.text.trim(),
                if (address.text.trim().isNotEmpty)
                  'address': address.text.trim(),
              },
            );
        if (mounted) {
          _adminNotice(context, 'Đã tạo cửa hàng.');
          _reload();
        }
      } on DioException catch (error) {
        if (mounted) _adminNotice(context, apiError(error));
      }
    }
    code.dispose();
    name.dispose();
    address.dispose();
  }

  Future<void> _createAccount(List<Json> stores) async {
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
              !occupiedStoreIds.contains(textOf(store, 'id')),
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
          title: const Text('Tạo tài khoản MS'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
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
                  onPressed: () => _createAccount(stores),
                  icon: const Icon(Icons.person_add_alt),
                  label: const Text('Tạo tài khoản MS'),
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
                trailing: Chip(
                  label: Text(
                    store['is_active'] == true ? 'Hoạt động' : 'Đã khóa',
                  ),
                ),
              ),
            ),
          const SizedBox(height: 18),
          Text(
            'Tài khoản MS (${users.length})',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final user in users.where((row) => row['role'] == 'MS'))
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  child: Text(textOf(user, 'username', '?').characters.first),
                ),
                title: Text(
                  '${textOf(user, 'full_name')} · ${textOf(user, 'username')}',
                ),
                subtitle: Text(
                  '${textOf(user, 'email')} · ${textOf(user, 'store_code')} ${textOf(user, 'store_name')}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Chip(
                      label: Text(
                        user['is_active'] == true ? 'Đang mở' : 'Đã khóa',
                      ),
                      backgroundColor: user['is_active'] == true
                          ? const Color(0xffe6f4f1)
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
                  width: 300,
                  child: TextField(
                    controller: _search,
                    onSubmitted: (_) => _reload(),
                    decoration: InputDecoration(
                      labelText: 'Tìm PLU / tên',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        onPressed: _reload,
                        icon: const Icon(Icons.search),
                      ),
                    ),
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
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              itemCount: products.length,
              itemBuilder: (context, index) {
                final product = products[index];
                final barcodes = asJsonList(
                  product['barcodes'],
                ).map((barcode) => textOf(barcode, 'barcode')).join(', ');
                return Card(
                  child: ListTile(
                    title: Text(
                      '${textOf(product, 'plu')} · ${textOf(product, 'name')}',
                    ),
                    subtitle: Text(
                      'Dispo ${textOf(product, 'dispo_code')} · ${numberOf(product, 'qty_per_uom')} ${textOf(product, 'uom')} · ${money(numberOf(product, 'selling_price'))}'
                      '${barcodes.isEmpty ? '' : ' · $barcodes'}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Wrap(
                      children: [
                        IconButton(
                          tooltip: 'Thêm mã vạch',
                          onPressed: () => _addBarcode(product),
                          icon: const Icon(Icons.qr_code_2),
                        ),
                        IconButton(
                          tooltip: 'Sửa sản phẩm',
                          onPressed: () => _editProduct(groups, product),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      ],
                    ),
                  ),
                );
              },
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
  late Future<List<Json>> _orders;
  final Set<String> _updating = {};

  @override
  void initState() {
    super.initState();
    _orders = _load();
  }

  Future<List<Json>> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>('/api/admin/warehouse-orders');
    return asJsonList(response.data);
  }

  void _reload() => setState(() => _orders = _load());

  Future<void> _updateStatus(Json order, String status) async {
    final id = textOf(order, 'id');
    setState(() => _updating.add(id));
    try {
      await ref
          .read(apiClientProvider)
          .dio
          .patch<Json>(
            '/api/admin/warehouse-orders/$id/status',
            data: {'status': status},
          );
      if (mounted) {
        _adminNotice(
          context,
          status == 'APPROVED'
              ? 'Đã duyệt đơn hàng.'
              : 'Đã xuất kho, đơn đang IN_TRANSIT.',
        );
        _reload();
      }
    } on DioException catch (error) {
      if (mounted) _adminNotice(context, apiError(error));
    } finally {
      if (mounted) setState(() => _updating.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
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
          for (final order in snapshot.data!)
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.inventory_outlined),
                      title: Text(
                        '${textOf(order, 'po_code')} · ${textOf(order, 'store_code')} ${textOf(order, 'store_name')}',
                      ),
                      subtitle: Text(
                        '${numberOf(order, 'item_count').toInt()} dòng · Người tạo ${textOf(order, 'created_by_username')} · Ngày giao ${textOf(order, 'expected_delivery_date')}',
                      ),
                      trailing: Chip(label: Text(textOf(order, 'status'))),
                    ),
                    if (textOf(order, 'status') == 'PENDING' ||
                        textOf(order, 'status') == 'APPROVED')
                      Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: FilledButton(
                            onPressed: _updating.contains(textOf(order, 'id'))
                                ? null
                                : () => _updateStatus(
                                    order,
                                    textOf(order, 'status') == 'PENDING'
                                        ? 'APPROVED'
                                        : 'IN_TRANSIT',
                                  ),
                            child: Text(
                              textOf(order, 'status') == 'PENDING'
                                  ? 'Duyệt đơn'
                                  : 'Xuất kho (IN_TRANSIT)',
                            ),
                          ),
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

class _ShortageList extends ConsumerStatefulWidget {
  const _ShortageList();

  @override
  ConsumerState<_ShortageList> createState() => _ShortageListState();
}

class _ShortageListState extends ConsumerState<_ShortageList> {
  late Future<List<Json>> _reports;

  @override
  void initState() {
    super.initState();
    _reports = _load();
  }

  Future<List<Json>> _load() async {
    final response = await ref
        .read(apiClientProvider)
        .dio
        .get<List<dynamic>>('/api/admin/shortage-reports');
    return asJsonList(response.data);
  }

  void _reload() => setState(() => _reports = _load());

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

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: _reports,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return LoadError(message: apiError(snapshot.error!), onRetry: _reload);
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.data!.isEmpty) {
        return const Center(child: Text('Chưa có báo cáo thiếu hàng.'));
      }
      return ListView(
        padding: const EdgeInsets.all(18),
        children: [
          for (final report in snapshot.data!)
            Card(
              child: ListTile(
                onTap: () => _details(report),
                leading: const Icon(Icons.report_gmailerrorred_outlined),
                title: Text(
                  '${textOf(report, 'po_code')} · ${textOf(report, 'store_code')} ${textOf(report, 'store_name')}',
                ),
                subtitle: Text(
                  '${numberOf(report, 'item_count').toInt()} mặt hàng · ${textOf(report, 'reported_by_username')} · ${textOf(report, 'created_at')}',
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
    return AlertDialog(
      title: Text(
        'Báo cáo ${textOf(widget.report, 'po_code')} · ${textOf(widget.report, 'status')}',
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in items)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '${textOf(item, 'plu')} · ${textOf(item, 'product_name')}',
                  ),
                  subtitle: Text(
                    'Thiếu: ${numberOf(item, 'missing_qty')} · ${textOf(item, 'reason')}',
                  ),
                ),
              TextField(
                controller: _note,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Ghi chú xử lý'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Đóng'),
        ),
        FilledButton(
          onPressed: _busy ? null : _update,
          child: Text(
            widget.report['status'] == 'RESOLVED'
                ? 'Mở lại báo cáo'
                : 'Đánh dấu đã xử lý',
          ),
        ),
      ],
    );
  }
}
