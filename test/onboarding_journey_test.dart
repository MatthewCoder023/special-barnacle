import 'dart:async';

import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/auth/auth_screen.dart';
import 'package:evyahe/features/auth/getting_started_screen.dart';
import 'package:evyahe/features/auth/onboarding_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/main.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _Accounts extends FakeStore {
  bool confirmation = false;
  bool firstRun = true;
  bool profileOffline = false;
  Completer<void>? registrationDelay;
  String displayName = 'Sam Cruz';
  int registrations = 0;
  final auth = StreamController<void>.broadcast();

  @override
  Stream<void> get sessionChanges => auth.stream;

  @override
  Future<bool> signUp({
    required String email,
    required String password,
    required String name,
    required String region,
    required PlatformRole role,
  }) async {
    registrations++;
    expect(region, isEmpty);
    await registrationDelay?.future;
    this.email = email;
    displayName = name;
    this.role = role;
    isSignedIn = !confirmation;
    if (isSignedIn) auth.add(null);
    return isSignedIn;
  }

  @override
  Future<void> signIn(String email, String password) async {
    if (email != this.email || password != 'Sample1234') {
      throw RemoteException('Invalid login credentials');
    }
    isSignedIn = true;
  }

  @override
  Future<RemoteSnapshot> load() async {
    if (profileOffline) throw RemoteException('Profile unavailable');
    final data = await super.load();
    final profile = buildSnapshot({
      'profiles': [
        {
          'id': user,
          'role': role.name,
          'verification': 'none',
          'name': displayName,
          'show_getting_started': firstRun,
        },
      ],
    }).users.single;
    data.users[0] = profile;
    return data;
  }

  @override
  Future<void> update(
    String table,
    Map<String, dynamic> values,
    Map<String, Object> match,
  ) async {
    await super.update(table, values, match);
    if (table == 'profiles' && values['show_getting_started'] == false) {
      expect(match, {'id': user});
      firstRun = false;
    }
  }
}

