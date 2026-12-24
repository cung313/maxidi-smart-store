import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/auth_controller.dart';

class PortalShell extends ConsumerWidget {
  const PortalShell({required this.child, super.key});

  final Widget child;

  static const _msItems = <_NavItem>[
    _NavItem('Doanh thu', '/dashboard', Icons.query_stats_outlined),
    _NavItem('Bán hàng POS', '/pos', Icons.point_of_sale_outlined),
    _NavItem('Kết ca & đối soát', '/reconciliation', Icons.fact_check_outlined),
    _NavItem(
      'Két tiền cửa hàng',
      '/cash-registers',
      Icons.account_balance_wallet_outlined,
    ),
    _NavItem('Báo cáo bán hàng', '/sales-report', Icons.bar_chart_outlined),
    _NavItem('Tồn kệ ERP', '/shelf', Icons.inventory_2_outlined),
    _NavItem('Dự báo & đơn kho', '/inbound', Icons.local_shipping_outlined),
    _NavItem('Điều chuyển', '/transfers', Icons.swap_horiz),
    _NavItem('Kiểm kê tháng & STO', '/audit', Icons.photo_camera_outlined),
    _NavItem(
      'Quét kệ AI & gợi ý nhập',
      '/shelf-audit',
      Icons.auto_awesome_outlined,
    ),
    _NavItem('In mã vạch', '/barcodes', Icons.qr_code_2_outlined),
    _NavItem('Bản đồ cửa hàng', '/stores-map', Icons.map_outlined),
    _NavItem(
      'Hủy hàng / Write Off',
      '/write-offs',
      Icons.delete_sweep_outlined,
    ),
  ];

  static const _adminItems = <_NavItem>[
    _NavItem(
      'Tổng quan doanh thu',
      '/admin/revenue',
      Icons.query_stats_outlined,
    ),
    _NavItem('Cửa hàng & TK', '/admin/accounts', Icons.storefront_outlined),
    _NavItem('Sản phẩm & Dispo', '/admin/catalog', Icons.category_outlined),
    _NavItem('Cập nhật giá bán', '/admin/prices', Icons.sell_outlined),
    _NavItem('In mã vạch', '/barcodes', Icons.qr_code_2_outlined),
    _NavItem('Báo cáo bán hàng', '/sales-report', Icons.bar_chart_outlined),
    _NavItem('Kiểm kê tháng & STO', '/audit', Icons.fact_check_outlined),
    _NavItem('Bản đồ cửa hàng', '/stores-map', Icons.map_outlined),
    _NavItem(
      'Hủy hàng / Write Off',
      '/write-offs',
      Icons.delete_sweep_outlined,
    ),
    _NavItem('Đơn & thiếu hàng', '/admin/orders', Icons.assignment_outlined),
    _NavItem(
      'Quét kệ AI & gợi ý nhập',
      '/shelf-audit',
      Icons.auto_awesome_outlined,
    ),
  ];

