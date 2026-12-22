import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noel_app/src/features/auth/presentation/widgets/password_recovery_dialog.dart';
import 'package:noel_data/noel_data.dart';

class _FakeRecovery implements PasswordRecoveryService {
  final calls = <String>[];
  bool rejectPassword = false;

  @override
  Future<void> sendCode(String email) async => calls.add(email);

  @override
  Future<void> verifyCode(String code) async {
    calls.add('verify');
    if (code != '008800') throw RecoveryError.invalidCode;
  }

  @override
  Future<void> updatePassword(String password) async {
    calls.add('update');
    if (rejectPassword) throw RecoveryError.weakPassword;
  }

  @override
  Future<void> close() async => calls.add('close');
}

void main() {
  late _FakeRecovery recovery;
  String? result;

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    recovery = _FakeRecovery();
    result = null;
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: context,
                  useSafeArea: false,
                  barrierDismissible: false,
                  builder: (_) => PasswordRecoveryDialog(
                    initialEmail: 'crew@example.test',
                    recovery: recovery,
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, 'Open');
  }

  final fields = find.byType(TextField);
  Future<void> enterReset(WidgetTester tester) async {
    await tester.enterText(fields.first, '008800');
    await tester.enterText(fields.at(1), 'new password');
    await tester.enterText(fields.last, 'new password');
  }

  testWidgets(
    'two screens validate and verify a six-digit code before updating',
    (tester) async {
      await open(tester);
      expect(find.text('crew@example.test'), findsOneWidget);
      await tester.enterText(fields, 'invalid');
      await tap(tester, 'Send code');
      expect(recovery.calls, isEmpty);
      await tester.enterText(fields, ' field@example.test ');
      await tap(tester, 'Send code');
      expect(fields, findsNWidgets(3));
      expect(
        tester
            .widgetList<TextField>(fields)
            .skip(1)
            .every((e) => e.obscureText),
        isTrue,
      );
      for (final code in ['12345', '12345678']) {
        await tester.enterText(fields.first, code);
        await tap(tester, 'Update password');
        expect(
          find.text('Enter the 6-digit code from your email.'),
          findsOneWidget,
        );
      }
      await tester.enterText(fields.first, '123456');
      await tester.enterText(fields.at(1), 'new password');
      await tap(tester, 'Update password');
      expect(find.text('Passwords do not match.'), findsOneWidget);
      expect(recovery.calls, ['field@example.test']);
      await tester.enterText(fields.last, 'new password');
      await tap(tester, 'Update password');
      expect(find.textContaining('Invalid or expired'), findsOneWidget);
      expect(result, isNull);
      expect(recovery.calls, ['field@example.test', 'verify']);
      await tester.enterText(fields.first, '008800');
      await tap(tester, 'Update password');
      expect(result, 'field@example.test');
      expect(recovery.calls, [
        'field@example.test',
        'verify',
        'verify',
        'update',
        'close',
      ]);
    },
  );

  testWidgets('a rejected password can be corrected without reusing the code', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Send code');
    await enterReset(tester);
    recovery.rejectPassword = true;
    await tap(tester, 'Update password');
    expect(find.textContaining('Choose a stronger'), findsOneWidget);
    expect(find.text('Code verified'), findsOneWidget);
    expect(fields, findsNWidgets(2));
    expect(result, isNull);
    recovery.rejectPassword = false;
    await tester.enterText(fields.first, 'a better password');
    await tester.enterText(fields.last, 'a better password');
    await tap(tester, 'Update password');
    expect(result, 'crew@example.test');
    expect(recovery.calls, [
      'crew@example.test',
      'verify',
      'update',
      'update',
      'close',
    ]);
  });

  testWidgets('cancel after verification closes the temporary session', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, 'Send code');
    await enterReset(tester);
    recovery.rejectPassword = true;
    await tap(tester, 'Update password');
    await tap(tester, 'Cancel');
    expect(result, isNull);
    expect(recovery.calls, ['crew@example.test', 'verify', 'update', 'close']);
  });

  testWidgets('requesting a new code clears sensitive inputs', (tester) async {
    await open(tester);
    await tap(tester, 'Send code');
    await enterReset(tester);
    await tap(tester, 'Change email or request another code');
    expect(fields, findsOneWidget);
    await tap(tester, 'Send code');
    expect(
      tester
          .widgetList<TextField>(fields)
          .every((f) => f.controller!.text.isEmpty),
      isTrue,
    );
    await tap(tester, 'Cancel');
    expect(recovery.calls, ['crew@example.test', 'crew@example.test', 'close']);
  });
}