Future<AppState> _launch(
  WidgetTester tester,
  _Accounts store, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool reduced = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(store.auth.close);
  final state = AppState.remote(store);
  addTearDown(state.dispose);
  await state.restoreSession();
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: state,
      child: SessionScope(
        child: MaterialApp(
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              textScaler: TextScaler.linear(scale),
            ),
            child: child!,
          ),
          home: const AppRoot(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return state;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder get _submit => find.descendant(
  of: find.byType(AuthScreen),
  matching: find.byType(AppButton),
);

Future<void> _registerForm(WidgetTester tester) async {
  final fields = find.byType(TextField);
  await tester.enterText(fields.first, ' sam@example.org ');
  await tester.enterText(fields.at(1), 'onlyletters');
  await tester.pumpAndSettle();
  expect(tester.widget<AppButton>(_submit).onTap, isNull);
  await tester.enterText(fields.at(1), 'Sample1234');
  await tester.testTextInput.receiveAction(TextInputAction.next);
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(fields.last).focusNode!.hasFocus, isTrue);
  await tester.enterText(fields.last, ' Sam Cruz ');
  await tester.pumpAndSettle();
  expect(tester.widget<AppButton>(_submit).onTap, isNotNull);
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  });
  testWidgets(
    'profile draft survives rejection and confirms only after retry',
    (tester) async {
      final store = _Accounts()..isSignedIn = true;
      final state = await _launch(tester, store);
      await _tap(tester, find.text('Edit profile'));
      await tester.enterText(find.byType(TextField).last, 'Pasig');
      final gate = store.writeDelay = Completer<void>();
      store.rejectTable = 'profiles';
      await tester.tap(find.text('Save'));
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Profile saved.'), findsNothing);
      expect(find.text('Please wait'), findsOneWidget);
      expect(state.me.region, isEmpty);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('permission'), findsOneWidget);
      expect(find.text('Pasig'), findsOneWidget);
      expect(state.me.region, isEmpty);
      expect(store.writes, isEmpty);
      store.rejectTable = null;
      await _tap(tester, find.text('Save'));
      expect(state.me.region, 'Pasig');
      expect(store.writes, hasLength(1));
      expect(find.text('Profile saved.'), findsOneWidget);
    },
    variant: mobile,
  );

  testWidgets(
    'My EV announces only the current vehicle state during a successful save',
    (tester) async {
      final store = _Accounts()..isSignedIn = true;
      final state = await _launch(tester, store);
      await _tap(tester, find.text('My EV'));
      await _tap(tester, find.text('Add your vehicle'));
      final gate = store.writeDelay = Completer<void>();
      await _tap(tester, find.text('BYD Atto 3'));
      final saving = find.bySemanticsLabel(RegExp('Saving vehicle'));
      expect(saving, findsOneWidget);
      expect(state.me.vehicle, isNull);
      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(state.me.vehicle?.name, 'BYD Atto 3');
      expect(saving, findsNothing);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('Tap to change')), findsOneWidget);
      expect(find.text('Vehicle added.'), findsOneWidget);
    },
    variant: mobile,
  );

  testWidgets(
    'My EV does not show an unconfirmed vehicle or lose the previous account state',
    (tester) async {
      final store = _Accounts()..isSignedIn = true;
      final state = await _launch(tester, store, reduced: true);
      await _tap(tester, find.text('My EV'));
      await _tap(tester, find.text('Add your vehicle'));
      store.rejectTable = 'profiles';
      final gate = store.writeDelay = Completer<void>();
      await _tap(tester, find.text('BYD Atto 3'));
      expect(find.text('Saving vehicle…'), findsOneWidget);
      expect(find.text('Vehicle added.'), findsNothing);
      expect(state.me.vehicle, isNull);
      gate.complete();
      await tester.pumpAndSettle();
      expect(state.me.vehicle, isNull);
      expect(find.text('Add your vehicle'), findsOneWidget);
      expect(find.textContaining('permission'), findsOneWidget);
      expect(store.writes, isEmpty);
    },
    variant: mobile,
  );

  test(
    'a pending save and queued vehicle change cannot cross sessions',
    () async {
      final store = FakeStore()..isSignedIn = true;
      final state = AppState.remote(store);
      addTearDown(state.dispose);
      await state.restoreSession();
      final gate = store.writeDelay = Completer<void>();
      final save = state.updateProfile(
        name: 'Previous session',
        region: 'Pasig',
      );
      final change = state.setVehicle(state.vehicleCatalog.first);
      await Future<void>.delayed(Duration.zero);
      state.signOut();
      store.isSignedIn = true;
      await state.restoreSession();
      gate.complete();
      expect(await save, isNotNull);
      expect(await change, isNotNull);
      expect(state.me.name, 'Mika Santos');
      expect(state.me.verification, VerificationStatus.verified);
      expect(store.writes, hasLength(1));
    },
  );

  testWidgets(
    'first launch through registration, profile, EV, Community and replay',
    (tester) async {
      final store = _Accounts();
      final state = await _launch(tester, store);
      await _tap(tester, find.text('Next'));
      await _tap(tester, find.text('Next'));
      await _tap(tester, find.text('Get started'));
      await _registerForm(tester);
      await _tap(tester, _submit);
      expect(store.registrations, 1);
      expect(store.email, 'sam@example.org');
      expect(store.displayName, 'Sam Cruz');
      expect(find.text('Welcome, Sam!'), findsOneWidget);
      expect(find.byType(AppShell), findsNothing);
      expect(state.locationAccess, isNull);
      await _tap(tester, find.text('Edit profile'));
      await tester.enterText(find.byType(TextField).last, 'Pasig');
      await _tap(tester, find.text('Save'));
      expect(find.text('Pasig'), findsOneWidget);
      await _tap(tester, find.text('My EV'));
      await _tap(tester, find.text('Add your vehicle'));
      await _tap(tester, find.text('BYD Atto 3'));
      await _tap(tester, find.bySemanticsLabel('Back'));
      expect(state.me.vehicle?.name, 'BYD Atto 3');
      expect(state.me.region, 'Pasig');
      await _tap(tester, find.text('Route'));
      expect(find.textContaining('Plan trip'), findsOneWidget);
      expect(state.locationAccess, isNull);
      await _tap(tester, find.text('Open Community'));
      final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
      expect(bar.tabs[bar.index].label, 'Community');
      expect(store.firstRun, isFalse);
      expect(store.writes.last.$3, {
        'id': store.user,
        'show_getting_started': false,
      });
      expect(store.writes, hasLength(3));
      // Let the existing vehicle-save toast finish before opening Profile.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await _tap(tester, find.bySemanticsLabel('Profile').hitTestable());
      await _tap(tester, find.text('Getting started'));
      await _tap(tester, find.text('Try the demos'));
      expect(find.text('Sign in'), findsNothing);
      await _tap(tester, find.text('Join'));
      await _tap(tester, find.text('Next'));
      await _tap(tester, find.text('Next'));
      await _tap(tester, find.text('Done'));
      expect(find.byType(GettingStartedScreen), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Back'));
      expect(find.text('Edit profile').hitTestable(), findsOneWidget);
      expect(store.writes, hasLength(3));
      expect(state.locationAccess, isNull);
      state.signOut();
      await tester.pumpAndSettle();
      await _tap(tester, find.text('Sign in'));
      await tester.enterText(find.byType(TextField).first, 'sam@example.org');
      await tester.enterText(find.byType(TextField).last, 'Sample1234');
      await _tap(tester, _submit);
      expect(find.byType(AppShell), findsOneWidget);
      expect(find.byType(GettingStartedScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'email confirmation, retry, provider setup and skip with reduced motion',
    (tester) async {
      final store = _Accounts()..confirmation = true;
      final state = await _launch(tester, store, reduced: true);
      await _tap(tester, find.text('Skip'));
      await _registerForm(tester);
      await _tap(tester, find.byTooltip('Show password'));
      expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).obscureText,
        isFalse,
      );
      await _tap(tester, find.text('Change'));
      await _tap(tester, find.text('Service provider'));
      await _tap(tester, _submit);
      expect(store.role, PlatformRole.provider);
      expect(state.currentUser, isNull);
      expect(find.textContaining('confirmation link'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).obscureText,
        isTrue,
      );
      await tester.enterText(find.byType(TextField).last, 'Incorrect123');
      await _tap(tester, _submit);
      expect(find.text('Invalid login credentials'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Sample1234');
      await _tap(tester, _submit);
      expect(find.text('Listings'), findsOneWidget);
      expect(find.text('My EV'), findsNothing);
      await _tap(tester, find.text('Skip'));
      expect(state.sessionRole, PlatformRole.provider);
      expect(store.writes, hasLength(1));
      expect(find.byType(AppShell), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  for (final role in PlatformRole.values) {
    testWidgets(
      'guide keeps the ${role.name} shell and all its modules intact',
      (tester) async {
        final store = _Accounts()
          ..isSignedIn = true
          ..role = role;
        final state = await _launch(tester, store);
        expect(find.byType(GettingStartedScreen), findsOneWidget);
        if (role == PlatformRole.guest) {
          expect(find.textContaining('open group'), findsOneWidget);
          expect(find.textContaining('Chats'), findsNothing);
        }
        await _tap(tester, find.text('Skip'));
        expect(store.firstRun, isFalse);
        final shell = tester.element(find.byType(AppShell));
        final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
        for (final (i, tab) in bar.tabs.indexed) {
          await tester.tap(
            find.descendant(
              of: find.byType(AppTabBar),
              matching: find.bySemanticsLabel(tab.label),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.widget<AppTabBar>(find.byType(AppTabBar)).index, i);
          expect(tester.element(find.byType(AppShell)), same(shell));
          expect(state.sessionRole, role);
          expect(tester.takeException(), isNull);
        }
        expect(
          store.writes.where((w) => w.$3.containsKey('show_getting_started')),
          hasLength(1),
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: mobile,
    );
  }

  for (final size in [const Size(320, 568), const Size(740, 340)]) {
    testWidgets(
      'large text demos and account controls stay reachable at $size',
      (tester) async {
        final store = _Accounts();
        await _launch(tester, store, size: size, scale: 1.8, reduced: true);
        await _tap(tester, find.text('Join'));
        await _tap(tester, find.text('Next'));
        await _tap(tester, find.text('RSVP'));
        await _tap(tester, find.text('Next'));
        await tester.ensureVisible(find.byType(Slider));
        await tester.pumpAndSettle();
        expect(find.byType(Slider).hitTestable(), findsOneWidget);
        await _tap(tester, find.text('Get started'));
        await _registerForm(tester);
        await _tap(tester, find.text('Change'));
        await _tap(tester, find.text('Prospective owner'));
        await _tap(tester, _submit);
        await _tap(tester, find.text('Analytics'));
        expect(find.textContaining('station reports'), findsOneWidget);
        await _tap(tester, find.text('Try the demos'));
        await _tap(tester, find.text('Close'));
        expect(find.byType(GettingStartedScreen), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'keyboard changes preserve entries and repeated taps send one registration',
    (tester) async {
      final store = _Accounts()..registrationDelay = Completer<void>();
      await _launch(tester, store, size: const Size(360, 680));
      await _tap(tester, find.text('Skip'));
      addTearDown(tester.view.resetViewInsets);
      tester.view.viewInsets = const FakeViewPadding(bottom: 284);
      await tester.pumpAndSettle();
      await _registerForm(tester);
      await tester.ensureVisible(_submit);
      await tester.pumpAndSettle();
      expect(_submit.hitTestable(), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text(' Sam Cruz '), findsOneWidget);
      await tester.tap(_submit);
      await tester.pump();
      await tester.tap(_submit);
      await tester.pump();
      expect(store.registrations, 1);
      store.registrationDelay!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(GettingStartedScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: mobile,
  );

  testWidgets(
    'profile failures do not tell a signed-in user to confirm an email',
    (tester) async {
      final store = _Accounts()..profileOffline = true;
      final state = await _launch(tester, store);
      await _tap(tester, find.text('Skip'));
      await _registerForm(tester);
      await _tap(tester, _submit);
      expect(find.text('Profile unavailable'), findsOneWidget);
      expect(find.textContaining('confirmation link'), findsNothing);
      store.profileOffline = false;
      await _tap(tester, _submit);
      expect(find.byType(GettingStartedScreen), findsOneWidget);
      await _tap(tester, find.text('Edit profile'));
      state.signOut();
      await tester.pumpAndSettle();
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(
        find.byType(GettingStartedScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.text('Sam Cruz', skipOffstage: false), findsNothing);
      expect(store.writes, isEmpty);
    },
  );

  testWidgets(
    'OAuth callback reaches setup and a pending write cannot reopen it',
    (tester) async {
      final store = _Accounts()..writeDelay = Completer<void>();
      final state = await _launch(tester, store);
      await _tap(tester, find.text('Sign in'));
      await _tap(tester, find.text('Continue with Google'));
      store.isSignedIn = true;
      store.auth.add(null);
      await tester.pumpAndSettle();
      expect(find.byType(GettingStartedScreen), findsOneWidget);
      await _tap(tester, find.text('Skip'));
      await state.refresh();
      await tester.pumpAndSettle();
      expect(find.byType(AppShell), findsOneWidget);
      store.writeDelay!.complete();
      await tester.pumpAndSettle();
      expect(store.firstRun, isFalse);
      expect(store.writes, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
