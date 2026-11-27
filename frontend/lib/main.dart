import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth_controller.dart';
import 'screens/admin_screens.dart';
import 'screens/auth_screens.dart';
import 'screens/ms_screens.dart';
import 'screens/portal.dart';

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

      final home = auth.role == 'ADMIN' ? '/admin/revenue' : '/dashboard';
      if (isPublic || path == '/') return home;
      final isAdminPath = path.startsWith('/admin/');
      if (auth.role == 'ADMIN' && !isAdminPath) return home;
      if (auth.role == 'MS' && isAdminPath) return home;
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
            path: '/admin/orders',
            builder: (context, state) => const AdminOrdersScreen(),
          ),
        ],
      ),
      GoRoute(
        path: '/',
        redirect: (context, state) =>
            auth.role == 'ADMIN' ? '/admin/revenue' : '/dashboard',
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
    const seed = Color(0xff08766e);
    return MaterialApp.router(
      title: 'MAXIDI Smart Store',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          primary: const Color(0xff075e58),
          secondary: const Color(0xffed8a24),
          surface: const Color(0xfff8faf9),
        ),
        scaffoldBackgroundColor: const Color(0xfff5f8f7),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0xffe7eeeb)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xffdce7e3)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xffdce7e3)),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 13,
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xfff5f8f7),
          surfaceTintColor: Colors.transparent,
        ),
      ),
    );
  }
}
