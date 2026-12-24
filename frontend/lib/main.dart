import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth_controller.dart';
import 'screens/admin_screens.dart';
import 'screens/ai_shelf_audit_screen.dart';
import 'screens/shift_shelf_reports_screen.dart';
import 'screens/auth_screens.dart';
import 'screens/barcodes_screen.dart';
import 'screens/ms_screens.dart';
import 'screens/inventory_checks_screen.dart';
import 'screens/pos_screen.dart';
import 'screens/portal.dart';
import 'screens/reconciliation_screen.dart';
import 'screens/store_operations_screens.dart';
import 'screens/transfer_screen.dart';
import 'screens/cash_register_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: MaxidiApp()));
}

final routerProvider = Provider<GoRouter>((ref) {
  final auth = ref.read(authControllerProvider);
  final router = GoRouter(
    initialLocation: '/login',
    refreshListenable: auth,
    redirect: (context, state) {
      if (!auth.isReady) return null;
      final path = state.uri.path;
      final isPublic = path == '/login' || path == '/forgot-password';
      if (!auth.isAuthenticated) return isPublic ? null : '/login';

      final home = switch (auth.role) {
        'ADMIN' => '/admin/revenue',
        'POS' => '/pos',
        _ => '/dashboard',
      };
      if (isPublic || path == '/') return home;
      final isAdminPath = path.startsWith('/admin/');
      const sharedOperations = {
        '/sales-report',
        '/stores-map',
        '/write-offs',
        '/barcodes',
        '/audit',
      };
      if (auth.role == 'ADMIN' &&
          !isAdminPath &&
          path != '/shelf-audit' &&
          !sharedOperations.contains(path)) {
        return home;
      }
      if (auth.role != 'ADMIN' && isAdminPath) return home;
      if (auth.role == 'POS' && path != '/pos' && path != '/shift-shelf-report') return home;
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      GoRoute(
        path: '/forgot-password',
        builder: (context, state) => const ForgotPasswordScreen(),
      ),
      ShellRoute(
        builder: (context, state, child) => PortalShell(child: child),
        routes: [
          GoRoute(
            path: '/dashboard',
            builder: (context, state) => const MsDashboardScreen(),
          ),
          GoRoute(path: '/pos', builder: (context, state) => const PosScreen()),
          GoRoute(
            path: '/reconciliation',
            builder: (context, state) => const StoreCashRegisterScreen(),
          ),
          GoRoute(
            path: '/cash-registers',
            builder: (context, state) => const DailyCashRegisterScreen(),
          ),
          GoRoute(
            path: '/shelf',
            builder: (context, state) => const ShelfScreen(),
          ),
          GoRoute(
            path: '/inbound',
            builder: (context, state) => const InboundScreen(),
          ),
          GoRoute(
            path: '/audit',
            builder: (context, state) => const InventoryChecksScreen(),
          ),
          GoRoute(
            path: '/shelf-audit',
            builder: (context, state) => const _ShelfAuditTabs(),
          ),
          GoRoute(
            path: '/shift-shelf-report',
            builder: (context, state) => const ShiftShelfReportsScreen(),
          ),
          GoRoute(
            path: '/sales-report',
            builder: (context, state) => const SalesReportScreen(),
          ),
          GoRoute(
            path: '/stores-map',
            builder: (context, state) => const StoresMapScreen(),
          ),
          GoRoute(
            path: '/transfers',
            builder: (context, state) => const TransferScreen(),
          ),
          GoRoute(
            path: '/write-offs',
            builder: (context, state) => const GoodsIssueScreen(),
          ),
          GoRoute(
            path: '/barcodes',
            builder: (context, state) => const BarcodesScreen(),
          ),
          GoRoute(
            path: '/admin/revenue',
            builder: (context, state) => const AdminRevenueScreen(),
          ),
          GoRoute(
            path: '/admin/accounts',
            builder: (context, state) => const AdminAccountsScreen(),
          ),
          GoRoute(
            path: '/admin/catalog',
            builder: (context, state) => const AdminCatalogScreen(),
          ),
          GoRoute(
            path: '/admin/prices',
            builder: (context, state) => const RetailPriceScreen(),
          ),
          GoRoute(
            path: '/admin/orders',
            builder: (context, state) => const AdminOrdersScreen(),
          ),
        ],
      ),
      GoRoute(
        path: '/',
        redirect: (context, state) => switch (auth.role) {
          'ADMIN' => '/admin/revenue',
          'POS' => '/pos',
          _ => '/dashboard',
        },
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class _ShelfAuditTabs extends StatelessWidget {
  const _ShelfAuditTabs();

  @override
  Widget build(BuildContext context) => const DefaultTabController(
    length: 2,
    child: Column(
      children: [
        Material(
          color: Colors.white,
          child: TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: 'Báo cáo cuối ca (Gemini Vision)'),
              Tab(text: 'Quét kệ YOLO11n (CV)'),
            ],
          ),
        ),
        Expanded(child: TabBarView(children: [
          ShiftShelfReportsScreen(),
          AiShelfAuditScreen(),
        ])),
      ],
    ),
  );
}

class MaxidiApp extends ConsumerWidget {
  const MaxidiApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    const primary = Color(0xff0284c7);
    const highlight = Color(0xff38bdf8);
    const blueTint = Color(0xffe0f2fe);
    const secondary = Color(0xffdb2777);
    const pinkTint = Color(0xfffce7f3);
    const ink = Color(0xff0f172a);
    const mutedInk = Color(0xff475569);
    const border = Color(0xffcbd5e1);
    return MaterialApp.router(
      title: 'MAXIDI Smart Store',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      builder: (context, child) => DefaultTextStyle.merge(
        style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        child: child ?? const SizedBox.shrink(),
      ),
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: const ColorScheme.light(
          primary: primary,
          onPrimary: Colors.white,
          primaryContainer: blueTint,
          onPrimaryContainer: ink,
          secondary: secondary,
          onSecondary: Colors.white,
          secondaryContainer: pinkTint,
          onSecondaryContainer: ink,
          tertiary: highlight,
          onTertiary: ink,
          surface: Colors.white,
          onSurface: ink,
          onSurfaceVariant: mutedInk,
          error: Color(0xffb42318),
        ),
        scaffoldBackgroundColor: const Color(0xfff4f7fb),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: const BorderSide(color: border),
          ),
        ),
        dataTableTheme: const DataTableThemeData(
          headingRowHeight: 40,
          dataRowMinHeight: 36,
          dataRowMaxHeight: 40,
          horizontalMargin: 12,
          columnSpacing: 18,
          dividerThickness: .6,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: const BorderSide(color: border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: const BorderSide(color: border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: const BorderSide(color: primary, width: 1.5),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Colors.white,
            minimumSize: const Size(44, 42),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
          ),
        ),
        chipTheme: const ChipThemeData(
          backgroundColor: blueTint,
          selectedColor: blueTint,
          secondarySelectedColor: pinkTint,
          side: BorderSide.none,
        ),
        dividerTheme: const DividerThemeData(
          color: border,
          thickness: .7,
          space: 1,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xfff4f7fb),
          surfaceTintColor: Colors.transparent,
        ),
      ),
    );
  }
}
