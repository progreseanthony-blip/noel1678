import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:noel_data/noel_data.dart';

void main() {
  const email = 'crew@example.test';
  const code = '002400';
  const session =
      '{"access_token":"temporary","user":{"email":"crew@example.test"}}';
  late GoTrueClient auth;
  late PasswordRecoveryService recovery;
  late List<http.Request> requests;
  late List<http.Response> responses;

  setUp(() {
    requests = [];
    responses = [];
    final client = MockClient((request) async {
      requests.add(request);
      return responses.removeAt(0);
    });
    auth = GoTrueClient(
      url: 'https://example.test/auth/v1',
      autoRefreshToken: false,
      httpClient: client,
      flowType: AuthFlowType.implicit,
    );
    recovery = PasswordRecoveryService(auth, client: client);
  });

  tearDown(() {
    auth.dispose();
  });

  test(
    'email OTP only authorizes a temporary, isolated password change',
    () async {
      responses.addAll([
        http.Response('{}', 200),
        http.Response(session, 200),
        http.Response('{"email":"$email"}', 200),
        http.Response('', 204),
      ]);
      await recovery.sendCode(email);
      await recovery.verifyCode(code);
      expect(auth.currentSession, isNull);
      await recovery.updatePassword('new password');
      await recovery.close();
      expect(auth.currentSession, isNull);
      expect(requests.map((r) => '${r.method} ${r.url.path}'), [
        'POST /auth/v1/recover',
        'POST /auth/v1/verify',
        'PUT /auth/v1/user',
        'POST /auth/v1/logout',
      ]);
      expect(jsonDecode(requests[0].body)['email'], email);
      expect(jsonDecode(requests[1].body), {
        'email': email,
        'token': code,
        'type': 'recovery',
      });
      expect(requests[1].headers['authorization'], isNull);
      expect(requests[2].headers['authorization'], 'Bearer temporary');
      expect(jsonDecode(requests[2].body), {'password': 'new password'});
      expect(requests.last.url.queryParameters['scope'], 'local');
      expect(requests.last.headers['authorization'], 'Bearer temporary');
      await expectLater(
        recovery.updatePassword('another password'),
        throwsA(RecoveryError.expiredSession),
      );
    },
  );

  test(
    'invalid codes and wrong identities cannot change the password',
    () async {
      responses.addAll([
        http.Response('{}', 200),
        http.Response('{"msg":"redact $code"}', 403),
        http.Response(session.replaceFirst('crew', 'someone'), 200),
        http.Response('{"access_token":""}', 200),
      ]);
      await recovery.sendCode(email);
      for (final badCode in ['12345', 'a12345', '00112233']) {
        await expectLater(
          recovery.verifyCode(badCode),
          throwsA(RecoveryError.invalidCode),
        );
      }
      expect(requests, hasLength(1));
      for (var attempt = 0; attempt < 3; attempt++) {
        await expectLater(
          recovery.verifyCode(code),
          throwsA(RecoveryError.invalidCode),
        );
        await expectLater(
          recovery.updatePassword('another password'),
          throwsA(RecoveryError.expiredSession),
        );
      }
      await recovery.close();
      expect(requests, hasLength(4));
      expect(auth.currentSession, isNull);
    },
  );

  test(
    'rate limits, unknown email and password policy errors use safe messages',
    () async {
      responses.addAll([
        http.Response('{"msg":"redact $email"}', 429),
        http.Response('{"error_code":"user_not_found"}', 400),
        http.Response(session, 200),
        http.Response('{"code":"same_password","msg":"redact secret"}', 422),
        http.Response('{"error_code":"weak_password"}', 422),
        http.Response('redact secret', 503),
        http.Response('{}', 200),
        http.Response('{"code":"session_expired"}', 401),
        http.Response('', 401),
      ]);
      await expectLater(
        recovery.sendCode(email),
        throwsA(RecoveryError.rateLimited),
      );
      await recovery.sendCode(email);
      await recovery.verifyCode(code);
      for (final error in [
        RecoveryError.samePassword,
        RecoveryError.weakPassword,
        RecoveryError.unavailable,
        RecoveryError.unavailable,
        RecoveryError.expiredSession,
      ]) {
        await expectLater(recovery.updatePassword('secret'), throwsA(error));
      }
      await recovery.close();
      expect(auth.currentSession, isNull);
    },
  );
}
