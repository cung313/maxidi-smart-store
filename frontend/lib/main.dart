import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth_controller.dart';
import 'screens/admin_screens.dart';
import 'screens/ai_shelf_audit_screen.dart';
import 'screens/auth_screens.dart';
import 'screens/ms_screens.dart';
import 'screens/pos_screen.dart';
import 'screens/portal.dart';
import 'screens/reconciliation_screen.dart';
import 'screens/store_operations_screens.dart';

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
      const sharedOperations = {'/sales-report', '/stores-map', '/write-offs'};
      if (auth.role == 'ADMIN' &&
          !isAdminPath &&
          path != '/shelf-audit' &&
          !sharedOperations.contains(path)) {
        return home;
      }
      if (auth.role != 'ADMIN' && isAdminPath) return home;
      if (auth.role == 'POS' && path != '/pos') return home;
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
            path: '/shelf',
            builder: (context, state) => const ShelfScreen(),
          ),
          GoRoute(
            path: '/inbound',
            builder: (context, state) => const InboundScreen(),
          ),
          GoRoute(
            path: '/audit',
            builder: (context, state) => const ShelfAuditScreen(),
          ),
          GoRoute(
            path: '/shelf-audit',
            builder: (context, state) => const AiShelfAuditScreen(),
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
            path: '/write-offs',
            builder: (context, state) => const GoodsIssueScreen(),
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

class MaxidiApp extends ConsumerWidget {
  const MaxidiApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    const navy = Color(0xff0f2942);
    const red = Color(0xffc8102e);
    const border = Color(0xffe2e8f0);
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
        colorScheme: ColorScheme.fromSeed(
          seedColor: navy,
          primary: navy,
          secondary: red,
          error: const Color(0xffb42318),
          surface: Colors.white,
        ),
        scaffoldBackgroundColor: const Color(0xfff8fafc),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: const BorderSide(color: border),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: border),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 13,
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xfff8fafc),
          surfaceTintColor: Colors.transparent,
        ),
      ),
    );
  }
}
