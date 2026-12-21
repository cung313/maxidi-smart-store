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
    _NavItem('Báo cáo bán hàng', '/sales-report', Icons.bar_chart_outlined),
    _NavItem('Tồn kệ ERP', '/shelf', Icons.inventory_2_outlined),
    _NavItem('Dự báo & đơn kho', '/inbound', Icons.local_shipping_outlined),
    _NavItem(
      'Kiểm kê quầy kệ (thủ công)',
      '/audit',
      Icons.photo_camera_outlined,
    ),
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
        final mobileItems = auth.role == 'ADMIN'
            ? items
            : auth.role == 'POS'
            ? _posItems
            : <_NavItem>[
                _msItems[0],
                _msItems[1],
                _msItems[2],
                const _NavItem('Thêm', '/more', Icons.more_horiz),
              ];
        final mobileIndex = selected >= 0 && selected < mobileItems.length
            ? selected
            : mobileItems.length - 1;
        return Scaffold(
          body: Row(
            children: [
              if (wide)
                NavigationRail(
                  selectedIndex: selected < 0 ? 0 : selected,
                  labelType: NavigationRailLabelType.all,
                  backgroundColor: const Color(0xfff1f5f9),
                  leading: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 24, 8, 28),
                    child: Column(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary,
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: const Icon(Icons.store, color: Colors.white),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'MAXIDI',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ],
                    ),
                  ),
                  destinations: [
                    for (final item in items)
                      NavigationRailDestination(
                        icon: Icon(item.icon),
                        selectedIcon: Icon(item.icon, fill: 1),
                        label: Text(item.label),
                      ),
                  ],
                  onDestinationSelected: (value) =>
                      context.go(items[value].path),
                  trailing: Expanded(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: IconButton(
                        tooltip: 'Đăng xuất',
                        onPressed: () =>
                            ref.read(authControllerProvider).logout(),
                        icon: const Icon(Icons.logout),
                      ),
                    ),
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
                  selectedIndex: auth.role == 'ADMIN'
                      ? (selected < 0 ? 0 : selected)
                      : mobileIndex,
                  destinations: [
                    for (final item in mobileItems)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.label,
                      ),
                  ],
                  onDestinationSelected: (value) {
                    if (auth.role == 'MS' && value == 3) {
                      showModalBottomSheet<void>(
                        context: context,
                        builder: (sheetContext) => SafeArea(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final item in _msItems.skip(3))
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
  Widget build(BuildContext context) => Container(
    height: 68,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(bottom: BorderSide(color: Color(0xffe7eeeb))),
    ),
    child: Row(
      children: [
        const Expanded(
          child: Text(
            'MAXIDI  /  SMART STORE',
            style: TextStyle(
              color: Color(0xff62716c),
              letterSpacing: .6,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const Icon(Icons.circle, size: 9, color: Color(0xffdb2777)),
        const SizedBox(width: 8),
        Text(auth.displayName),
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

class _NavItem {
  const _NavItem(this.label, this.path, this.icon);

  final String label;
  final String path;
  final IconData icon;
}
