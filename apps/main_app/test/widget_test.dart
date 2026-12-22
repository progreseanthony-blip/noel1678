import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:noel_app/src/features/auth/presentation/pages/signin_page.dart';
import 'package:noel_data/noel_data.dart';

class _MemoryStorage implements GotrueAsyncStorage {
  @override
  Future<String?> getItem({required String key}) async => null;
  @override
  Future<void> removeItem({required String key}) async {}
  @override
  Future<void> setItem({required String key, required String value}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await Supabase.initialize(
      url: 'https://example.invalid',
      anonKey: 'test',
      authOptions: FlutterAuthClientOptions(
        pkceAsyncStorage: _MemoryStorage(),
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: const EmptyLocalStorage(),
        authFlowType: AuthFlowType.implicit,
      ),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  testWidgets('Sign-in opens recovery with the editable login email', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SignInPage())),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, ' crew@example.test ');
    final forgot = find.text('Forgot password?');
    await tester.ensureVisible(forgot);
    await tester.tap(forgot);
    await tester.pumpAndSettle();
    expect(find.text('Send code'), findsOneWidget);
    expect(find.text('crew@example.test'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'changed@example.test');
    expect(find.text('changed@example.test'), findsOneWidget);
  });
}
