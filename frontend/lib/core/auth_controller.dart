import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'api_client.dart';

typedef Json = Map<String, dynamic>;

String? jwtRole(String token) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    if (payload is Map<String, dynamic>) {
      final role = payload['role'];
      return role is String ? role : null;
    }
  } on FormatException {
    return null;
  }
  return null;
}

class AuthController extends ChangeNotifier {
  AuthController(this.api) {
    api.onSessionExpired = _expireSession;
    unawaited(restore());
  }

  final ApiClient api;
  Json? user;
  bool isReady = false;
  bool isBusy = false;

  bool get isAuthenticated => user != null;
  String? get role => user?['role'] as String?;
  String get displayName =>
      (user?['full_name'] as String?) ?? (user?['username'] as String?) ?? '';

  void _expireSession() {
    user = null;
    notifyListeners();
  }

  Future<void> restore() async {
    final token = await api.tokenStore.accessToken;
    if (token != null) {
      try {
        final response = await api.dio.get<Json>('/api/auth/me');
        user = response.data;
        if (jwtRole(token) != user?['role']) {
          throw const FormatException('JWT role does not match /me.');
        }
      } on DioException {
        await api.tokenStore.clear();
      } on FormatException {
        await api.tokenStore.clear();
      }
    }
    isReady = true;
    notifyListeners();
  }

  Future<void> login(String username, String password) async {
    isBusy = true;
    notifyListeners();
    try {
      final response = await api.dio.post<Json>(
        '/api/auth/login',
        data: {'username': username, 'password': password},
      );
      final data = response.data!;
      final access = data['access_token'] as String;
      final refresh = data['refresh_token'] as String;
      final claimsRole = jwtRole(access);
      final account = Map<String, dynamic>.from(data['user'] as Map);
      if (claimsRole != account['role']) {
        throw const FormatException(
          'Role in JWT does not match login response.',
        );
      }
      await api.tokenStore.save(access, refresh);
      user = account;
    } finally {
      isBusy = false;
      isReady = true;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    try {
      await api.dio.post<void>('/api/auth/logout');
    } on DioException {
      // Local logout must still complete when the network is unavailable.
    } finally {
      await api.tokenStore.clear();
      user = null;
      notifyListeners();
    }
  }
}

final authControllerProvider = ChangeNotifierProvider<AuthController>((ref) {
  return AuthController(ref.watch(apiClientProvider));
});
