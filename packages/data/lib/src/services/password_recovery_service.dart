import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:noel_core/noel_core.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum RecoveryError implements Exception {
  invalidCode,
  expiredSession,
  samePassword,
  weakPassword,
  rateLimited,
  unavailable,
}

/// One recovery attempt. Never install the temporary session in GoTrue:
/// verifyOTP broadcasts it to other tabs, even with a separate SDK client.
class PasswordRecoveryService {
  PasswordRecoveryService(this._auth, {http.Client? client})
    : _client = client ?? http.Client();

  final GoTrueClient _auth;
  final http.Client _client;
  static const codeLength = 6;
  static const _timeout = Duration(seconds: 20);
  static const _url = '${EnvConfig.supabaseUrl}/auth/v1';
  String? _token;
  String? _email;

  Future<void> sendCode(String email) async {
    if (_token != null) throw RecoveryError.expiredSession;
    try {
      await _auth.resetPasswordForEmail(email).timeout(_timeout);
    } on AuthException catch (error) {
      if (error.statusCode == '429') throw RecoveryError.rateLimited;
      // Do not disclose whether the account exists.
      if (error.code != 'user_not_found') throw RecoveryError.unavailable;
    } catch (_) {
      throw RecoveryError.unavailable;
    }
    _email = email;
  }

  Future<void> verifyCode(String code) async {
    final email = _email;
    if (email == null ||
        _token != null ||
        code.length != codeLength ||
        code.contains(RegExp(r'[^0-9]'))) {
      throw RecoveryError.invalidCode;
    }
    final result = await _request('verify', {
      'type': 'recovery',
      'email': email,
      'token': code,
    });
    final token = result['access_token'];
    final user = result['user'];
    if (token is! String ||
        token.isEmpty ||
        user is! Map ||
        user['email']?.toString().toLowerCase() != email.toLowerCase()) {
      throw RecoveryError.invalidCode;
    }
    _token = token;
  }

  Future<void> updatePassword(String password) async {
    if (_token == null) throw RecoveryError.expiredSession;
    final result = await _request('user', {'password': password});
    if (result['email']?.toString().toLowerCase() != _email?.toLowerCase()) {
      throw RecoveryError.unavailable;
    }
  }

  Future<Map<String, dynamic>> _request(
    String path,
    Map<String, String> body,
  ) async {
    final updating = path == 'user';
    final headers = {
      'apikey': EnvConfig.supabaseAnonKey,
      'Content-Type': 'application/json',
      'X-Supabase-Api-Version': '2024-01-01',
      if (updating) 'Authorization': 'Bearer $_token',
    };
    try {
      final request = updating ? _client.put : _client.post;
      final response = await request(
        Uri.parse('$_url/$path'),
        headers: headers,
        body: jsonEncode(body),
      ).timeout(_timeout);
      final status = response.statusCode;
      if (status == 429) throw RecoveryError.rateLimited;
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (status == 200) return data;
      if (status >= 500) throw RecoveryError.unavailable;
      if (!updating) throw RecoveryError.invalidCode;
      if (status == 401 || status == 403) throw RecoveryError.expiredSession;
      throw switch (data['error_code'] ?? data['code']) {
        'same_password' => RecoveryError.samePassword,
        'weak_password' => RecoveryError.weakPassword,
        'session_expired' ||
        'session_not_found' => RecoveryError.expiredSession,
        _ => RecoveryError.unavailable,
      };
    } on RecoveryError {
      rethrow;
    } catch (_) {
      // Never forward a body, token or credential in an error message.
      throw RecoveryError.unavailable;
    }
  }

  Future<void> close() async {
    final token = _token;
    _email = null;
    _token = null;
    try {
      if (token != null) {
        await _client
            .post(
              Uri.parse('$_url/logout?scope=local'),
              headers: {
                'apikey': EnvConfig.supabaseAnonKey,
                'Authorization': 'Bearer $token',
              },
            )
            .timeout(const Duration(seconds: 5));
      }
    } catch (_) {
      // Cleanup is best effort. No credentials are persisted or refreshed.
    } finally {
      _client.close();
    }
  }
}
