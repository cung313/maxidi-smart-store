import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/api_client.dart';
import '../core/auth_controller.dart' hide Json;
import '../core/format.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _error = null);
    try {
      await ref
          .read(authControllerProvider)
          .login(_username.text.trim(), _password.text);
    } on DioException catch (error) {
      if (mounted) setState(() => _error = apiError(error));
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  void _fill(String username) {
    _username.text = username;
    _password.text = '123456';
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    if (!auth.isReady) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth > 680;
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: Flex(
                    direction: wide ? Axis.horizontal : Axis.vertical,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (wide)
                        Expanded(
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 560),
                            padding: const EdgeInsets.all(42),
                            color: const Color(0xff075e58),
                            child: const _BrandPanel(),
                          ),
                        ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.all(36),
                          child: Form(
                            key: _formKey,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!wide) const _BrandPanel(compact: true),
                                Text(
                                  'Đăng nhập',
                                  style: Theme.of(
                                    context,
                                  ).textTheme.headlineSmall,
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'Truy cập không gian vận hành cửa hàng MAXIDI.',
                                ),
                                const SizedBox(height: 24),
                                TextFormField(
                                  controller: _username,
                                  decoration: const InputDecoration(
                                    labelText: 'Tài khoản hoặc email',
                                    prefixIcon: Icon(Icons.person_outline),
                                  ),
                                  validator: (value) =>
                                      value == null || value.trim().isEmpty
                                      ? 'Vui lòng nhập tài khoản.'
                                      : null,
                                  onFieldSubmitted: (_) => _login(),
                                ),
                                const SizedBox(height: 14),
                                TextFormField(
                                  controller: _password,
                                  obscureText: _obscure,
                                  decoration: InputDecoration(
                                    labelText: 'Mật khẩu',
                                    prefixIcon: const Icon(Icons.lock_outline),
                                    suffixIcon: IconButton(
                                      onPressed: () =>
                                          setState(() => _obscure = !_obscure),
                                      icon: Icon(
                                        _obscure
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                      ),
                                    ),
                                  ),
                                  validator: (value) =>
                                      value == null || value.isEmpty
                                      ? 'Vui lòng nhập mật khẩu.'
                                      : null,
                                  onFieldSubmitted: (_) => _login(),
                                ),
                                if (_error != null) ...[
                                  const SizedBox(height: 12),
                                  Text(
                                    _error!,
                                    style: TextStyle(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 18),
                                FilledButton(
                                  onPressed: auth.isBusy ? null : _login,
                                  child: auth.isBusy
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('Đăng nhập'),
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton(
                                    onPressed: () =>
                                        context.go('/forgot-password'),
                                    child: const Text('Quên mật khẩu?'),
                                  ),
                                ),
                                const Divider(height: 24),
                                Text(
                                  'Tài khoản demo',
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () => _fill('admin'),
                                      icon: const Icon(
                                        Icons.admin_panel_settings,
                                      ),
                                      label: const Text('Admin · admin'),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: () => _fill('ms001'),
                                      icon: const Icon(Icons.storefront),
                                      label: const Text('Cửa hàng · ms001'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Mật khẩu demo: 123456',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _BrandPanel extends StatelessWidget {
  const _BrandPanel({this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: compact
        ? MainAxisAlignment.start
        : MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(Icons.store_mall_directory, color: Colors.white, size: 42),
      const SizedBox(height: 16),
      Text(
        'MAXIDI',
        style: Theme.of(context).textTheme.headlineMedium?.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.4,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        'Smart Store · Vận hành bán lẻ thống nhất',
        style: TextStyle(color: Colors.white.withValues(alpha: .83)),
      ),
      if (!compact) ...[
        const SizedBox(height: 30),
        const _BrandPoint(
          icon: Icons.point_of_sale,
          label: 'Bán hàng nhanh, tồn kho rõ',
        ),
        const _BrandPoint(
          icon: Icons.query_stats,
          label: 'Dự báo nhập hàng thông minh',
        ),
        const _BrandPoint(
          icon: Icons.insights,
          label: 'Số liệu chuỗi theo thời gian',
        ),
      ],
      if (compact) const SizedBox(height: 26),
    ],
  );
}

class _BrandPoint extends StatelessWidget {
  const _BrandPoint({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Row(
      children: [
        Icon(icon, color: const Color(0xffffb259)),
        const SizedBox(width: 12),
        Text(label, style: const TextStyle(color: Colors.white)),
      ],
    ),
  );
}

class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  ConsumerState<ForgotPasswordScreen> createState() =>
      _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends ConsumerState<ForgotPasswordScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _sent = false;
  bool _busy = false;
  String? _message;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    final api = ref.read(apiClientProvider).dio;
    try {
      if (!_sent) {
        final response = await api.post<Json>(
          '/api/auth/forgot-password',
          data: {'email': _email.text.trim()},
        );
        setState(() {
          _sent = true;
          _message = response.data?['message']?.toString();
        });
      } else {
        final response = await api.post<Json>(
          '/api/auth/verify-otp',
          data: {
            'email': _email.text.trim(),
            'otp_code': _code.text.trim(),
            'new_password': _password.text,
          },
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                response.data?['message']?.toString() ?? 'Đã đổi mật khẩu.',
              ),
            ),
          );
          context.go('/login');
        }
      }
    } on DioException catch (error) {
      setState(() => _error = apiError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        onPressed: () => context.go('/login'),
        icon: const Icon(Icons.arrow_back),
      ),
      title: const Text('Khôi phục mật khẩu'),
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Nhập email tài khoản. Mã xác thực có hiệu lực trong 10 phút.',
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              if (_sent) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _code,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: 'Mã OTP 6 chữ số',
                  ),
                ),
                TextField(
                  controller: _password,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Mật khẩu mới (tối thiểu 8 ký tự)',
                  ),
                ),
              ],
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(
                  _message!,
                  style: const TextStyle(color: Color(0xff21865a)),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: Text(
                  _busy
                      ? 'Đang xử lý…'
                      : _sent
                      ? 'Xác nhận OTP'
                      : 'Gửi mã xác thực',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
