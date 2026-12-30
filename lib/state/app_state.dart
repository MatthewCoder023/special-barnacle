import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/config/mapbox_config.dart';
import '../core/location/device_location.dart';
import '../core/utils/format.dart';
import '../data/battery_readings.dart';
import '../data/forum.dart';
import '../data/group_chat.dart';
import '../data/models.dart';
import '../data/petition.dart';
import '../data/remote/remote_store.dart';
import '../data/remote/row_mapping.dart';
import '../data/seed_data.dart';
import '../data/tesla_pilot.dart';
import '../domain/charging_rules.dart';
import '../domain/community_rules.dart' show VotingRules;
import '../domain/mapbox_routes.dart';
import '../domain/route_planner.dart';
import '../domain/trip_plan.dart';
import 'background_navigation.dart';
import 'navigation_session.dart';
import 'navigation_voice.dart';

part 'forums.dart';
part 'group_chats.dart';
part 'petitions.dart';
part 'public_petitions.dart';

/// Single source of app data and actions.
///
/// It holds the records in memory and applies the role rules (RBAC). Without
/// a backend it runs on the bundled sample data. With one ([AppState.remote])
/// it loads the records after sign-in and sends every change to the server,
/// where row-level security enforces the same rules.
class AppState extends ChangeNotifier implements NavigationSource {
  /// Runs on the bundled sample data, with no backend.
  AppState({BatteryReadings? batteries})
    : this._(SeedData(DateTime.now()), batteries ?? BatteryReadings());

  AppState._(SeedData seed, this._batteries)
    : remote = null,
      _teslaEnabled = false,
      vehicleCatalog = [...SeedData.vehicles],
      users = seed.users,
      communities = seed.communities,
      announcements = seed.announcements,
      discussions = seed.discussions,
      reviews = seed.reviews,
      proposals = seed.proposals,
      concerns = seed.concerns,
      summaries = seed.summaries,
      reports = seed.reports,
      events = seed.events,
      stations = seed.stations,
      providers = seed.providers,
      _audit = seed.audit,
      referenceData = seed.referenceData,
      notifications = seed.notifications,
      news = seed.news;

  /// Runs against the backend. Records load after sign-in.
  AppState.remote(
    RemoteStore this.remote, {
    BatteryReadings? batteries,
    bool teslaPilotEnabled = const bool.fromEnvironment('TESLA_PILOT'),
  }) : _teslaEnabled = teslaPilotEnabled,
       _batteries = batteries ?? BatteryReadings(),
       vehicleCatalog = [],
       users = [],
       communities = [],
       announcements = [],
       discussions = [],
       reviews = [],
       proposals = [],
       concerns = [],
       summaries = [],
       reports = [],
       events = [],
       stations = [],
       providers = [],
       _audit = [],
       referenceData = [],
       notifications = [],
       news = [] {
    _authChanges = remote!.sessionChanges.listen((_) {
      final id = remote!.userId;
      if ((currentUser != null || loading) &&
          id != (currentUser?.id ?? _loadingUserId)) {
        _clearSession();
      }
      if (id != null && currentUser == null) unawaited(refresh());
    });
  }

  /// The backend, or null when running on sample data.
  final RemoteStore? remote;
  late final GroupChats groupChats = GroupChats._(this);
  late final Forums forums = Forums._(this);
  late final Petitions petitions = Petitions._(this);
  StreamSubscription<void>? _authChanges;
  int _sessionRevision = 0;

  /// Changes even when sign-out and a fresh sign-in by the same user happen
  /// before the next frame. Ordinary data and token refreshes keep this value.
  int get sessionRevision => _sessionRevision;

  bool _sameSession(int revision, String userId) =>
      revision == _sessionRevision &&
      currentUser?.id == userId &&
      sessionRole != null;

  /// Vehicle models a user can choose for their profile.
  final List<Vehicle> vehicleCatalog;
  final List<AppUser> users;
  final List<Community> communities;
  final List<Announcement> announcements;
  final List<Discussion> discussions;
  final List<Review> reviews;
  final List<Proposal> proposals;
  final List<Concern> concerns;
  final List<PositionSummary> summaries;
  final List<ContentReport> reports;
  final List<CommunityEvent> events;
  final List<Station> stations;
  final List<ServiceProvider> providers;
  final List<AuditEntry> _audit;
  List<AuditEntry> get audit => isAdmin ? List.unmodifiable(_audit) : const [];
  final List<ReferenceData> referenceData;
  final List<AppNotification> notifications;

  /// EV news for the Home feed, newest first.
  final List<NewsArticle> news;

  AppUser? _currentUser;
  AppUser? get currentUser => _currentUser;

  final BatteryReadings _batteries;
  final _chargeExpiry = <BatteryKey, Timer>{};
  final bool _teslaEnabled;
  TeslaPilot? _pilot;

  TeslaPilot? get teslaPilot {
    if (!_teslaEnabled) return null;
    final user = currentUser;
    final car = user?.vehicle;
    final store = remote;
    if (user == null ||
        store == null ||
        store.userId != user.id ||
        car == null ||
        car.id == null ||
        car.brand != 'Tesla' ||
        car.model != 'Model 3' ||
        car.type != VehicleType.bev) {
      return null;
    }
    final key = batteryKey(user)!;
    return _pilot ??= TeslaPilot(
      key: key,
      store: store,
      profileSaved: _writes,
      now: () => now,
      onReading: acceptVehicleUpdate,
      onDisconnect: () {
        _forgetPilotReading(key);
        notifyListeners();
      },
    );
  }

  void _forgetPilotReading(BatteryKey key) {
    _chargeExpiry.remove(key)?.cancel();
    _batteries.forgetVehicleUpdate(key);
  }

  void _closePilot() {
    final pilot = _pilot;
    if (pilot == null) return;
    pilot.dispose();
    _pilot = null;
    _forgetPilotReading(pilot.key);
  }

  BatterySnapshot batteryFor({Vehicle? vehicle, double? tripEstimate}) =>
      _batteries.snapshot(
        batteryKey(currentUser, vehicle: vehicle),
        now,
        tripEstimate: tripEstimate,
      );

  double get batteryPct => batteryFor().percent;
  DateTime? get batteryUpdatedAt => batteryFor().updatedAt;

  @override
  BatteryReading? liveReading(Vehicle vehicle) {
    if (sessionRole == null) return null;
    final key = batteryKey(currentUser);
    if (key == null || key != batteryKey(currentUser, vehicle: vehicle)) {
      return null;
    }
    return _batteries.liveReading(key, now);
  }

  /// Accept only an observation for this driver's selected vehicle.
  /// No location, queue or elapsed-time event supplies a vehicle measurement.
  bool acceptVehicleUpdate(VehicleBatteryUpdate update) {
    if (update.key != batteryKey(currentUser)) return false;
    final time = now;
    final changed = _batteries.accept(update, time);
    if (!changed.level && !changed.charging) return false;
    if (changed.charging) {
      _chargeExpiry.remove(update.key)?.cancel();
      _chargeExpiry[update.key] = Timer(update.validUntil.difference(time), () {
        _chargeExpiry.remove(update.key);
        if (batteryKey(currentUser) == update.key) notifyListeners();
      });
    }
    notifyListeners();
    return true;
  }

  void _clearVehicleUpdates() {
    _closePilot();
    for (final timer in _chargeExpiry.values) {
      timer.cancel();
    }
    _chargeExpiry.clear();
    _batteries.clearVehicleUpdates();
  }

  Future<void> _restoreBattery() async {
    final key = batteryKey(currentUser);
    if (key == null) return;
    final restored = await _batteries.restore(key, now);
    if (restored && key == batteryKey(currentUser) && hasListeners) {
      notifyListeners();
    }
  }

  /// Driver location: the phone's position once the user allows it and is
  /// in Luzon, otherwise a fixed point in Makati so every feature still
  /// works (see [locationNote]).
  @override
  Place location = SeedData.userPlace;

  /// A delayed timer (e.g. after suspension) must not leave Start enabled
  /// using an expired preview position.
  bool _hasDeviceFix = false;
  @override
  bool get locationIsLive {
    if (!_hasDeviceFix) return false;
    final time = deviceLocation.lastFixAt;
    return time == null ||
        deviceLocation.now.difference(time) <= DeviceLocation.maxAge;
  }

  set locationIsLive(bool value) => _hasDeviceFix = value;

  late final navigationVoice = NavigationVoice(now: () => now);
  late final _background = BackgroundNavigation(_syncGuidance);
  NavigationSession? _navigation;
  NavigationSession get navigation =>
      _navigation ??= (NavigationSession(this)..addListener(_syncNavigation));

  void _syncNavigation() {
    final session = _navigation!;
    // Submit the arrival cue while Android still has navigation audio focus
    // eligibility. The native display and location stream can then finish.
    navigationVoice.update(session);
    if (locationAccess == LocationAccess.granted && currentUser != null) {
      _background.update(session, now, foreground: _locationForeground);
    } else {
      _background.stop();
    }
    unawaited(_syncLocationMode());
  }

  @override
  TripPlan tripPlan(Place destination, Place? customOrigin) => TripPlan(
    origin: customOrigin ?? location,
    source: customOrigin != null
        ? TripOrigin.custom
        : locationIsLive
        ? TripOrigin.device
        : TripOrigin.fallback,
    destination: destination,
    vehicle: me.vehicle,
    batteryPct: batteryPct,
    reservePct: me.reservePct,
    chargeToPct: me.chargeToPct,
    stations: stations,
    now: now,
    estimatedOnly: routeService.isEstimate,
  );

  /// A destination another screen asked the Route tab to plan, such as
  /// "Route here" on a station. The shell switches to Route, and the Route
  /// tab takes the request with [takeRouteRequest].
  Place? get routeRequest => _routeRequest;
  Place? _routeRequest;

  void requestRoute(Place destination) {
    _routeRequest = destination;
    notifyListeners();
  }

  Place? takeRouteRequest() {
    final request = _routeRequest;
    _routeRequest = null;
    return request;
  }

  LocationAccess? locationAccess;
  bool _outsideServiceArea = false;

