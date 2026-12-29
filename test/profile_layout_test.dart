import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/profile/profile_screen.dart';
import 'package:evyahe/features/profile/profile_settings_screens.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

Widget profile(AppState state) => ChangeNotifierProvider.value(
  value: state,
  child: const MaterialApp(home: Scaffold(body: ProfileScreen())),
);

void main() {
  for (final role in PlatformRole.values) {
    testWidgets(
      'private account details and existing settings for ${role.name}',
      (tester) async {
        final store = FakeStore()..role = role;
        final state = AppState.remote(store);
        addTearDown(state.dispose);
        const email = 'driver@example.test';
        await state.signInWithPassword(email, 'correct-horse');
        await tester.pumpWidget(profile(state));
        await tester.pumpAndSettle();
        expect(find.text(state.me.name), findsOneWidget);
        expect(find.text(email), findsOneWidget);
        expect(find.text(role.label), findsNothing);
        expect(find.byType(Tag), findsNothing);
        expect(find.text('Switch sample account'), findsNothing);
        final driver =
            role == PlatformRole.member || role == PlatformRole.guest;
        expect(find.text('My EV'), driver ? findsOneWidget : findsNothing);
        expect(
          find.text('Communities and activity'),
          driver ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.text('Edit profile'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Role'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(role.label), findsOneWidget);
        expect(find.byType(Tag), findsNothing);
        expect(state.isAdmin, role == PlatformRole.admin);
        await tester.tap(find.bySemanticsLabel('Back'));
        await tester.pumpAndSettle();
        for (final (title, screen) in [
          ('Notification settings', NotificationSettingsScreen),
          ('Privacy', PrivacyScreen),
          ('Password and security', ChangePasswordScreen),
        ]) {
          await tester.scrollUntilVisible(find.text(title), 120);
          await tester.pumpAndSettle();
          await tester.tap(find.text(title));
          await tester.pumpAndSettle();
          expect(find.byType(screen), findsOneWidget);
          await tester.tap(find.bySemanticsLabel('Back'));
          await tester.pumpAndSettle();
        }
        expect(store.writes, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
        store.user = 'other-session';
        expect(state.accountEmail, isNull);
        state.signOut();
        expect(state.accountEmail, isNull);
      },
    );
  }

  testWidgets(
    'long personal details wrap on a compact screen with large text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 600);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final state = AppState.remote(FakeStore());
      addTearDown(state.dispose);
      const email = 'mika.santos.longaddress+driving@example.test';
      await state.signInWithPassword(email, 'correct-horse');
      state.me.username = 'mika_santos';
      await tester.pumpWidget(profile(state));
      await tester.pumpAndSettle();
      expect(
        tester.getBottomLeft(find.byType(ProfileAvatar)).dy,
        lessThan(tester.getTopLeft(find.text(state.me.name)).dy),
      );
      expect(find.text(email), findsOneWidget);
      expect(find.text('@mika_santos · Makati'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Sign out'), 180);
      await tester.pumpAndSettle();
      expect(find.text('Sign out').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sample accounts keep photo and switch controls without a fake email',
    (tester) async {
      final state = AppState();
      addTearDown(state.dispose);
      state.signIn(state.demoAccounts.first);
      state.me.region = '';
      state.me.username = null;
      await tester.pumpWidget(profile(state));
      await tester.pumpAndSettle();
      expect(state.accountEmail, isNull);
      expect(find.textContaining('@'), findsNothing);
      await tester.tap(find.byType(ProfileAvatar));
      await tester.pumpAndSettle();
      expect(find.text('Choose a photo'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Switch sample account'), 120);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Switch sample account'));
      await tester.pumpAndSettle();
      expect(find.text(state.demoAccounts.last.name), findsOneWidget);
    },
  );
}
