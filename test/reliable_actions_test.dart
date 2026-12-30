import 'dart:async';
import 'dart:convert';

import 'package:evyahe/core/widgets/overlays.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/data/remote/supabase_store.dart';
import 'package:evyahe/features/events/event_detail_screen.dart';
import 'package:evyahe/features/provider/provider_home_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart' hide Row;
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show FlutterAuthClientOptions, GotrueAsyncStorage, Supabase;

import 'backend_test.dart' show FakeStore;

class _NoStorage extends Fake implements GotrueAsyncStorage {}

class _Store extends FakeStore {
  bool offline = false;
  Completer<void>? activity;

  @override
  Future<RemoteSnapshot> load() {
    if (offline) throw RemoteException('Offline');
    return super.load();
  }

  @override
  Future<Map<String, List<Row>>> loadStationActivity({
    required DateTime reportsSince,
  }) async {
    final rows = await super.loadStationActivity(reportsSince: reportsSince);
    await activity?.future;
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Store store;
  late AppState app;

  Future<void> start({PlatformRole role = PlatformRole.member}) async {
    store = _Store()
      ..role = role
      ..isSignedIn = true;
    app = AppState.remote(store);
    addTearDown(store.chatChanges.close);
    addTearDown(app.dispose);
    await app.restoreSession();
  }

  CommunityEvent meetup({EventType type = EventType.meetup}) {
    final event = CommunityEvent(
      id: 'meetup',
      communityId: app.myGroups.single.id,
      creatorId: app.users.last.id,
      title: 'Charging meetup',
      description: '',
      type: type,
      venue: const Place('Makati', 14.55, 121.03),
      origin: type.hasRoute ? const Place('Manila', 14.59, 120.98) : null,
      capacity: 1,
      visibility: EventVisibility.public,
      start: app.now.add(const Duration(days: 2)),
    );
    app.events.add(event);
    return event;
  }

  test(
    'a failed ballot and failed refresh leave the last confirmed vote intact',
    () async {
      await start();
      final p = app.proposals.single;
      expect(await app.castVote(p, [1]), isTrue);
      store
        ..rejectTable = 'votes'
        ..offline = true;
      expect(await app.castVote(p, [0]), isFalse);
      await pumpEventQueue();
      expect(p.votes[app.me.id], [1]);
    },
  );

  test(
    'a vote is immutable, confirmed once and never counted while pending',
    () async {
      await start();
      final p = app.proposals.single;
      final gate = store.writeDelay = Completer<void>();
      final values = [0];
      final first = app.castVote(p, values);
      final duplicate = app.castVote(p, values);
      values[0] = 1;
      final pending = p.votes.containsKey(app.me.id);
      gate.complete();
      expect(await first, isTrue);
      expect(await duplicate, isFalse);
      expect(pending, isFalse);
      expect(store.writes.single.$3['choice'], [0]);
      expect(p.votes[app.me.id], [0]);
    },
  );

  test('empty, duplicate, multiple and out-of-range choices stay out of the write queue', () async {
    await start();
    for (final vote in <List<int>>[
      [],
      [-1],
      [2],
      [1, 1],
      [0, 1],
    ]) {
      expect(await app.castVote(app.proposals.single, vote), isFalse);
    }
    expect(store.writes, isEmpty);
  });

  test(
    'a cancelled event and invalid starting charge never create attendance',
    () async {
      await start();
      final e = meetup();
      for (final pct in [-1.0, 101.0, double.nan, double.infinity]) {
        expect(await app.rsvp(e, pct), isNotNull);
      }
      e.cancelled = true;
      expect(await app.rsvp(e, 40), isNotNull);
      await pumpEventQueue();
      expect(store.writes, isEmpty);
      expect(app.myRsvp(e), isNull);
    },
  );

  test('queued responses cannot be applied after an account change', () async {
    await start();
    final gate = store.writeDelay = Completer<void>();
    final poll = app.proposals.single;
    final actor = app.me.id;
    final vote = app.castVote(poll, [0]);
    final rsvp = app.rsvp(meetup(), 60);
    await pumpEventQueue();
    app.signOut();
    await app.signInWithPassword('test@example.invalid', 'correct-horse');
    gate.complete();
    expect(await vote, isFalse);
    expect(await rsvp, isNotNull);
    expect(app.proposals.single.votes[actor], isNull);
    expect(store.writes.where((w) => w.$2 == 'rsvps'), isEmpty);
  });

  test(
    'a snapshot replacement during a vote updates only the current poll',
    () async {
      await start();
      final gate = store.writeDelay = Completer<void>();
      final poll = app.proposals.single;
      final vote = app.castVote(poll, [1]);
      await pumpEventQueue();
      await app.refresh();
      gate.complete();
      expect(await vote, isTrue);
      expect(app.proposals.single.votes[app.me.id], [1]);
      expect(poll.votes[app.me.id], isNull);
    },
  );

  test('a full event accepts edits only for an existing RSVP', () async {
    await start();
    final event = meetup()..hiddenAttendees = 1;
    expect(await app.rsvp(event, 50), isNotNull);
    event.hiddenAttendees = 0;
    expect(await app.rsvp(event, 100), isNull);
    expect(await app.rsvp(event, 0), isNull);
    expect(event.attendeeCount, 1);
    expect(app.myRsvp(event)?.startBatteryPct, 0);
    event.start = app.now.subtract(const Duration(minutes: 1));
    expect(await app.rsvp(event, 75), isNotNull);
    expect(store.writes, hasLength(2));
  });

  Future<String?> listing({
    ServiceProvider? existing,
    String name = 'Test shop',
  }) => app.saveListing(
    existing: existing,
    name: name,
    category: ProviderCategory.service,
    description: '',
    brands: ['All brands'],
    services: ['Service'],
    address: 'Market street',
    city: '',
    contact: '',
  );

  test('listing checks account role, required fields, ownership and duplicate taps', () async {
    await start();
    expect(await listing(), isNotNull);
    store.role = PlatformRole.provider;
    await app.refresh();
    expect(await listing(name: '  '), isNotNull);
    final gate = store.writeDelay = Completer<void>();
    final first = listing();
    final second = listing();
    gate.complete();
    expect(await first, isNull);
    expect(await second, isNotNull);
    final original = app.myListings.single;
    original.status = ApprovalStatus.approved;
    final other = ServiceProvider(
      id: 'other',
      ownerId: 'other',
      name: 'Other',
      category: ProviderCategory.parts,
      description: '',
      brands: [],
      services: ['Tires'],
      address: 'Other street',
      city: '',
      lat: 0,
      lng: 0,
      contact: '',
    );
    app.providers.add(other);
    expect(await listing(existing: other), isNotNull);
    expect(other.name, 'Other');
    store.rejectTable = 'providers';
    expect(await listing(existing: original, name: 'Changed'), isNotNull);
    expect(original.name, 'Test shop');
    store.rejectTable = null;
    expect(await listing(existing: original, name: 'Changed'), isNull);
    expect(original.name, 'Changed');
    expect(original.status, ApprovalStatus.approved);
    expect(store.lastUpdateMatch, {'id': original.id, 'owner_id': app.me.id});
    expect(store.writes, hasLength(2));
  });

  test('a slow vote does not hold up unrelated station activity', () async {
    await start();
    final gate = store.writeDelay = Completer<void>();
    final vote = app.castVote(app.proposals.single, [1]);
    final reading = app.refreshStationActivity();
    await pumpEventQueue();
    final readsBeforeRelease = store.activityLoads;
    gate.complete();
    await reading;
    expect(await vote, isTrue);
    expect(readsBeforeRelease, 1);
  });

  test('simultaneous station polls share a read and ignore an older queue after check-in', () async {
    await start();
    final gate = store.activity = Completer<void>();
    final first = app.refreshStationActivity();
    final second = app.refreshStationActivity();
    await pumpEventQueue();
    app.checkIn(app.stations.single, charging: true);
    gate.complete();
    await Future.wait([first, second]);
    expect(store.activityLoads, 1);
    expect(app.myCheckIn(app.stations.single)?.charging, isTrue);
    await app.refreshStationActivity();
    expect(store.activityLoads, 2);
  });

  test('a newer full snapshot wins over an earlier station poll', () async {
    await start();
    final gate = store.activity = Completer<void>();
    final older = app.refreshStationActivity();
    await pumpEventQueue();
    store.extra['check_ins'] = [
      {
        'user_id': app.me.id,
        'station_id': app.stations.single.id,
        'charging': true,
        'created_at': app.now.toUtc().toIso8601String(),
      },
    ];
    await app.refresh();
    gate.complete();
    await older;
    expect(app.myCheckIn(app.stations.single)?.charging, isTrue);
  });

  test(
    'duplicate reports and malformed station batches leave a consistent queue',
    () async {
      await start();
      final s = app.stations.single;
      final report = <String, dynamic>{
        'id': 'next',
        'station_id': s.id,
        'user_id': app.me.id,
        'working': true,
        'created_at': app.now.toUtc().toIso8601String(),
      };
      store.extra['status_reports'] = [report, report];
      await app.refreshStationActivity();
      expect(s.reports.where((r) => r.id == 'next'), hasLength(1));
      app.checkIn(s, charging: true);
      store.extra['status_reports'] = [
        {...report, 'id': 'partial'},
      ];
      store.extra['check_ins'] = [
        {
          'station_id': s.id,
          'user_id': app.me.id,
          'charging': false,
          'created_at': 'invalid',
        },
      ];
      await app.refreshStationActivity();
      expect(app.myCheckIn(s)?.charging, isTrue);
      expect(s.reports.any((r) => r.id == 'partial'), isFalse);
    },
  );

  test(
    'diagnostics stay out of the UI and zero-row edits cannot be confirmed',
    () async {
      var code = 'XX000';
      var count = 0;
      var message = 'synthetic database diagnostic';
      final client = await Supabase.initialize(
        url: 'https://fixtures.invalid',
        publishableKey: 'test',
        authOptions: FlutterAuthClientOptions(
          pkceAsyncStorage: _NoStorage(),
          persistSession: false,
          detectSessionInUri: false,
        ),
        accessToken: () async => null,
        httpClient: MockClient(
          (request) async => http.Response(
            code.isEmpty
                ? ''
                : jsonEncode({
                    'code': code,
                    'message': message,
                    'details': 'private fixture',
                  }),
            code.isEmpty ? 204 : 400,
            request: request,
            headers: {
              'content-type': 'application/json',
              'content-range': '*/$count',
            },
          ),
        ),
      );
      addTearDown(client.dispose);
      final backend = await SupabaseStore.connect();
      for (final error in ['XX000', '23505', '42501', 'P0001']) {
        code = error;
        await expectLater(
          backend.loadGroupChatMessages('fixture'),
          throwsA(
            isA<RemoteException>().having(
              (e) => e.message,
              'display message',
              isNot(contains('synthetic')),
            ),
          ),
        );
      }
      code = '23514';
      message = 'This event is full.';
      await expectLater(
        backend.loadGroupChatMessages('fixture'),
        throwsA(
          isA<RemoteException>().having(
            (e) => e.message,
            'display message',
            message,
          ),
        ),
      );
      code = '';
      await expectLater(
        backend.update('providers', {'name': 'Fixture'}, {'id': 'item'}),
        throwsA(isA<RemoteException>()),
      );
      await expectLater(
        backend.delete('rsvps', {'event_id': 'item', 'user_id': 'viewer'}),
        throwsA(isA<RemoteException>()),
      );
      count = 1;
      await backend.update('providers', {'name': 'Fixture'}, {'id': 'item'});
      await backend.delete('rsvps', {'event_id': 'item', 'user_id': 'viewer'});
    },
  );

  Future<void> open(WidgetTester tester, Widget child) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: app,
        child: MaterialApp(
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
            ),
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: const TextScaler.linear(1.25),
            ),
            child: child!,
          ),
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  const mobile = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.android,
  });

  testWidgets('zero battery in a saved RSVP remains editable', (tester) async {
    await start();
    final e = meetup(type: EventType.drive);
    e.rsvps.add(
      Rsvp(userId: app.me.id, vehicle: app.me.vehicle, startBatteryPct: 0),
    );
    await open(tester, EventDetailScreen(eventId: e.id));
    await tap(tester, find.text('Edit battery'));
    expect(tester.takeException(), isNull);
    expect(tester.widget<Slider>(find.byType(Slider)).value, 0);
    await tap(tester, find.text('Confirm RSVP'));
    expect(store.writes.single.$3['start_battery_pct'], 0);
  }, variant: mobile);

  testWidgets(
    'RSVP failure keeps the form open and cancellation waits for confirmation',
    (tester) async {
      await start();
      final e = meetup();
      await open(tester, EventDetailScreen(eventId: e.id));
      await tap(tester, find.text('RSVP'));
      final gate = store.writeDelay = Completer<void>();
      store.rejectTable = 'rsvps';
      await tap(tester, find.text('Confirm RSVP'));
      expect(app.myRsvp(e), isNull);
      expect(find.textContaining('You are going to'), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Confirm RSVP'), findsOneWidget);
      expect(find.textContaining('permission'), findsOneWidget);
      store.rejectTable = null;
      await tap(tester, find.text('Confirm RSVP'));
      expect(app.myRsvp(e), isNotNull);
      expect(store.writes, hasLength(1));
      store.rejectTable = 'rsvps';
      await tap(tester, find.text('Cancel RSVP'));
      expect(app.myRsvp(e), isNotNull);
      expect(find.text('RSVP cancelled.'), findsNothing);
      store.rejectTable = null;
      await tap(tester, find.text('Cancel RSVP'));
      expect(app.myRsvp(e), isNull);
      expect(store.writes.last.$1, 'delete');
    },
    variant: mobile,
  );

  testWidgets(
    'provider form keeps the draft after rejection and saves once on retry',
    (tester) async {
      await start(role: PlatformRole.provider);
      await open(tester, const ProviderHomeScreen());
      await tap(tester, find.bySemanticsLabel('Add a listing'));
      Finder field(String label) => find.descendant(
        of: find.byWidgetPredicate((w) => w is AppField && w.label == label),
        matching: find.byType(TextField),
      );
      for (final label in [
        'Business name',
        'Services or products',
        'Address',
      ]) {
        await tester.ensureVisible(field(label));
        await tester.enterText(field(label), 'Sample $label');
        await tester.pumpAndSettle();
      }
      final gate = store.writeDelay = Completer<void>();
      store.rejectTable = 'providers';
      await tap(tester, find.text('Submit listing'));
      expect(app.myListings, isEmpty);
      expect(find.text('Listing submitted for verification.'), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('permission'), findsOneWidget);
      expect(
        tester.widget<TextField>(field('Business name')).controller!.text,
        'Sample Business name',
      );
      store.rejectTable = null;
      await tap(tester, find.text('Submit listing'));
      expect(app.myListings.single.status, ApprovalStatus.pending);
      expect(store.writes, hasLength(1));
      expect(tester.takeException(), isNull);
    },
    variant: mobile,
  );
}
