import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/auth_controller.dart';

class PortalShell extends ConsumerWidget {
  const PortalShell({required this.child, super.key});

  final Widget child;

  static const _msItems = <_NavItem>[
    _NavItem('Tổng quan', '/dashboard', Icons.space_dashboard_outlined),
    _NavItem('Bán hàng POS', '/pos', Icons.point_of_sale_outlined),
    _NavItem('Tồn quầy kệ', '/shelf', Icons.inventory_2_outlined),
    _NavItem('Đơn kho', '/inbound', Icons.local_shipping_outlined),
    _NavItem('Kiểm kê AI', '/audit', Icons.photo_camera_outlined),
  ];

  static const _adminItems = <_NavItem>[
    _NavItem('Doanh thu', '/admin/revenue', Icons.query_stats_outlined),
    _NavItem('Cửa hàng & TK', '/admin/accounts', Icons.storefront_outlined),
    _NavItem('Sản phẩm & Dispo', '/admin/catalog', Icons.category_outlined),
    _NavItem('Đơn & thiếu hàng', '/admin/orders', Icons.assignment_outlined),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final items = auth.role == 'ADMIN' ? _adminItems : _msItems;
    final path = GoRouterState.of(context).uri.path;
    final selected = items.indexWhere((item) => item.path == path);
    final index = selected < 0 ? 0 : selected;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 840;
        return Scaffold(
          body: Row(
            children: [
              if (wide)
                NavigationRail(
                  selectedIndex: index,
                  labelType: NavigationRailLabelType.all,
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
                  selectedIndex: index,
                  destinations: [
                    for (final item in items)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.label,
                      ),
                  ],
                  onDestinationSelected: (value) =>
                      context.go(items[value].path),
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
        const Icon(Icons.circle, size: 9, color: Color(0xff21865a)),
        const SizedBox(width: 8),
        Text(auth.displayName),
        const SizedBox(width: 8),
        Chip(
          label: Text(auth.role == 'ADMIN' ? 'ADMIN' : 'MS'),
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
