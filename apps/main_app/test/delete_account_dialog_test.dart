import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noel_data/noel_data.dart';
import 'package:noel_app/src/features/auth/presentation/widgets/delete_account_dialog.dart';
import 'package:noel_app/src/features/access/access_pending_page.dart';

void main() {
  Future<void> open(
    WidgetTester tester,
    Future<void> Function(String) action,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (_) => DeleteAccountDialog(
                  email: 'test@example.test',
                  onDelete: action,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Pending users have a deletion entry without a project', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AccessPendingPage()));
    expect(find.text('Delete account'), findsOneWidget);
  });
  testWidgets('Cannot delete without a password or after canceling', (
    tester,
  ) async {
    await open(tester, (_) async => fail('unexpected request'));
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(DeleteAccountDialog), findsNothing);
  });
  testWidgets(
    'Requires a single confirmed operation, preserves password whitespace',
    (tester) async {
      final pending = Completer<void>();
      var calls = 0;
      await open(tester, (password) {
        expect(password, ' test ');
        calls++;
        return pending.future;
      });
      await tester.enterText(find.byType(TextField), ' test ');
      await tester.pump();
      await tester.tap(find.text('Delete permanently'));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      expect(calls, 1);
      pending.complete();
      await tester.pumpAndSettle();
      expect(find.byType(DeleteAccountDialog), findsNothing);
    },
  );

  for (final status in [403, 409, 503]) {
    testWidgets(
      'Server rejection $status keeps dialog open and clears password',
      (tester) async {
        await open(
          tester,
          (_) async => throw FunctionException(
            status: status,
            details: 'private details',
          ),
        );
        await tester.enterText(find.byType(TextField), 'test');
        await tester.pump();
        await tester.tap(find.text('Delete permanently'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(find.textContaining('private details'), findsNothing);
        expect(
          find.textContaining(
            {
              403: 'current password',
              409: 'administrator',
              503: 'could not confirm',
            }[status]!,
          ),
          findsOneWidget,
        );
      },
    );
  }
}
