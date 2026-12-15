import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const apiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://localhost:3000',
);

class TokenStore {
  static const _accessKey = 'maxidi.access_token';
  static const _refreshKey = 'maxidi.refresh_token';

  Future<String?> get accessToken async =>
      (await SharedPreferences.getInstance()).getString(_accessKey);

  Future<String?> get refreshToken async =>
      (await SharedPreferences.getInstance()).getString(_refreshKey);

  Future<void> save(String access, String refresh) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_accessKey, access);
    await preferences.setString(_refreshKey, refresh);
  }

  Future<void> clear() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_accessKey);
    await preferences.remove(_refreshKey);
  }
}

class ApiClient {
  ApiClient({TokenStore? tokenStore})
    : tokenStore = tokenStore ?? TokenStore(),
      dio = Dio(
        BaseOptions(
          baseUrl: apiBaseUrl,
          connectTimeout: const Duration(seconds: 60),
          receiveTimeout: const Duration(seconds: 60),
          sendTimeout: const Duration(seconds: 60),
          headers: const {'content-type': 'application/json'},
        ),
      ) {
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final token = await this.tokenStore.accessToken;
          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          handler.next(options);
        },
        onError: (error, handler) async {
          final request = error.requestOptions;
          if (error.response?.statusCode != 401 ||
              request.extra['retried'] == true ||
              request.path.endsWith('/api/auth/refresh') ||
              request.path.endsWith('/api/auth/login')) {
            handler.next(error);
            return;
          }

          final refreshed = await _refresh();
          if (!refreshed) {
            await this.tokenStore.clear();
            onSessionExpired?.call();
            handler.next(error);
            return;
          }

          request.extra['retried'] = true;
          request.headers['Authorization'] =
              'Bearer ${await this.tokenStore.accessToken}';
          try {
            handler.resolve(await dio.fetch<dynamic>(request));
          } on DioException catch (retryError) {
            handler.next(retryError);
          }
        },
      ),
    );
  }

  final Dio dio;
  final TokenStore tokenStore;
  Future<bool>? _refreshing;
  void Function()? onSessionExpired;

  Future<bool> _refresh() => _refreshing ??= _performRefresh().whenComplete(() {
    _refreshing = null;
  });

  Future<bool> _performRefresh() async {
    final refreshToken = await tokenStore.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) return false;
    final refreshDio = Dio(
      BaseOptions(
        baseUrl: apiBaseUrl,
        connectTimeout: const Duration(seconds: 60),
        receiveTimeout: const Duration(seconds: 60),
        sendTimeout: const Duration(seconds: 60),
        headers: const {'content-type': 'application/json'},
      ),
    );
    try {
      final response = await refreshDio.post<Map<String, dynamic>>(
        '/api/auth/refresh',
        data: {'refresh_token': refreshToken},
      );
      final access = response.data?['access_token'] as String?;
      final refresh = response.data?['refresh_token'] as String?;
      if (access == null || refresh == null) return false;
      await tokenStore.save(access, refresh);
      return true;
    } on DioException {
      return false;
    } finally {
      refreshDio.close(force: true);
    }
  }

  Future<void> dispose() async => dio.close(force: true);
}

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient();
  ref.onDispose(() => unawaited(client.dispose()));
  return client;
});