  /// Source of device positions; tests replace it.
  DeviceLocation deviceLocation = DeviceLocation();
  StreamSubscription<Place>? _locationUpdates;
  bool _guidanceUpdates = false;
  bool _locationForeground = true;
  Timer? _locationTimer;
  int _probeRevision = 0;
  int _reconnectAttempts = 0;

  bool get _monitorRoute => switch (_navigation?.phase) {
    TripPhase.preview => true,
    TripPhase.live || TripPhase.paused => _navigation!.progress < 1,
    _ => false,
  };

  // A missing first fix gets one check. Only an active preview or unfinished
  // drive needs ongoing checks, even if the platform is still silent.
  bool get _needsLocationCheck =>
      _monitorRoute ||
      (!_hasDeviceFix &&
          !_signalLost &&
          !_outsideServiceArea &&
          !_guidanceUpdates &&
          _navigation?.phase != TripPhase.simulation);

  void _cancelLocationTimer() {
    _locationTimer?.cancel();
    _locationTimer = null;
    _probeRevision++;
  }

  bool get _guidanceEnabled => _locationForeground || _background.available;

  void _syncGuidance() {
    _navigation?.setGuidanceEnabled(_guidanceEnabled);
    navigationVoice.setForeground(_guidanceEnabled);
    if (_guidanceEnabled) {
      _armLocationCheck();
    } else {
      _cancelLocationTimer();
    }
  }

  /// A locked phone can continue a drive started while visible. Browsing,
  /// previews and simulation never start background checks.
  void suspendLocationChecks() {
    _locationForeground = false;
    _syncGuidance();
  }

  /// Change the movement filter without requesting permission again or
  /// momentarily losing the last valid position. Simulation uses browse mode.
  Future<void> _syncLocationMode() async {
    final phase = _navigation?.phase;
    final guidance =
        (phase == TripPhase.live || phase == TripPhase.paused) &&
        _navigation!.progress < 1;
    if (guidance == _guidanceUpdates) {
      if (_needsLocationCheck) {
        _armLocationCheck();
      } else {
        _cancelLocationTimer();
      }
      return;
    }
    _cancelLocationTimer();
    _guidanceUpdates = guidance;
    final old = _locationUpdates;
    if (old == null || locationAccess != LocationAccess.granted) return;
    final revision = ++_locationRevision;
    _locationUpdates = null;
    await old.cancel();
    // If End was pressed during cancellation, use the latest filter.
    if (revision == _locationRevision) _watchLocation(revision);
  }

  bool _locationRequested = false;
  bool _signalLost = false;
  int _locationRevision = 0;
  Future<void>? _checkingLocation;

  /// Why the location shown is not the device's, or null when it is.
  String? get locationNote {
    if (locationIsLive) return null;
    if (_signalLost) return 'Location signal lost. Tap to retry.';
    if (_outsideServiceArea) {
      return 'You are outside Luzon, so a point in Makati is used.';
    }
    return switch (locationAccess) {
      LocationAccess.denied => 'Location is off for EVyahe, so a point in Makati is used. Allow it in Settings.',
      LocationAccess.off =>
        'Location services are off, so a point in Makati is used.',
      LocationAccess.granted => 'Waiting for your location…',
      _ => null,
    };
  }

  /// Rebuilds and repeated tab visits must not repeat the permission prompt.
  Future<void> useDeviceLocation() {
    if (_locationRequested) return _checkingLocation ?? Future.value();
    _locationRequested = true;
    return retryDeviceLocation();
  }

  Future<void> retryDeviceLocation() => _connectLocation(prompt: true);

  bool get locationNeedsRetry =>
      _signalLost ||
      _outsideServiceArea ||
      locationAccess == LocationAccess.unavailable;

  Future<void> recoverLocation() async {
    final access = locationAccess;
    if (access == LocationAccess.denied || access == LocationAccess.off) {
      final revision = _locationRevision;
      if (await deviceLocation.openSettings(access!) ||
          revision != _locationRevision) {
        return;
      }
    }
    await retryDeviceLocation();
  }

  Future<void> resumeDeviceLocation() async {
    if (!_locationForeground) _background.resume();
    _locationForeground = true;
    _syncGuidance();
    if (_locationRequested) await _connectLocation(prompt: false);
  }

  Future<void> _connectLocation({required bool prompt}) {
    final pending = _checkingLocation;
    if (pending != null) return pending;
    final future = _listenToLocation(prompt);
    _checkingLocation = future;
    return future.whenComplete(() {
      if (identical(_checkingLocation, future)) _checkingLocation = null;
    });
  }

  Future<void> _listenToLocation(bool prompt) async {
    // Recheck permissions on resume without interrupting a healthy stream
    // or reopening Android's location accuracy dialog.
    LocationAccess? checked;
    if (!prompt &&
        locationAccess == LocationAccess.granted &&
        _locationUpdates != null) {
      final before = _locationRevision;
      checked = await deviceLocation.check();
      if (before != _locationRevision) return;
      if (checked == LocationAccess.granted) {
        if (_hasDeviceFix && !locationIsLive) {
          // The app may have slept through the deadline. Pause before using
          // an expired point, then immediately check for a fresh one.
          _loseLocation();
          if (_locationForeground &&
              _navigation?.phase != TripPhase.simulation) {
            _cancelLocationTimer();
            unawaited(_confirmLocation());
          }
        } else {
          _armLocationCheck();
        }
        return;
      }
    }
    _cancelLocationTimer();
    final revision = ++_locationRevision;
    final old = _locationUpdates;
    _locationUpdates = null;
    if (_hasDeviceFix) {
      locationIsLive = false;
      notifyListeners();
    }
    if (old != null) await old.cancel();
    if (revision != _locationRevision) return;
    final access =
        checked ??
        await (prompt ? deviceLocation.request() : deviceLocation.check());
    if (revision != _locationRevision) return;
    if (prompt) _reconnectAttempts = 0;
    _applyLocationAccess(access);
    if (access != LocationAccess.granted || revision != _locationRevision) {
      return;
    }

    _watchLocation(revision);
  }

  void _applyLocationAccess(LocationAccess access) {
    if (access != LocationAccess.granted) {
      _background.stop();
      _syncGuidance();
    }
    locationAccess = access;
    locationIsLive = false;
    _outsideServiceArea = false;
    _signalLost = false;
    if (access != LocationAccess.granted) location = SeedData.userPlace;
    notifyListeners();
  }

  void _watchLocation(int revision) {
    if (!_locationForeground && !_guidanceUpdates) return;
    void closed() {
      if (revision != _locationRevision) return;
      _locationUpdates = null;
      _loseLocation();
    }

    try {
      _locationUpdates = deviceLocation
          .watch(guidance: _guidanceUpdates)
          .listen(
            (p) {
              if (revision == _locationRevision) _receiveLocation(p);
            },
            onError: (Object _) {
              if (revision == _locationRevision) _loseLocation();
            },
            onDone: closed,
          );
      _armLocationCheck();
    } catch (_) {
      closed();
    }
  }

  void _receiveLocation(Place p) {
    _cancelLocationTimer();
    _reconnectAttempts = 0;
    _signalLost = false;
    _outsideServiceArea = !MapboxConfig.inLuzon(p.lat, p.lng);
    locationIsLive = !_outsideServiceArea;
    location = locationIsLive ? p : SeedData.userPlace;
    notifyListeners();
    _armLocationCheck();
  }

  void _loseLocation() {
    _cancelLocationTimer();
    if (!_signalLost) {
      // NavigationSession freezes progress and invalidates pending reroutes.
      // Keep the last good point available for the map and trip review.
      locationIsLive = false;
      _signalLost = true;
      notifyListeners();
    }
    _armLocationCheck();
  }

  void _armLocationCheck() {
    if (!_guidanceEnabled ||
        _locationTimer != null ||
        locationAccess != LocationAccess.granted ||
        !_needsLocationCheck) {
      return;
    }
    if (_locationUpdates == null) {
      // A completed stream cannot recover on its own. Reopen only during
      // a journey, with bounded backoff and no permission requests.
      const delays = [2, 5, 15];
      if (!_monitorRoute ||
          !_signalLost ||
          _reconnectAttempts >= delays.length) {
        return;
      }
      _locationTimer = Timer(
        Duration(seconds: delays[_reconnectAttempts++]),
        () {
          _locationTimer = null;
          unawaited(_connectLocation(prompt: false));
        },
      );
      return;
    }
    final quiet = Duration(seconds: _guidanceUpdates ? 12 : 20);
    final last = deviceLocation.lastFixAt;
    final elapsed = last != null && _hasDeviceFix
        ? deviceLocation.now.difference(last)
        : Duration.zero;
    _locationTimer = Timer(quiet - elapsed, _confirmLocation);
  }

  Future<void> _confirmLocation() async {
    // A stationary driver may not cross the stream's movement threshold.
    // Give one fresh measurement a chance before reporting a lost signal.
    final probe = ++_probeRevision;
    final source = deviceLocation;
    _locationTimer = Timer(DeviceLocation.confirmationLimit, _loseLocation);
    try {
      final access = await source.check();
      if (probe != _probeRevision) return;
      if (access != LocationAccess.granted) {
        _cancelLocationTimer();
        ++_locationRevision;
        _locationUpdates?.cancel();
        _locationUpdates = null;
        _applyLocationAccess(access);
        return;
      }
      final raw = await source.currentPosition();
      if (probe != _probeRevision) return;
      if (source.now.difference(raw.timestamp) <=
          DeviceLocation.confirmationLimit) {
        final p = source.accept(raw, guidance: _guidanceUpdates);
        if (p != null) {
          _receiveLocation(p);
          return;
        }
      }
    } catch (_) {
      if (probe != _probeRevision) return;
    }
    _loseLocation();
  }

  void _stopLocation() {
    _background.stop();
    _cancelLocationTimer();
    _locationForeground = true;
    _navigation?.setGuidanceEnabled(true);
    navigationVoice.setForeground(true);
    _reconnectAttempts = 0;
    deviceLocation.reset();
    _locationRevision++;
    _locationUpdates?.cancel();
    _locationUpdates = null;
    _locationRequested = false;
    _guidanceUpdates = false;
    _checkingLocation = null;
    locationIsLive = false;
    locationAccess = null;
    _signalLost = false;
    _outsideServiceArea = false;
    location = SeedData.userPlace;
  }