  static const _posItems = <_NavItem>[
    _NavItem('Bán hàng POS', '/pos', Icons.point_of_sale_outlined),
    _NavItem('Báo cáo kệ cuối ca', '/shift-shelf-report', Icons.photo_camera_outlined),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final items = auth.role == 'ADMIN'
        ? _adminItems
        : auth.role == 'POS'
        ? _posItems
        : _msItems;
    final path = GoRouterState.of(context).uri.path;
    final selected = items.indexWhere((item) => item.path == path);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 840;
        final mobileItems = auth.role == 'POS'
            ? _posItems
            : <_NavItem>[
                ...items.take(3),
                const _NavItem('Thêm', '/more', Icons.more_horiz),
              ];
        final mobileIndex = auth.role == 'POS'
            ? (selected < 0 ? 0 : selected)
            : selected >= 0 && selected < mobileItems.length - 1
            ? selected : mobileItems.length - 1;
        return Scaffold(
          body: Row(
            children: [
              if (wide)
                Container(
                  width: 240,
                  color: const Color(0xfff1f5f9),
                  child: Column(
                    children: [
                      const ListTile(
                        leading: Icon(Icons.store, color: Color(0xff0284c7)),
                        title: Text(
                          'MAXIDI',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Expanded(
                        child: Scrollbar(
                          thumbVisibility: true,
                          child: ListView(
                            children: [
                              for (final group in _navGroups)
                                if (items.any(
                                  (item) => group.paths.contains(item.path),
                                )) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      16,
                                      12,
                                      4,
                                    ),
                                    child: Text(
                                      group.label,
                                      style: const TextStyle(
                                        color: Color(0xff64748b),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  for (final item in items.where(
                                    (item) => group.paths.contains(item.path),
                                  ))
                                    Container(
                                      decoration: BoxDecoration(
                                        color: item.path == path
                                            ? const Color(0xffe0f2fe)
                                            : null,
                                        border: item.path == path
                                            ? const Border(
                                                left: BorderSide(
                                                  color: Color(0xffdb2777),
                                                  width: 3,
                                                ),
                                              )
                                            : null,
                                      ),
                                      child: ListTile(
                                        dense: true,
                                        leading: Icon(
                                          item.icon,
                                          color: item.path == path
                                              ? const Color(0xff0284c7)
                                              : null,
                                        ),
                                        title: Text(
                                          item.label,
                                          style: TextStyle(
                                            color: item.path == path
                                                ? const Color(0xff0284c7)
                                                : null,
                                            fontWeight: item.path == path
                                                ? FontWeight.w700
                                                : null,
                                          ),
                                        ),
                                        onTap: () => context.go(item.path),
                                      ),
                                    ),
                                ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: Column(
                  children: [
                    _PortalHeader(auth: auth),
                    Expanded(child: child),
                  ],
                ),
              ),
            ],
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  indicatorColor: const Color(0xffe0f2fe),
                  selectedIndex: mobileIndex,
                  destinations: [
                    for (final item in mobileItems)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.label,
                      ),
                  ],
                  onDestinationSelected: (value) {
                    if (auth.role != 'POS' && value == 3) {
                      showModalBottomSheet<void>(
                        context: context,
                        builder: (sheetContext) => SafeArea(
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final item in items.skip(3))
                                ListTile(
                                  leading: Icon(item.icon),
                                  title: Text(item.label),
                                  onTap: () {
                                    Navigator.pop(sheetContext);
                                    context.go(item.path);
                                  },
                                ),
                              const SizedBox(height: 8),
                            ],
                          ),
                        ),
                      );
                    } else {
                      context.go(mobileItems[value].path);
                    }
                  },
                ),
        );
      },
    );
  }
}

class _PortalHeader extends StatelessWidget {
  const _PortalHeader({required this.auth});

  final AuthController auth;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Container(
      height: compact ? 56 : 68,
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: Color(0xffe7eeeb))),
      ),
      child: Row(
        children: [
          if (compact) const Icon(Icons.store, color: Color(0xff0284c7)),
          if (compact) const SizedBox(width: 8),
          Expanded(
            child: Text(
              compact
                  ? 'MAXIDI · ${auth.user?['store_name'] ?? auth.displayName}'
                  : 'MAXIDI  /  SMART STORE',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Color(0xff62716c),
                letterSpacing: .6,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (!compact)
            const Icon(Icons.circle, size: 9, color: Color(0xffdb2777)),
          if (!compact) const SizedBox(width: 8),
          if (!compact)
            Flexible(
              child: Text(
                auth.displayName,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
          const SizedBox(width: 8),
          Chip(
            label: Text(auth.role ?? 'MS'),
            visualDensity: VisualDensity.compact,
            side: BorderSide.none,
            backgroundColor: const Color(0xffe6f4f1),
          ),
          IconButton(
            tooltip: 'Đăng xuất',
            onPressed: () => auth.logout(),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
    );
  }
}

class _NavItem {
  const _NavItem(this.label, this.path, this.icon);

  final String label;
  final String path;
  final IconData icon;
}

class _NavGroup {
  const _NavGroup(this.label, this.paths);
  final String label;
  final Set<String> paths;
}

const _navGroups = <_NavGroup>[
  _NavGroup('TỔNG QUAN', {'/dashboard', '/admin/revenue'}),
  _NavGroup('BÁN HÀNG & ĐỐI SOÁT', {
    '/pos',
    '/reconciliation',
    '/cash-registers',
    '/sales-report',
  }),
  _NavGroup('KHO & ĐẶT HÀNG', {
    '/shelf',
    '/inbound',
    '/transfers',
    '/write-offs',
    '/audit',
    '/admin/orders',
  }),
  _NavGroup('MẠNG LƯỚI & DỮ LIỆU', {
    '/stores-map',
    '/admin/prices',
    '/barcodes',
    '/admin/accounts',
    '/admin/catalog',
  }),
  _NavGroup('AI THỊ GIÁC', {'/shelf-audit', '/shift-shelf-report'}),
];
