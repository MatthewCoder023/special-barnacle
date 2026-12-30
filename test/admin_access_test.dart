import 'dart:async';

import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/features/admin/admin_screen.dart';
import 'package:evyahe/features/admin/insights_screen.dart';
import 'package:evyahe/features/auth/welcome_screen.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

class _AuthStore extends FakeStore {
  final changes = StreamController<void>.broadcast(sync: true);
  Completer<void>? delay;

  @override
  Future<RemoteSnapshot> load() async {
    final snapshot = await super.load();
    await delay?.future;
    return snapshot;
  }

  @override
  Stream<void> get sessionChanges => changes.stream;
}

Widget _app(AppState state, Widget page) => ChangeNotifierProvider.value(
  value: state,
  child: MaterialApp(
    theme: ThemeData(
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    ),
    home: page,
  ),
);

Future<AppState> _signedIn(FakeStore store, PlatformRole role) async {
  store.isSignedIn = true;
  store.role = role;
  final state = AppState.remote(store);
  addTearDown(state.dispose);
  await state.restoreSession();
  return state;
}

void main() {
  test('only the authenticated administrator loads the audit log', () {
    const profiles = [
      {'id': 'a', 'role': 'admin'},
      {'id': 'b', 'role': 'member'},
      {'id': 'c', 'role': 'guest'},
      {'id': 'd', 'role': 'provider'},
    ];
    expect(remoteTables, isNot(contains('audit_log')));
    for (final id in [null, 'unknown', 'b', 'c', 'd']) {
      expect(shouldLoadAudit(id, profiles), isFalse);
    }
    expect(shouldLoadAudit('a', profiles), isTrue);
  });

  test('a late admin load cannot restore access after a new sign-in', () async {
    final store = _AuthStore()
      ..isSignedIn = true
      ..role = PlatformRole.admin;
    addTearDown(store.changes.close);
    final state = AppState.remote(store);
    addTearDown(state.dispose);
    final delay = store.delay = Completer<void>();
    final previous = state.restoreSession();
    await pumpEventQueue();
    store.isSignedIn = false;
    store.changes.add(null);
    store
      ..delay = null
      ..role = PlatformRole.member
      ..isSignedIn = true;
    store.changes.add(null);
    await state.refresh();
    expect(state.sessionRole, PlatformRole.member);
    delay.complete();
    await previous;
    expect(state.sessionRole, PlatformRole.member);
    expect(state.isAdmin, isFalse);
  });

  test(
    'group permissions stay with signed-in leaders and existing members',
    () {
      final state = AppState();
      addTearDown(state.dispose);
      state.signIn(state.userById('u2')!);
      final group = state.managedGroups.firstWhere(
        (c) => c.members.containsKey('u1'),
      );
      state.setRole(group, 'u1', GroupRole.officer);
      expect(group.members['u1'], GroupRole.officer);
      state.setRole(group, 'u2', GroupRole.member);
      state.setRole(group, 'unknown', GroupRole.officer);
      expect(group.members['u2'], GroupRole.leader);
      expect(group.members.containsKey('unknown'), isFalse);
      state.signOut();
      expect(state.canManage(group), isFalse);
      state.setRole(group, 'u1', GroupRole.member);
      expect(group.members['u1'], GroupRole.officer);
    },
  );

  testWidgets(
    'sample pickers and direct sample sign-in exclude administrators',
    (tester) async {
      final state = AppState();
      addTearDown(state.dispose);
      final admin = state.users.firstWhere((u) => u.role == PlatformRole.admin);
      await tester.pumpWidget(_app(state, const SignInScreen()));
      await tester.pumpAndSettle();
      expect(find.text(admin.name), findsNothing);
      expect(state.demoAccounts, isNot(contains(admin)));
      state.signIn(admin);
      expect(state.currentUser, isNull);
      state.signIn(state.demoAccounts.first);
      state.signIn(admin);
      expect(state.sessionRole, PlatformRole.member);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final role in [
    PlatformRole.member,
    PlatformRole.provider,
    PlatformRole.guest,
  ]) {
    testWidgets(
      '${role.name} cannot open the console by tab, shortcut or direct screen',
      (tester) async {
        final state = await _signedIn(FakeStore(), role);
        await tester.pumpWidget(_app(state, const AppShell()));
        await tester.pumpAndSettle();
        AppShell.goTo(tester.element(find.byType(HomeScreen)), 'Admin');
        await tester.pumpAndSettle();
        final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
        expect(bar.tabs.map((t) => t.label), isNot(contains('Admin')));
        expect(bar.tabs[bar.index].label, 'Community');
        await tester.tap(find.bySemanticsLabel('Profile').hitTestable());
        await tester.pumpAndSettle();
        expect(find.text('Edit profile').hitTestable(), findsOneWidget);
        expect(find.text('Admin tools', skipOffstage: false), findsNothing);
        expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
        await tester.pumpWidget(_app(state, const AdminScreen()));
        await tester.pumpAndSettle();
        expect(find.text('Approvals'), findsNothing);
        expect(find.text('Audit log'), findsNothing);
        await tester.pumpWidget(
          _app(state, InsightsScreen(communityId: state.communities.first.id)),
        );
        await tester.pumpAndSettle();
        expect(find.text('Community insights'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      '${role.name} cannot approve, verify, moderate or self-promote',
      () async {
        final store = FakeStore();
        final state = await _signedIn(store, role);
        final sample = AppState();
        addTearDown(sample.dispose);
        state.signIn(
          sample.users.firstWhere((u) => u.role == PlatformRole.admin),
        );
        expect(state.sessionRole, role);
        expect(state.demoAccounts, isEmpty);
        await expectLater(
          state.register(
            email: '',
            password: '',
            name: '',
            region: '',
            role: PlatformRole.admin,
          ),
          throwsA(isA<RemoteException>()),
        );
        final user = state.users.last
          ..verification = VerificationStatus.pending;
        final group = state.communities.first..status = ApprovalStatus.pending;
        final provider = sample.providers.first
          ..status = ApprovalStatus.pending;
        state.providers.add(provider);
        final report = sample.reports.first..status = ReportStatus.escalated;
        state.reports.add(report);
        expect(state.pendingVerifications, isEmpty);
        expect(state.pendingProviders, isEmpty);
        expect(state.pendingCommunities, isEmpty);
        expect(state.reportsForAdmin, isEmpty);
        state.decideCommunity(group, approve: true);
        state.decideProvider(provider, approve: true);
        state.decideVerification(user, approve: true);
        state.decideReport(report, ReportStatus.removed);
        await pumpEventQueue();
        expect(user.verification, VerificationStatus.pending);
        expect(group.status, ApprovalStatus.pending);
        expect(provider.status, ApprovalStatus.pending);
        expect(report.status, ReportStatus.escalated);
        expect(state.audit, isEmpty);
        expect(store.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'verified session gets the console and loses access on a role refresh',
    (tester) async {
      final store = FakeStore();
      final state = await _signedIn(store, PlatformRole.admin);
      state.users.last.verification = VerificationStatus.pending;
      await tester.pumpWidget(_app(state, const AppShell()));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Admin'), findsNothing);
      expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
      await tester.tap(find.bySemanticsLabel('Profile').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Admin tools').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(AdminScreen), findsOneWidget);
      final back = find.byWidgetPredicate(
        (w) => w is IconSquare && w.label == 'Back',
      );
      expect(
        Navigator.canPop(tester.element(find.byType(AdminScreen))),
        isTrue,
      );
      expect(back, findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.text('Edit profile').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Admin tools').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Audit log'), findsOneWidget);
      await tester.tap(find.text('Verifications'));
      await tester.pumpAndSettle();
      final verify = find.text('Verify owner');
      await tester.ensureVisible(verify);
      await tester.pumpAndSettle();
      await tester.tap(verify);
      await tester.pumpAndSettle();
      expect(state.users.last.verification, VerificationStatus.verified);
      expect(state.audit, hasLength(1));
      expect(store.writes.map((w) => w.$2), ['profiles', 'audit_log']);
      store.role = PlatformRole.member;
      await state.refresh();
      await tester.pumpAndSettle();
      expect(state.isAdmin, isFalse);
      expect(find.text('Admin tools', skipOffstage: false), findsNothing);
      expect(find.byType(AdminScreen, skipOffstage: false), findsNothing);
      expect(find.bySemanticsLabel('Admin'), findsNothing);
      final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
      expect(bar.tabs[bar.index].label, 'Community');
      expect(bar.tabs.map((t) => t.label), [
        'Route',
        'Marketplace',
        'Community',
        'Analytics',
      ]);
      expect(state.audit, isEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Route').hitTestable());
      await tester.pumpAndSettle();
      store.role = PlatformRole.admin;
      await state.refresh();
      await tester.pumpAndSettle();
      final promoted = tester.widget<AppTabBar>(find.byType(AppTabBar));
      expect(promoted.tabs[promoted.index].label, 'Route');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'sign-out and mismatched sessions block stale administrator actions',
    () async {
      final store = _AuthStore();
      addTearDown(store.changes.close);
      final state = await _signedIn(store, PlatformRole.admin);
      final user = state.users.last;
      expect(state.isAdmin, isTrue);
      final original = store.user;
      store.user = user.id;
      expect(state.isAdmin, isFalse);
      state.decideVerification(user, approve: true);
      expect(user.verification, VerificationStatus.none);
      store.user = original;
      state.decideVerification(user, approve: true);
      store.isSignedIn = false;
      store.changes.add(null);
      expect(state.currentUser, isNull);
      expect(state.isAdmin, isFalse);
      expect(state.audit, isEmpty);
      state.decideVerification(user, approve: false);
      await pumpEventQueue();
      expect(user.verification, VerificationStatus.verified);
      expect(store.writes, isEmpty);
    },
  );

  test('leaders review their own open reports and only admins finalize escalations', () async {
    final store = FakeStore();
    final state = await _signedIn(store, PlatformRole.member);
    final group = state.communities.first;
    final report = ContentReport(
      id: 'report',
      reporterId: state.me.id,
      communityId: group.id,
      contentType: 'discussion',
      contentId: state.discussions.first.id,
      contentTitle: 'Title',
      reason: 'Spam',
      createdAt: state.now,
    );
    state.reports.add(report);
    expect(state.reportsForLeader(group), isEmpty);
    state.decideReport(report, ReportStatus.removed);
    expect(state.discussions, isNotEmpty);
    expect(report.status, ReportStatus.open);
    group.members[state.me.id] = GroupRole.leader;
    expect(state.reportsForLeader(group), [report]);
    state.decideReport(report, ReportStatus.escalated);
    state.decideReport(report, ReportStatus.dismissed);
    expect(report.status, ReportStatus.escalated);
    await pumpEventQueue();
    expect(store.writes.single.$3['status'], 'escalated');
    final adminStore = FakeStore();
    final admin = await _signedIn(adminStore, PlatformRole.admin);
    admin.reports.add(report);
    expect(admin.reportsForAdmin, [report]);
    admin.decideReport(report, ReportStatus.dismissed);
    admin.decideReport(report, ReportStatus.removed);
    expect(report.status, ReportStatus.dismissed);
    await pumpEventQueue();
    expect(adminStore.writes.map((w) => w.$2), [
      'content_reports',
      'audit_log',
    ]);
  });
}