  @override
  void dispose() {
    _sessionRevision++;
    groupChats._dispose();
    forums._disposed = true;
    petitions._disposed = true;
    _authChanges?.cancel();
    _clearVehicleUpdates();
    _stopLocation();
    navigationVoice.dispose();
    _navigation?.dispose();
    super.dispose();
  }

  @override
  DateTime get now => DateTime.now();

  static final _random = Random.secure();

  /// New record id (UUID v4). It is generated on the device so a record has
  /// the same id here and in the database.
  String _newId() {
    final b = List<int>.generate(16, (_) => _random.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  // ─────────────────────────────── Backend ───────────────────────────────

  bool get isRemote => remote != null;

  String? get accountEmail {
    final user = currentUser;
    final store = remote;
    if (user == null || store == null || store.userId != user.id) return null;
    final email = store.userEmail?.trim();
    return email == null || email.isEmpty ? null : email;
  }

  /// True while records are loading from the backend.
  bool loading = false;

  /// Message from the last failed load or save, until the screen shows it.
  String? syncError;

  void clearSyncError() => syncError = null;

  /// Restores a saved session when the app starts.
  Future<void> restoreSession() async {
    if (remote?.userId != null) await refresh();
  }

  /// Signs in with email and password. Throws [RemoteException] on failure.
  Future<void> signInWithPassword(String email, String password) async {
    await remote!.signIn(email, password);
    await refresh();
    if (currentUser == null) {
      throw RemoteException(syncError ?? 'Could not load your profile.');
    }
  }

  /// Registers an account. Returns true when signed in straight away, false
  /// when the email must be confirmed first. Throws [RemoteException].
  Future<bool> register({
    required String email,
    required String password,
    required String name,
    required String region,
    required PlatformRole role,
  }) async {
    if (role == PlatformRole.admin) {
      throw RemoteException(
        'Administrator accounts cannot be self-registered.',
      );
    }
    final signedIn = await remote!.signUp(
      email: email,
      password: password,
      name: name,
      region: region,
      role: role,
    );
    if (signedIn) await refresh();
    return signedIn && currentUser != null;
  }

  /// Sign-in providers the backend has switched on ('google', 'apple').
  Future<Set<String>> oauthProviders() async {
    try {
      return await remote?.oauthProviders() ?? {};
    } on RemoteException {
      return {};
    }
  }

  /// Opens the browser for Google or Apple sign-in. The app signs in when
  /// the browser returns. Throws [RemoteException] if it cannot start.
  Future<void> signInWithOAuth(String provider) =>
      remote!.signInWithOAuth(provider);

  Future<void>? _refreshing;
  String? _loadingUserId;

  /// Reloads every record the signed-in user may see. Calls made while a
  /// reload is running share it instead of starting another.
  Future<void> refresh() {
    // A manual refresh can race the Auth stream during account changes.
    final previous = currentUser?.id ?? _loadingUserId;
    if (isRemote && previous != null && previous != remote!.userId) {
      _clearSession();
    }
    final revision = _sessionRevision;
    return _refreshing ??= _reload(revision).whenComplete(() {
      if (revision == _sessionRevision) _refreshing = null;
    });
  }

  Future<void> _reload(int revision) async {
    final store = remote;
    final userId = store?.userId;
    if (store == null || userId == null) return;
    _loadingUserId = userId;
    if (currentUser == null) syncError = null;
    loading = true;
    notifyListeners();
    try {
      final snap = await store.load();
      if (revision != _sessionRevision || store.userId != userId) return;
      // Restore before publishing the profile so the first route uses the
      // driver's reading even after cold start or an account refresh.
      final user = snap.users.where((u) => u.id == userId).firstOrNull;
      if (user == null) {
        _clearSession(error: 'Your profile was not found.');
        return;
      }
      final key = batteryKey(user);
      if (key != null) await _batteries.restore(key, now);
      if (revision != _sessionRevision || store.userId != userId) return;
      void fill<T>(List<T> list, List<T> rows) => list
        ..clear()
        ..addAll(rows);
      fill(vehicleCatalog, snap.vehicles);
      fill(users, snap.users);
      fill(communities, snap.communities);
      fill(announcements, snap.announcements);
      fill(discussions, snap.discussions);
      fill(reviews, snap.reviews);
      fill(proposals, snap.proposals);
      fill(concerns, snap.concerns);
      fill(summaries, snap.summaries);
      fill(reports, snap.reports);
      fill(events, snap.events);
      _invalidateStationActivity();
      fill(stations, snap.stations);
      fill(providers, snap.providers);
      fill<AuditEntry>(
        _audit,
        user.role == PlatformRole.admin ? snap.audit : const [],
      );
      fill(referenceData, snap.referenceData);
      fill(notifications, snap.notifications);
      fill(news, snap.news);
      // A refresh can race dismissal. Only a fresh session should decide
      // whether to show setup, never a refresh during a trip or profile edit.
      final previous = currentUser;
      if (previous != null && previous.id == user.id) {
        user.showGettingStarted = previous.showGettingStarted;
      }
      if (currentUser?.id != user.id) _clearVehicleUpdates();
      if (_pilot != null && _pilot!.key != key) _closePilot();
      _currentUser = user;
    } on RemoteException catch (e) {
      if (revision == _sessionRevision) syncError = e.message;
    } finally {
      if (revision == _sessionRevision) {
        loading = false;
        _loadingUserId = null;
        notifyListeners();
      }
    }
  }

  /// Plans routes. Signed in to the backend, routes come from Mapbox road
  /// data through the `mapbox-directions` Edge Function; in sample mode, or
  /// whenever that fails, they are straight-line estimates.
  @override
  RouteService get routeService {
    final store = remote;
    return store == null || store.userId == null
        ? const EstimatedRouteService()
        : MapboxRouteService(store.callFunction);
  }

  Future<void>? _stationRefresh;
  Future<void>? _lastCheckInWrite;
  int _stationRevision = 0;

  // A poll started before a check-in, check-out or full snapshot is obsolete.
  void _invalidateStationActivity() {
    _stationRevision++;
    _stationRefresh = null;
  }

  /// Reloads check-ins and the status reports filed since the newest one
  /// already loaded, so live queues stay current without reloading
  /// everything. Failures are ignored: the next refresh tries again and the
  /// full reload still reports errors.
  Future<void> refreshStationActivity() {
    final store = remote;
    if (store == null || sessionRole == null || loading) return Future.value();
    final version = _stationRevision;
    return _stationRefresh ??= _readStationActivity(store, version)
        .whenComplete(() {
          if (version == _stationRevision) _stationRefresh = null;
        });
  }

  Future<void> _readStationActivity(RemoteStore store, int version) async {
    final revision = _sessionRevision;
    final viewer = me.id;
    bool current() =>
        version == _stationRevision && _sameSession(revision, viewer);
    // A pending listing or profile save should not stall station reads.
    if (_lastCheckInWrite != null) await _lastCheckInWrite;
    if (!current()) return;
    DateTime? newest;
    for (final s in stations) {
      for (final r in s.reports) {
        if (newest == null || r.createdAt.isAfter(newest)) newest = r.createdAt;
      }
    }
    // A few minutes of overlap covers clock differences; reports already
    // loaded are recognised by id and not added twice.
    final since =
        newest?.subtract(const Duration(minutes: 5)) ??
        now.subtract(statusReportWindow);
    try {
      final rows = await store.loadStationActivity(reportsSince: since);
      if (!current()) return;
      applyStationActivity(stations, rows);
      notifyListeners();
    } on RemoteException {
      // Keep showing the last known queue.
    } on FormatException {
      // A partial or unreadable batch must not replace the last good queue.
    }
  }

  Future<void> _writes = Future.value();

  /// Sends a change to the backend after it has been applied here. Writes go
  /// out one at a time, in order. If the server rejects one, the error is
  /// surfaced and the records reload so the screen shows what is stored.
  void _push(Future<void> Function(RemoteStore r) write) {
    final store = remote;
    final actor = currentUser?.id;
    final revision = _sessionRevision;
    if (store == null || actor == null || actor != store.userId) return;
    _writes = _writes
        .then((_) async {
          if (revision == _sessionRevision && actor == store.userId) {
            await write(store);
          }
        })
        .catchError((Object e) {
          if (revision != _sessionRevision || actor != store.userId) return;
          syncError = e is RemoteException
              ? e.message
              : 'Could not save your change.';
          refresh();
        });
  }

  static Map<String, Object> _membership(Community c, String userId) => {
    'community_id': c.id,
    'user_id': userId,
  };

  // ─────────────────────────── Session and roles ───────────────────────────

  /// Outgoing widgets may finish a frame after logout. They must not keep
  /// the previous profile alive or use it to authorize an action.
  AppUser get me => currentUser ?? _signedOut;
  final _signedOut = AppUser(
    id: '',
    name: 'Signed out',
    role: PlatformRole.guest,
    region: '',
  );

  /// Authorize only the profile belonging to the current Supabase session.
  PlatformRole? get sessionRole {
    final user = currentUser;
    if (user == null || (remote != null && user.id != remote!.userId)) {
      return null;
    }
    return user.role;
  }

  bool get isAdmin => sessionRole == PlatformRole.admin;
  bool get isGuest => sessionRole == PlatformRole.guest;
  bool get isProvider => sessionRole == PlatformRole.provider;

  /// Only members can post, review, RSVP, vote and file concerns. Guests are
  /// read-only apart from joining open communities.
  bool get canParticipate => sessionRole == PlatformRole.member;

  List<AppUser> get demoAccounts => remote == null
      ? SeedData.demoAccountIds
            .map(userById)
            .whereType<AppUser>()
            .where((u) => u.role != PlatformRole.admin)
            .toList()
      : const [];

  void signIn(AppUser user) {
    if (remote != null) return;
    final account = userById(user.id);
    if (account == null || account.role == PlatformRole.admin) return;
    if (currentUser != null && currentUser!.id != account.id) {
      _sessionRevision++;
      _clearVehicleUpdates();
      _routeRequest = null;
      _stopLocation();
      _navigation?.clear();
      navigationVoice.reset();
    }
    _currentUser = account;
    unawaited(_restoreBattery());
    notifyListeners();
  }

  void signOut() {
    _clearSession();
    remote?.signOut().catchError((Object _) {});
  }

  void _clearSession({String? error}) {
    _sessionRevision++;
    _refreshing = null;
    _invalidateStationActivity();
    _lastCheckInWrite = null;
    _loadingUserId = null;
    loading = false;
    syncError = error;
    _audit.clear();
    _clearVehicleUpdates();
    _routeRequest = null;
    _stopLocation();
    _navigation?.clear();
    navigationVoice.reset();
    _currentUser = null;
    // Only sample mode owns a persistent local directory. A backend snapshot
    // was filtered for the departing account and must be discarded in full.
    if (isRemote) {
      vehicleCatalog.clear();
      users.clear();
      communities.clear();
      announcements.clear();
      discussions.clear();
      reviews.clear();
      proposals.clear();
      concerns.clear();
      summaries.clear();
      reports.clear();
      events.clear();
      stations.clear();
      providers.clear();
      referenceData.clear();
      notifications.clear();
      news.clear();
    }
    notifyListeners();
  }

  @override
  void setBattery(double pct, {Vehicle? vehicle}) {
    final key = batteryKey(currentUser, vehicle: vehicle);
    if (key == null) return;
    _batteries.record(key, pct, now);
    notifyListeners();
  }

  Future<String?> setVehicle(Vehicle vehicle) {
    if (remote != null && vehicle.id == null) {
      return Future.value('Choose a vehicle from the current catalog.');
    }
    return _saveProfileFields({'vehicle_id': vehicle.id}, (user) {
      if (vehicle.id != user.vehicle?.id) _closePilot();
      if (vehicle.id != user.vehicle?.id ||
          user.vehicle?.name != vehicle.name) {
        user.verification = VerificationStatus.none;
      }
      user.vehicle = vehicle;
      unawaited(_restoreBattery());
    });
  }

  // ───────────────────────────────── Lookups ─────────────────────────────────

  AppUser? userById(String id) => users.where((u) => u.id == id).firstOrNull;
  String userName(String id) => userById(id)?.name ?? 'Former member';
  Community? communityById(String id) =>
      communities.where((c) => c.id == id).firstOrNull;
  @override
  Station? stationById(String? id) =>
      stations.where((s) => s.id == id).firstOrNull;
  ServiceProvider? providerById(String id) =>
      providers.where((p) => p.id == id).firstOrNull;

  // ─────────────────── M1 Community & Tribe Management ───────────────────

  bool _currentGroup(Community c) =>
      sessionRole != null && identical(communityById(c.id), c);

  bool _hasParentMembership(Community c, String userId) {
    if (!c.isTribe) return true;
    final parent = communityById(c.parentId!);
    return parent != null &&
        !parent.isTribe &&
        parent.status == ApprovalStatus.approved &&
        parent.members.containsKey(userId);
  }

  GroupRole? roleIn(Community c) {
    if (!_currentGroup(c) ||
        c.status != ApprovalStatus.approved ||
        !_hasParentMembership(c, me.id)) {
      return null;
    }
    final role = c.members[me.id];
    // A platform role never grants group management privileges.
    return role != null && !canParticipate ? GroupRole.member : role;
  }

  bool isMemberOf(Community c) => roleIn(c) != null;
  bool isLeaderOf(Community c) => roleIn(c) == GroupRole.leader;
  bool canParticipateIn(Community c) => canParticipate && isMemberOf(c);

  /// Co-Leaders can review requests and moderate ordinary members. Only
  /// Leaders can change group rules or appoint and remove Co-Leaders.
  bool canManage(Community c) => switch (roleIn(c)) {
    GroupRole.leader || GroupRole.officer => true,
    _ => false,
  };

  bool canSetRole(Community c, String userId, GroupRole role) {
    if (!isLeaderOf(c) || userId == me.id) return false;
    return switch (role) {
      GroupRole.leader => false,
      GroupRole.officer =>
        c.members[userId] == GroupRole.member &&
            userById(userId)?.role == PlatformRole.member &&
            _hasParentMembership(c, userId),
      GroupRole.member => c.members[userId] == GroupRole.officer,
    };
  }

  bool leadsTribeOf(Community c, String userId) =>
      !c.isTribe &&
      communities.any(
        (t) => t.parentId == c.id && t.members[userId] == GroupRole.leader,
      );

  bool canRemoveMember(Community c, String userId) =>
      canManage(c) &&
      userId != me.id &&
      (c.members[userId] == GroupRole.member ||
          (c.members[userId] == GroupRole.officer && isLeaderOf(c))) &&
      !leadsTribeOf(c, userId);

  bool hasRequested(Community c) =>
      _currentGroup(c) && c.joinRequests.contains(me.id);

  List<Community> get approvedCommunities => communities
      .where((c) => !c.isTribe && c.status == ApprovalStatus.approved)
      .toList();

  /// Approved communities and tribes the user belongs to.
  List<Community> get myGroups => communities
      .where((c) => c.members.containsKey(currentUser?.id) && isMemberOf(c))
      .toList();

  List<Community> get myCommunities =>
      myGroups.where((c) => !c.isTribe).toList();

  /// Communities the user created that still await admin approval.
  List<Community> get myPendingCommunities => communities
      .where(
        (c) =>
            canParticipate &&
            c.status == ApprovalStatus.pending &&
            c.members[me.id] == GroupRole.leader,
      )
      .toList();

  /// Keep a request accessible for cancellation, without granting membership.
  List<Community> get requestedGroups => communities
      .where(
        (c) =>
            c.status == ApprovalStatus.approved &&
            c.joinRequests.isNotEmpty &&
            hasRequested(c) &&
            !isMemberOf(c),
      )
      .toList();

  int requestsToReview(Community c) => canManage(c) ? c.joinRequests.length : 0;

  List<Community> get managedGroups => myGroups.where(canManage).toList();

  List<Community> tribesOf(Community c) => communities
      .where((t) => t.parentId == c.id && t.status == ApprovalStatus.approved)
      .toList();

  /// Admission is checked again when a request is reviewed. Existing
  /// membership is retained if the group later changes its entry criteria.
  String? _entryBlockReason(
    Community c,
    AppUser user, {
    bool reviewing = false,
  }) {
    if (!_currentGroup(c) || c.status != ApprovalStatus.approved) {
      return 'This group is not available.';
    }
    if (user.role == PlatformRole.guest) {
      if (reviewing || c.joinPolicy != JoinPolicy.open) {
        return 'Guests can join open communities only. Register as a member to request access.';
      }
    } else if (user.role != PlatformRole.member) {
      return 'Only members and guests can join communities.';
    }
    if (c.requiresVerification && !user.isVerified) {
      return 'This ${c.kind} admits verified owners only. Submit your vehicle proof in Profile.';
    }
    if (!_hasParentMembership(c, user.id)) {
      final parent = communityById(c.parentId!);
      return 'Join ${parent?.name ?? 'the community'} first to enter its tribes.';
    }
    return null;
  }

  String? joinBlockReason(Community c) =>
      sessionRole == null ? 'Sign in to join.' : _entryBlockReason(c, me);

  bool canApproveRequest(Community c, String userId) {
    if (!canManage(c) ||
        !c.joinRequests.contains(userId) ||
        c.members.containsKey(userId)) {
      return false;
    }
    final user = userById(userId);
    return user != null && _entryBlockReason(c, user, reviewing: true) == null;
  }

  final _membershipWrites = <(int, String, String)>{};

  bool membershipPending(Community c, String userId) =>
      _membershipWrites.contains((_sessionRevision, c.id, userId));

  /// Membership grants access. Publish it only after a successful write,
  /// and never carry a queued decision across sessions or stale snapshots.
  Future<bool> _changeMembership(
    Community c,
    String userId,
    Future<void> Function(RemoteStore store) write,
    void Function(Community group) apply, {
    bool reloadVisibility = false,
    bool creating = false,
  }) async {
    final store = remote;
    if (store == null) {
      apply(c);
      notifyListeners();
      return true;
    }
    final actor = me.id;
    final revision = _sessionRevision;
    final key = (revision, c.id, userId);
    if (!_membershipWrites.add(key)) return false;
    bool active() =>
        revision == _sessionRevision &&
        actor == store.userId &&
        currentUser?.id == actor;
    final result = _writes.then((_) async {
      try {
        if (!active() || (!creating && !_currentGroup(c))) return false;
        await write(store);
        if (!active()) return false;
        // A snapshot started before the write may still be in flight.
        if (_refreshing != null) await _refreshing;
        if (!active()) return false;
        final group = communityById(c.id) ?? (creating ? c : null);
        if (group == null) return false;
        apply(group);
        if (reloadVisibility) unawaited(refresh());
        return true;
      } catch (e) {
        if (active()) {
          syncError = e is RemoteException
              ? e.message
              : 'Could not save your change.';
          unawaited(refresh());
        }
        return false;
      } finally {
        _membershipWrites.remove(key);
        if (active()) notifyListeners();
      }
    });
    _writes = result.then<void>((_) {});
    notifyListeners();
    return result;
  }

  void _admit(Community c, String userId) {
    c.joinRequests.remove(userId);
    c.members.putIfAbsent(userId, () => GroupRole.member);
    c.joinedAt.putIfAbsent(userId, () => now);
  }

  /// A successful join either grants open membership or files one request.
  Future<bool> join(Community c) {
    if (joinBlockReason(c) != null || isMemberOf(c) || hasRequested(c)) {
      return Future.value(false);
    }
    final userId = me.id;
    final open = c.joinPolicy == JoinPolicy.open;
    final row = _membership(c, userId);
    return _changeMembership(
      c,
      userId,
      (r) => r.insert(open ? 'community_members' : 'join_requests', row),
      (group) {
        if (open) {
          _admit(group, userId);
        } else if (!group.joinRequests.contains(userId)) {
          group.joinRequests.add(userId);
        }
      },
      reloadVisibility: open,
    );
  }

  Future<bool> cancelRequest(Community c) {
    if (!hasRequested(c)) return Future.value(false);
    return _deleteRequest(c, me.id);
  }

  Future<bool> _deleteRequest(Community c, String userId) {
    final row = _membership(c, userId);
    return _changeMembership(c, userId, (r) => r.delete('join_requests', row), (
      group,
    ) {
      group.joinRequests.remove(userId);
      if (me.id != userId) {
        _notify(
          userId,
          'Request declined',
          'Your request to join ${group.name} was declined.',
        );
      }
    });
  }

  Future<bool> decideRequest(
    Community c,
    String userId, {
    required bool approve,
  }) {
    if (!canManage(c) || !c.joinRequests.contains(userId) || userId == me.id) {
      return Future.value(false);
    }
    if (!approve) return _deleteRequest(c, userId);
    if (!canApproveRequest(c, userId)) return Future.value(false);
    // PostgreSQL consumes the request in the same transaction as admission.
    final row = _membership(c, userId);
    return _changeMembership(
      c,
      userId,
      (r) => r.insert('community_members', row),
      (group) {
        _admit(group, userId);
        _notify(
          userId,
          'Request approved',
          'You are now a member of ${group.name}.',
        );
      },
    );
  }

  Future<bool> leave(Community c) {
    if (!isMemberOf(c) ||
        c.members[me.id] == GroupRole.leader ||
        leadsTribeOf(c, me.id)) {
      return Future.value(false);
    }
    return _removeFrom(c, me.id);
  }

  Future<bool> removeMember(Community c, String userId) {
    if (!canRemoveMember(c, userId)) return Future.value(false);
    return _removeFrom(c, userId);
  }

  Future<bool> _removeFrom(Community c, String userId) {
    final row = {..._membership(c, userId), 'role': c.members[userId]!.name};
    return _changeMembership(
      c,
      userId,
      (r) => r.delete('community_members', row),
      (group) {
        // Mirror the server cascade, including outstanding tribe requests.
        for (final g in [
          group,
          ...communities.where((t) => t.parentId == group.id),
        ]) {
          g.members.remove(userId);
          g.joinedAt.remove(userId);
          g.joinRequests.remove(userId);
          groupChats._forgetMembership(g.id, userId);
          if (remote != null && userId == me.id) {
            g.hiddenMembers += g.members.length;
            g.members.clear();
            g.joinedAt.clear();
            g.joinRequests.clear();
          }
        }
      },
      reloadVisibility: userId == me.id,
    );
  }

  Future<bool> setRole(Community c, String userId, GroupRole role) {
    if (!canSetRole(c, userId, role)) return Future.value(false);
    // Match the role the leader reviewed. A concurrent change must not
    // succeed silently against a different assignment.
    final row = {..._membership(c, userId), 'role': c.members[userId]!.name};
    return _changeMembership(
      c,
      userId,
      (r) => r.update('community_members', {'role': role.name}, row),
      (group) {
        if (!group.members.containsKey(userId)) return;
        group.members[userId] = role;
        _notify(
          userId,
          'Role updated',
          role == GroupRole.officer
              ? 'You are now a Co-Leader of ${group.name}.'
              : 'You are now a member of ${group.name}.',
        );
      },
    );
  }

  /// Creates a community (pending admin approval, to prevent impersonation of
  /// real clubs) or a tribe under a community the user manages.
  Future<Community?> createCommunity({
    required String name,
    required CommunityType type,
    required String description,
    required String rules,
    required JoinPolicy joinPolicy,
    required bool requiresVerification,
    bool chatEnabled = true,
    String? criteriaModel,
    String? criteriaRegion,
    Community? parent,
  }) async {
    if (!canParticipate ||
        (parent != null && (parent.isTribe || !canManage(parent)))) {
      return null;
    }
    final c = Community(
      id: _newId(),
      parentId: parent?.id,
      name: name,
      type: type,
      description: description,
      rules: rules,
      joinPolicy: joinPolicy,
      requiresVerification: requiresVerification,
      chatEnabled: chatEnabled,
      criteriaModel: criteriaModel,
      criteriaRegion: criteriaRegion,
      status: parent == null ? ApprovalStatus.pending : ApprovalStatus.approved,
      createdAt: now,
      members: {me.id: GroupRole.leader},
    );
    // The database inserts the leader in the group creation transaction.
    final saved = await _changeMembership(
      c,
      me.id,
      (r) => r.insert('communities', Rows.community(c)),
      (group) {
        if (communityById(group.id) == null) communities.add(group);
      },
      creating: true,
    );
    return saved ? communityById(c.id) : null;
  }

  void updateGroupSettings(
    Community c, {
    JoinPolicy? joinPolicy,
    bool? requiresVerification,
    bool? membersCanPropose,
    String? rules,
  }) {
    if (!isLeaderOf(c)) return;
    if (joinPolicy != null) c.joinPolicy = joinPolicy;
    if (requiresVerification != null) {
      c.requiresVerification = requiresVerification;
    }
    if (membersCanPropose != null) c.membersCanPropose = membersCanPropose;
    if (rules != null) c.rules = rules;
    final settings = Rows.communitySettings(c);
    _push((r) => r.update('communities', settings, {'id': c.id}));
    notifyListeners();
  }

  // Keep the same write order as _push, but publish these edits only after
  // confirmation. A refresh may replace the object while a write is pending.
  final _pendingSaves = <(int, String, String)>{};

  Future<String?> _saveConfirmed({
    required Future<void> Function(RemoteStore store) write,
    required void Function() apply,
    (String, String)? action,
    bool Function()? available,
  }) {
    const expired = 'Your account changed. Reopen this screen.';
    const changed = 'This item changed. Refresh and try again.';
    if (sessionRole == null) return Future.value(expired);
    if (available != null && !available()) return Future.value(changed);
    final store = remote;
    if (store == null) {
      apply();
      notifyListeners();
      return Future.value();
    }
    final revision = _sessionRevision;
    final viewer = me.id;
    final key = action == null ? null : (revision, action.$1, action.$2);
    if (key != null && !_pendingSaves.add(key)) {
      return Future.value('Already saving this change.');
    }
    final result = _writes.then<String?>((_) async {
      try {
        if (!_sameSession(revision, viewer)) return expired;
        if (available != null && !available()) return changed;
        await write(store);
        if (!_sameSession(revision, viewer)) return expired;
        if (_refreshing != null) await _refreshing;
        if (!_sameSession(revision, viewer)) return expired;
        if (available != null && !available()) return changed;
        apply();
        return null;
      } on RemoteException catch (e) {
        return e.message;
      } catch (_) {
        return 'Could not save your change. Try again.';
      } finally {
        if (key != null) _pendingSaves.remove(key);
        if (_sameSession(revision, viewer)) notifyListeners();
      }
    });
    _writes = result.then<void>((_) {});
    return result;
  }

  Future<String?> _saveProfileFields(
    Map<String, dynamic> fields,
    void Function(AppUser) apply,
  ) {
    final viewer = me.id;
    return _saveConfirmed(
      write: (store) => store.update('profiles', fields, {'id': viewer}),
      apply: () => apply(me),
    );
  }

  /// Returns a validation or write error, or null after confirmation.
  Future<String?> updateProfile({
    required String name,
    required String region,
    String? username,
  }) async {
    final handle = username?.trim().toLowerCase() ?? '';
    if (handle.isNotEmpty) {
      if (!RegExp(r'^[a-z0-9_]{3,20}$').hasMatch(handle)) {
        return 'Usernames are 3 to 20 letters, digits or underscores.';
      }
      if (users.any((u) => u.id != me.id && u.username == handle)) {
        return 'That username is taken.';
      }
    }
    final normalized = handle.isEmpty ? null : handle;
    return _saveProfileFields(
      {'name': name, 'region': region, 'username': normalized},
      (user) {
        user
          ..name = name
          ..region = region
          ..username = normalized;
      },
    );
  }

  /// Sets the profile photo from image [bytes]. With a backend the image is
  /// uploaded first; on sample data it is kept in memory. Throws
  /// [RemoteException] when the upload fails.
  Future<void> setAvatar(Uint8List bytes, {required String contentType}) async {
    if (sessionRole == null) return;
    final revision = _sessionRevision;
    final store = remote;
    final viewer = me.id;
    if (store == null) {
      me.avatarBytes = bytes;
    } else {
      final url = await store.uploadAvatar(bytes, contentType);
      if (!_sameSession(revision, viewer)) return;
      await _saveAvatarUrl(url);
      return;
    }
    notifyListeners();
  }

  Future<void> _saveAvatarUrl(String? url) async {
    final error = await _saveProfileFields({'avatar_url': url}, (user) {
      user
        ..avatarUrl = url
        ..avatarBytes = null;
    });
    if (error != null) throw RemoteException(error);
  }

  Future<void> removeAvatar() async {
    if (sessionRole == null) return;
    final viewer = me.id;
    final revision = _sessionRevision;
    await remote?.removeAvatar();
    if (_sameSession(revision, viewer)) await _saveAvatarUrl(null);
  }

  /// Changes the password after checking the current one. Throws
  /// [RemoteException] with a message that can be shown.
  Future<void> changePassword(String current, String next) async {
    final store = remote;
    if (store == null) {
      throw RemoteException(
        'Sample accounts have no password. Sign in with a real account to change it.',
      );
    }
    await store.changePassword(current, next);
  }

  /// Charging preferences used by route planning.
  void setChargingPrefs({int? chargeToPct, int? reservePct}) {
    final user = me;
    user
      ..chargeToPct = chargeToPct ?? user.chargeToPct
      ..reservePct = reservePct ?? user.reservePct;
    final row = {
      'charge_to_pct': user.chargeToPct,
      'reserve_pct': user.reservePct,
    };
    _push((r) => r.update('profiles', row, {'id': user.id}));
    notifyListeners();
  }

  /// Notification and privacy preferences.
  void setPreferences({
    bool? notifyCommunity,
    bool? notifyEvents,
    bool? notifyPolls,
    bool? showVehicle,
    bool? showNameOnStations,
  }) {
    final user = me;
    user
      ..notifyCommunity = notifyCommunity ?? user.notifyCommunity
      ..notifyEvents = notifyEvents ?? user.notifyEvents
      ..notifyPolls = notifyPolls ?? user.notifyPolls
      ..showVehicle = showVehicle ?? user.showVehicle
      ..showNameOnStations = showNameOnStations ?? user.showNameOnStations;
    final row = {
      'notify_community': user.notifyCommunity,
      'notify_events': user.notifyEvents,
      'notify_polls': user.notifyPolls,
      'show_vehicle': user.showVehicle,
      'show_name_on_stations': user.showNameOnStations,
    };
    _push((r) => r.update('profiles', row, {'id': user.id}));
    notifyListeners();
  }

  /// Name to show beside a station check-in or status report, respecting
  /// that member's privacy preference.
  String stationName(String userId) {
    final user = userById(userId);
    if (user == null) return 'Former member';
    return user.showNameOnStations || userId == me.id ? user.name : 'A member';
  }

  // What the user has contributed, for the activity view in Profile.
  List<Discussion> get myDiscussions =>
      discussions.where((d) => d.authorId == me.id).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  int get myReplyCount => discussions.fold(
    0,
    (n, d) => n + d.replies.where((r) => r.authorId == me.id).length,
  );
  List<Review> get myReviews =>
      reviews.where((r) => r.authorId == me.id).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  List<Concern> get myConcerns =>
      concerns.where((k) => k.authorId == me.id).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  List<CommunityEvent> get myEvents =>
      events
          .where((e) => !e.cancelled && e.rsvps.any((r) => r.userId == me.id))
          .toList()
        ..sort((a, b) => b.start.compareTo(a.start));

  /// Steps left to complete the profile, in the order they are suggested.
  List<String> get profileSteps => [
    if (me.region.trim().isEmpty) 'Add your city',
    if ((me.role == PlatformRole.member || me.role == PlatformRole.guest) &&
        me.vehicle == null)
      'Add your vehicle',
    if (me.role == PlatformRole.member &&
        me.vehicle != null &&
        me.verification == VerificationStatus.none)
      'Verify ownership',
  ];

  void finishGettingStarted() {
    final user = currentUser;
    if (user == null || !user.showGettingStarted || sessionRole == null) return;
    user.showGettingStarted = false;
    _push(
      (store) => store.update(
        'profiles',
        {'show_getting_started': false},
        {'id': user.id},
      ),
    );
    notifyListeners();
  }

  Future<String?> submitVerification() => _saveProfileFields({
    'verification': 'pending',
  }, (user) => user.verification = VerificationStatus.pending);

  // ─────────────── M2 Community Engagement & Governance ───────────────

  List<Announcement> announcementsOf(String communityId) =>
      announcements.where((a) => a.communityId == communityId).toList()
        ..sort((a, b) {
          if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
          return b.createdAt.compareTo(a.createdAt);
        });

  List<Discussion> discussionsOf(String communityId) =>
      discussions.where((d) => d.communityId == communityId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  /// Pinned announcements from every group the user belongs to.
  List<Announcement> get myPinnedAnnouncements {
    final ids = myGroups.map((c) => c.id).toSet();
    return announcements
        .where((a) => a.pinned && ids.contains(a.communityId))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  /// Posts an announcement. When [eventId] is set it announces that new
  /// event, which already notified the members, so no second notice is sent.
  void postAnnouncement(
    Community c,
    String title,
    String body, {
    required bool pinned,
    String? eventId,
  }) {
    if (!canManage(c)) return;
    final a = Announcement(
      id: _newId(),
      communityId: c.id,
      authorId: me.id,
      title: title,
      body: body,
      pinned: pinned,
      createdAt: now,
      eventId: eventId,
    );
    announcements.add(a);
    _push((r) => r.insert('announcements', Rows.announcement(a)));
    if (eventId == null) {
      for (final id in c.members.keys) {
        if (id != me.id) _notify(id, 'New announcement', '${c.name}: $title');
      }
    }
    notifyListeners();
  }

  void togglePin(Announcement a) {
    final c = communityById(a.communityId);
    if (c == null || !canManage(c) || !announcements.contains(a)) return;
    a.pinned = !a.pinned;
    _push((r) => r.update('announcements', {'pinned': a.pinned}, {'id': a.id}));
    notifyListeners();
  }

  void postDiscussion(
    Community c, {
    required String title,
    required String body,
    required String topic,
    required bool isQuestion,
    String? vehicleModel,
  }) {
    if (!canParticipateIn(c)) return;
    final d = Discussion(
      id: _newId(),
      communityId: c.id,
      authorId: me.id,
      title: title,
      body: body,
      topic: topic,
      isQuestion: isQuestion,
      vehicleModel: vehicleModel,
      createdAt: now,
    );
    discussions.add(d);
    _push((r) => r.insert('discussions', Rows.discussion(d)));
    notifyListeners();
  }

  void addReply(Discussion d, String body) {
    final c = communityById(d.communityId);
    if (c == null || !canParticipateIn(c) || !discussions.contains(d)) return;
    final reply = Reply(
      id: _newId(),
      authorId: me.id,
      body: body,
      createdAt: now,
    );
    d.replies.add(reply);
    _push((r) => r.insert('replies', Rows.reply(reply, d.id)));
    notifyListeners();
  }

  /// Toggles the user's helpfulness vote in [votes], the vote set of the
  /// discussion, reply or review with the given [type] and [id].
  void toggleHelpful(
    Set<String> votes, {
    required String type,
    required String id,
  }) {
    if (!canParticipate) return;
    final row = {'target_type': type, 'target_id': id, 'user_id': me.id};
    if (votes.remove(me.id)) {
      _push((r) => r.delete('helpful_votes', row));
    } else {
      votes.add(me.id);
      _push((r) => r.insert('helpful_votes', row));
    }
    notifyListeners();
  }

  List<Review> reviewsFor(ReviewTarget target, String id) =>
      reviews.where((r) => r.target == target && r.targetId == id).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  double ratingFor(ReviewTarget target, String id) {
    final list = reviewsFor(target, id);
    if (list.isEmpty) return 0;
    return list.fold<int>(0, (s, r) => s + r.rating) / list.length;
  }

  void addReview(
    ReviewTarget target,
    String targetId,
    int rating,
    List<String> tags,
    String body,
  ) {
    if (!canParticipate) return;
    final review = Review(
      id: _newId(),
      target: target,
      targetId: targetId,
      authorId: me.id,
      rating: rating,
      tags: tags,
      body: body,
      createdAt: now,
    );
    reviews.add(review);
    _push((r) => r.insert('reviews', Rows.review(review)));
    if (target == ReviewTarget.provider) {
      final p = providerById(targetId);
      if (p != null) {
        _notify(
          p.ownerId,
          'New review',
          '${me.name} reviewed ${p.name}.',
          kind: NotifyKind.account,
        );
      }
    }
    notifyListeners();
  }

  List<Proposal> proposalsOf(String communityId) =>
      proposals.where((p) => p.communityId == communityId).toList()
        ..sort((a, b) {
          if (isOpen(a) != isOpen(b)) return isOpen(a) ? -1 : 1;
          return b.createdAt.compareTo(a.createdAt);
        });

  bool isOpen(Proposal p) => !p.closed && p.deadline.isAfter(now);

  /// Open polls in the user's groups that they have not voted on.
  List<Proposal> get myOpenPolls {
    final ids = myGroups.map((c) => c.id).toSet();
    return proposals
        .where(
          (p) =>
              ids.contains(p.communityId) &&
              isOpen(p) &&
              !p.votes.containsKey(me.id),
        )
        .toList();
  }

  bool canPropose(Community c) =>
      canManage(c) || (canParticipateIn(c) && c.membersCanPropose);

  void createProposal(
    Community c, {
    required String title,
    required String description,
    required List<String> options,
    required bool ranked,
    required DateTime deadline,
    required int quorum,
  }) {
    if (!canPropose(c)) return;
    final p = Proposal(
      id: _newId(),
      communityId: c.id,
      authorId: me.id,
      title: title,
      description: description,
      options: options,
      ranked: ranked,
      deadline: deadline,
      quorum: quorum,
      createdAt: now,
    );
    proposals.add(p);
    _push((r) => r.insert('proposals', Rows.proposal(p)));
    notifyListeners();
  }

  Future<bool> castVote(Proposal p, List<int> choice) async {
    final voter = me.id;
    final ballot = List<int>.unmodifiable(choice);
    Proposal? current() =>
        proposals.where((item) => item.id == p.id).firstOrNull;
    bool available() {
      final poll = current();
      final group = communityById(p.communityId);
      return group != null &&
          canParticipateIn(group) &&
          poll != null &&
          poll.communityId == group.id &&
          poll.ranked == p.ranked &&
          listEquals(poll.options, p.options);
    }

    if (!available() ||
        !isOpen(current()!) ||
        !VotingRules.isValidBallot(p, ballot) ||
        (p.ranked && ballot.length != p.options.length)) {
      return false;
    }
    final error = await _saveConfirmed(
      action: ('votes', p.id),
      available: available,
      write: (store) async {
        if (!isOpen(current()!)) throw RemoteException('Voting has closed.');
        await store.upsert('votes', {
          'proposal_id': p.id,
          'user_id': voter,
          'choice': ballot,
          'updated_at': now.toUtc().toIso8601String(),
        });
      },
      apply: () => current()!.votes[voter] = ballot,
    );
    return error == null;
  }

  void closeProposal(Proposal p, String outcome) {
    final c = communityById(p.communityId);
    if (c == null || !canManage(c)) return;
    p.closed = true;
    p.outcome = outcome;
    _push(
      (r) => r.update(
        'proposals',
        {'closed': true, 'outcome': outcome},
        {'id': p.id},
      ),
    );
    for (final id in c.members.keys) {
      if (id != me.id) {
        _notify(id, 'Poll result published', p.title, kind: NotifyKind.polls);
      }
    }
    notifyListeners();
  }

  List<Concern> concernsOf(String communityId) =>
      concerns.where((k) => k.communityId == communityId).toList()
        ..sort((a, b) => b.supporters.length.compareTo(a.supporters.length));

  void fileConcern(
    Community c, {
    required String category,
    required String title,
    required String details,
    required String location,
    String? stationId,
    required bool hasPhoto,
  }) {
    if (!canParticipateIn(c)) return;
    final k = Concern(
      id: _newId(),
      communityId: c.id,
      authorId: me.id,
      category: category,
      title: title,
      details: details,
      location: location,
      stationId: stationId,
      hasPhoto: hasPhoto,
      createdAt: now,
      supporters: {me.id},
    );
    concerns.add(k);
    _push((r) async {
      await r.insert('concerns', Rows.concern(k));
      await r.insert('concern_supporters', {
        'concern_id': k.id,
        'user_id': k.authorId,
      });
    });
    notifyListeners();
  }

  void toggleSupport(Concern k) {
    final c = communityById(k.communityId);
    if (c == null || !canParticipateIn(c)) return;
    final row = {'concern_id': k.id, 'user_id': me.id};
    if (k.supporters.remove(me.id)) {
      _push((r) => r.delete('concern_supporters', row));
    } else {
      k.supporters.add(me.id);
      _push((r) => r.insert('concern_supporters', row));
    }
    notifyListeners();
  }

  List<PositionSummary> summariesOf(String communityId) =>
      summaries.where((s) => s.communityId == communityId).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  void publishSummary(
    Community c,
    String title,
    String category,
    String text,
    int concernCount,
    int supportCount,
  ) {
    if (!canManage(c)) return;
    final summary = PositionSummary(
      id: _newId(),
      communityId: c.id,
      authorId: me.id,
      title: title,
      category: category,
      text: text,
      concernCount: concernCount,
      supportCount: supportCount,
      createdAt: now,
    );
    summaries.add(summary);
    _push((r) => r.insert('position_summaries', Rows.summary(summary)));
    for (final id in c.members.keys) {
      if (id != me.id) _notify(id, 'Position summary published', title);
    }
    notifyListeners();
  }

  void reportContent({
    required String type,
    required String id,
    required String title,
    required String reason,
    String? communityId,
  }) {
    if (type == 'forum_post' || type == 'forum_reply') return;
    final report = ContentReport(
      id: _newId(),
      reporterId: me.id,
      contentType: type,
      contentId: id,
      contentTitle: title,
      reason: reason,
      communityId: communityId,
      // Reviews sit outside communities, so they go straight to the admin.
      status: communityId == null ? ReportStatus.escalated : ReportStatus.open,
      createdAt: now,
    );
    _addReport(report);
  }

  void _addReport(ContentReport report) {
    reports.add(report);
    if (!report.isForum) {
      _push((r) => r.insert('content_reports', Rows.report(report)));
    }
    notifyListeners();
  }

  /// Reports a leader or officer reviews: open ones in groups they manage.
  List<ContentReport> reportsForLeader(Community c) {
    if (sessionRole == null || !canManage(c)) return const [];
    return reports
        .where((r) => r.communityId == c.id && r.status == ReportStatus.open)
        .toList();
  }

  /// Reports waiting for the platform admin's final decision.
  List<ContentReport> get reportsForAdmin => isAdmin
      ? reports.where((r) => r.status == ReportStatus.escalated).toList()
      : const [];

  /// Leader review: remove the content, dismiss the report, or escalate it.
  /// The platform admin makes the final decision on escalated reports.
  void decideReport(ContentReport r, ReportStatus decision) {
    if (sessionRole == null ||
        r.isForum ||
        !reports.contains(r) ||
        decision == ReportStatus.open) {
      return;
    }
    if (r.status == ReportStatus.escalated) {
      if (!isAdmin || decision == ReportStatus.escalated) return;
    } else {
      final group = r.communityId == null
          ? null
          : communityById(r.communityId!);
      if (r.status != ReportStatus.open || group == null || !canManage(group)) {
        return;
      }
    }
    r.status = decision;
    _push(
      (s) =>
          s.update('content_reports', {'status': decision.name}, {'id': r.id}),
    );
    if (decision == ReportStatus.removed) _removeContent(r);
    if (isAdmin) {
      _log('${decision.label}: report on ${r.contentTitle}');
    }
    notifyListeners();
  }

  void _removeContent(ContentReport r) {
    const tables = {
      'discussion': 'discussions',
      'reply': 'replies',
      'review': 'reviews',
      'concern': 'concerns',
    };
    final table = tables[r.contentType];
    if (table != null) _push((s) => s.delete(table, {'id': r.contentId}));
    switch (r.contentType) {
      case 'discussion':
        discussions.removeWhere((d) => d.id == r.contentId);
      case 'reply':
        for (final d in discussions) {
          d.replies.removeWhere((x) => x.id == r.contentId);
        }
      case 'review':
        reviews.removeWhere((v) => v.id == r.contentId);
      case 'concern':
        concerns.removeWhere((k) => k.id == r.contentId);
    }
  }

  // ───────────────────── M3 Events & Group Trips ─────────────────────

  /// Whether the current user may see [e], by its visibility setting.
  bool canSee(CommunityEvent e) {
    final group = communityById(e.communityId);
    if (group == null) return false;
    if (isAdmin) return true;
    switch (e.visibility) {
      case EventVisibility.public:
        return true;
      case EventVisibility.tribe:
        return isMemberOf(group);
      case EventVisibility.community:
        final parent = group.parentId == null
            ? group
            : communityById(group.parentId!);
        return isMemberOf(group) || (parent != null && isMemberOf(parent));
    }
  }

  List<CommunityEvent> get visibleEvents =>
      events.where(canSee).toList()..sort((a, b) => a.start.compareTo(b.start));

  List<CommunityEvent> get upcomingEvents =>
      visibleEvents.where((e) => !e.cancelled && e.start.isAfter(now)).toList();

  List<CommunityEvent> eventsOf(String communityId) => visibleEvents
      .where((e) => e.communityId == communityId && e.start.isAfter(now))
      .toList();

  Rsvp? myRsvp(CommunityEvent e) =>
      e.rsvps.where((r) => r.userId == me.id).firstOrNull;

  bool canManageEvent(CommunityEvent e) {
    final c = communityById(e.communityId);
    return c != null && canManage(c);
  }

  CommunityEvent? createEvent({
    required Community community,
    required String title,
    required EventType type,
    required String description,
    required DateTime start,
    required Place venue,
    Place? origin,
    required int capacity,
    required EventVisibility visibility,
    bool announce = true,
  }) {
    if (!canManage(community)) return null;
    final e = CommunityEvent(
      id: _newId(),
      communityId: community.id,
      creatorId: me.id,
      title: title,
      type: type,
      description: description,
      start: start,
      venue: venue,
      origin: origin,
      capacity: capacity,
      visibility: visibility,
    );
    events.add(e);
    _push((r) => r.insert('events', Rows.event(e)));
    // Members get one event notice, whether or not it is also announced.
    for (final id in community.members.keys) {
      if (id != me.id) {
        _notify(
          id,
          'New event',
          '${community.name}: $title',
          kind: NotifyKind.events,
        );
      }
    }
    if (announce) {
      postAnnouncement(
        community,
        'New event: $title',
        '${type.label} on ${fmtDateTime(start)} at ${venue.name}. '
            'Open Events to see the details and RSVP.',
        pinned: false,
        eventId: e.id,
      );
    }
    notifyListeners();
    return e;
  }

  void cancelEvent(CommunityEvent e) {
    if (!canManageEvent(e)) return;
    e.cancelled = true;
    _push((r) => r.update('events', {'cancelled': true}, {'id': e.id}));
    for (final r in e.rsvps) {
      if (r.userId != me.id) {
        _notify(r.userId, 'Event cancelled', e.title, kind: NotifyKind.events);
      }
    }
    notifyListeners();
  }

  // An event can fill up or be cancelled while the RSVP sheet is open.
  CommunityEvent? _activeEvent(String id) {
    final event = events.where((item) => item.id == id).firstOrNull;
    if (event == null ||
        !canParticipate ||
        !canSee(event) ||
        event.cancelled ||
        !event.start.isAfter(now)) {
      return null;
    }
    return event;
  }

  Future<String?> rsvp(CommunityEvent e, double startBatteryPct) {
    if (!startBatteryPct.isFinite ||
        startBatteryPct < 0 ||
        startBatteryPct > 100) {
      return Future.value('Choose a battery level between 0 and 100%.');
    }
    final event = _activeEvent(e.id);
    if (event == null) {
      return Future.value('This event is no longer available.');
    }
    final existing = myRsvp(event);
    if (existing == null && event.attendeeCount >= event.capacity) {
      return Future.value('This event is full.');
    }
    final viewer = me.id;
    final vehicle = existing?.vehicle ?? me.vehicle;
    return _saveConfirmed(
      action: ('rsvps', e.id),
      available: () => _activeEvent(e.id) != null,
      write: (store) => store.upsert('rsvps', {
        'event_id': e.id,
        'user_id': viewer,
        'vehicle_id': vehicle?.id,
        'start_battery_pct': startBatteryPct,
      }),
      apply: () {
        final latest = _activeEvent(e.id)!;
        final saved = myRsvp(latest);
        final updated = Rsvp(
          userId: viewer,
          vehicle: vehicle,
          startBatteryPct: startBatteryPct,
        );
        if (saved == null) {
          latest.rsvps.add(updated);
        } else {
          latest.rsvps[latest.rsvps.indexOf(saved)] = updated;
        }
      },
    );
  }

  Future<String?> cancelRsvp(CommunityEvent e) {
    final event = _activeEvent(e.id);
    if (event == null || myRsvp(event) == null) {
      return Future.value('This RSVP is no longer available.');
    }
    final viewer = me.id;
    return _saveConfirmed(
      action: ('rsvps', e.id),
      available: () => _activeEvent(e.id) != null,
      write: (store) =>
          store.delete('rsvps', {'event_id': e.id, 'user_id': viewer}),
      apply: () =>
          _activeEvent(e.id)!.rsvps.removeWhere((r) => r.userId == viewer),
    );
  }

  void setEventStop(CommunityEvent e, String? stationId) {
    if (!canManageEvent(e)) return;
    e.stopStationId = stationId;
    _push(
      (r) => r.update('events', {'stop_station_id': stationId}, {'id': e.id}),
    );
    notifyListeners();
  }

  // ───────────────────── M4 EV Charging & Services ─────────────────────

  /// Ranked stations for the user's vehicle, or null without a vehicle.
  Recommendation? get recommendation {
    final v = currentUser?.vehicle;
    if (v == null) return null;
    return ChargingRules.recommend(
      vehicle: v,
      batteryPct: batteryPct,
      reservePct: me.reservePct.toDouble(),
      lat: location.lat,
      lng: location.lng,
      stations: stations,
      now: now,
    );
  }

  void reportStatus(Station s, {required bool working, String note = ''}) {
    if (!canParticipate) return;
    final id = _newId();
    s.reports.add(
      StatusReport(
        id: id,
        userId: me.id,
        working: working,
        note: note,
        createdAt: now,
      ),
    );
    final row = {
      'id': id,
      'station_id': s.id,
      'user_id': me.id,
      'working': working,
      'note': note,
    };
    _push((r) => r.insert('status_reports', row));
    notifyListeners();
  }

  CheckIn? myCheckIn(Station s) => ChargingRules.activeCheckIns(
    s,
    now,
  ).where((c) => c.userId == me.id).firstOrNull;

  DateTime? get chargingUntil => chargingLightUntil(batteryFor());

  /// Self-reports still drive the existing artwork. They never change
  /// the vehicle's charging state or supersede a later stop or pause.
  DateTime? chargingLightUntil(BatterySnapshot battery, {Station? atStation}) {
    final userId = currentUser?.id;
    if (userId == null ||
        (battery.key != null && battery.key!.account != userId)) {
      return null;
    }
    if (battery.charging != ChargingState.unknown) return battery.chargingUntil;
    final time = now;
    DateTime? latest;
    for (final station in atStation == null ? stations : [atStation]) {
      for (final entry in station.checkIns) {
        if (entry.userId != userId ||
            !entry.charging ||
            entry.createdAt.isAfter(time)) {
          continue;
        }
        if (latest == null || entry.createdAt.isAfter(latest)) {
          latest = entry.createdAt;
        }
      }
    }
    if (latest == null ||
        (battery.chargingAt != null && !latest.isAfter(battery.chargingAt!))) {
      return null;
    }
    final end = latest.add(ChargingRules.checkInExpiry);
    return end.isAfter(time) ? end : null;
  }

  void checkIn(Station s, {required bool charging}) {
    if (!canParticipate) return;
    _invalidateStationActivity();
    s.checkIns.removeWhere((c) => c.userId == me.id);
    s.checkIns.add(CheckIn(userId: me.id, charging: charging, createdAt: now));
    final row = {
      'station_id': s.id,
      'user_id': me.id,
      'charging': charging,
      'created_at': now.toUtc().toIso8601String(),
    };
    _push((r) => r.upsert('check_ins', row));
    _lastCheckInWrite = _writes;
    notifyListeners();
  }

  void checkOut(Station s) {
    _invalidateStationActivity();
    s.checkIns.removeWhere((c) => c.userId == me.id);
    final row = {'station_id': s.id, 'user_id': me.id};
    _push((r) => r.delete('check_ins', row));
    _lastCheckInWrite = _writes;
    notifyListeners();
  }

  /// Verified (approved) listings shown in the directory.
  List<ServiceProvider> get directory =>
      providers.where((p) => p.status == ApprovalStatus.approved).toList();

  List<ServiceProvider> get myListings =>
      providers.where((p) => p.ownerId == me.id).toList();

  /// Tribes the user leads or serves as officer, which may endorse providers.
  List<Community> get myManagedTribes =>
      managedGroups.where((c) => c.isTribe).toList();

  void toggleRecommendation(ServiceProvider p, Community tribe) {
    if (!canManage(tribe)) return;
    final row = {'provider_id': p.id, 'tribe_id': tribe.id};
    if (p.recommendedBy.remove(tribe.id)) {
      _push((r) => r.delete('provider_recommendations', row));
    } else {
      p.recommendedBy.add(tribe.id);
      _push((r) => r.insert('provider_recommendations', row));
    }
    notifyListeners();
  }

  /// Saves a provider's own listing. New listings wait for admin approval.
  Future<String?> saveListing({
    ServiceProvider? existing,
    required String name,
    required ProviderCategory category,
    required String description,
    required List<String> brands,
    required List<String> services,
    required String address,
    required String city,
    required String contact,
  }) {
    if (name.trim().isEmpty ||
        address.trim().isEmpty ||
        !services.any((s) => s.trim().isNotEmpty)) {
      return Future.value('Enter a business name, service and address.');
    }
    final viewer = me.id;
    final draft = ServiceProvider(
      id: existing?.id ?? _newId(),
      ownerId: viewer,
      name: name.trim(),
      category: category,
      description: description.trim(),
      brands: List.unmodifiable(brands),
      services: List.unmodifiable(services),
      address: address.trim(),
      city: city.trim(),
      lat: existing?.lat ?? location.lat,
      lng: existing?.lng ?? location.lng,
      contact: contact.trim(),
      status: ApprovalStatus.pending,
    );
    return _saveConfirmed(
      action: ('providers', existing?.id ?? 'new'),
      available: () =>
          isProvider &&
          (existing == null ||
              (existing.ownerId == viewer &&
                  providerById(existing.id)?.ownerId == viewer)),
      write: (store) => existing == null
          ? store.insert('providers', Rows.provider(draft))
          : store.update('providers', Rows.providerDetails(draft), {
              'id': draft.id,
              'owner_id': viewer,
            }),
      apply: () {
        final current = providerById(draft.id);
        if (current == null) {
          providers.add(draft);
        } else {
          current
            ..name = draft.name
            ..category = draft.category
            ..description = draft.description
            ..brands = draft.brands
            ..services = draft.services
            ..address = draft.address
            ..city = draft.city
            ..contact = draft.contact;
        }
      },
    );
  }

  // ───────────────────── M5 Admin & Community Insights ─────────────────────

  List<Community> get pendingCommunities => isAdmin
      ? communities.where((c) => c.status == ApprovalStatus.pending).toList()
      : const [];

  List<ServiceProvider> get pendingProviders => isAdmin
      ? providers.where((p) => p.status == ApprovalStatus.pending).toList()
      : const [];

  List<AppUser> get pendingVerifications => isAdmin
      ? users
            .where((u) => u.verification == VerificationStatus.pending)
            .toList()
      : const [];

  void decideCommunity(Community c, {required bool approve}) {
    if (!isAdmin) return;
    c.status = approve ? ApprovalStatus.approved : ApprovalStatus.rejected;
    _push(
      (r) => r.update('communities', {'status': c.status.name}, {'id': c.id}),
    );
    _log('${approve ? 'Approved' : 'Rejected'} community "${c.name}"');
    for (final id in c.members.keys) {
      _notify(
        id,
        approve ? 'Community approved' : 'Community not approved',
        c.name,
      );
    }
    notifyListeners();
  }

  void decideProvider(ServiceProvider p, {required bool approve}) {
    if (!isAdmin) return;
    p.status = approve ? ApprovalStatus.approved : ApprovalStatus.rejected;
    _push(
      (r) => r.update('providers', {'status': p.status.name}, {'id': p.id}),
    );
    _log('${approve ? 'Verified' : 'Rejected'} provider "${p.name}"');
    _notify(
      p.ownerId,
      approve ? 'Listing approved' : 'Listing not approved',
      p.name,
      kind: NotifyKind.account,
    );
    notifyListeners();
  }

  /// Verifies an owner, or declines the request. No document is stored:
  /// upload is not connected yet.
  void decideVerification(AppUser u, {required bool approve}) {
    if (!isAdmin) return;
    u.verification = approve
        ? VerificationStatus.verified
        : VerificationStatus.rejected;
    _push(
      (r) => r.update(
        'profiles',
        {'verification': u.verification.name},
        {'id': u.id},
      ),
    );
    _log('${approve ? 'Verified' : 'Declined'} owner ${u.name}');
    _notify(
      u.id,
      approve ? 'Ownership verified' : 'Verification declined',
      approve
          ? 'Your profile now shows the verified-owner label.'
          : 'You can submit a new proof from Profile.',
      kind: NotifyKind.account,
    );
    notifyListeners();
  }

  void _log(String action) {
    if (!isAdmin) return;
    _audit.add(AuditEntry(me.id, action, now));
    final row = {'actor_id': me.id, 'action': action};
    _push((r) => r.insert('audit_log', row));
  }

  // ─────────────────────────── Notifications ───────────────────────────

  /// Delivers a notification on sample data. With a backend the database
  /// creates notifications itself from the action that causes them, so the
  /// app sends none (users cannot write notifications for each other).
  void _notify(
    String userId,
    String title,
    String body, {
    NotifyKind kind = NotifyKind.community,
  }) {
    if (isRemote) return;
    // Seeded directory entries have no owner to notify.
    if (userId.isEmpty) return;
    // Respect the recipient's notification preferences. Account notices
    // (approvals and verification) are always delivered.
    final to = userById(userId);
    final wanted = switch (kind) {
      NotifyKind.community => to?.notifyCommunity ?? true,
      NotifyKind.events => to?.notifyEvents ?? true,
      NotifyKind.polls => to?.notifyPolls ?? true,
      NotifyKind.account => true,
    };
    if (!wanted) return;
    notifications.add(
      AppNotification(userId: userId, title: title, body: body, at: now),
    );
  }

  List<AppNotification> get myNotifications =>
      notifications.where((n) => n.userId == null || n.userId == me.id).toList()
        ..sort((a, b) => b.at.compareTo(a.at));

  int get unreadCount => myNotifications.where((n) => !n.read).length;

  void markNotificationsRead() {
    for (final n in myNotifications) {
      n.read = true;
    }
    final userId = me.id;
    _push(
      (r) => r.update('notifications', {'read': true}, {'user_id': userId}),
    );
    notifyListeners();
  }
}
