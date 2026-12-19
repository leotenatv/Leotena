import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../data/api_client.dart';
import '../data/content_repository.dart';
import '../data/payment_config.dart';
import '../data/push_notifications.dart';
import '../data/sonicpesa_payment_service.dart';
import '../models/models.dart';

/// Show the "ongeza muda" warning when this many days (or fewer) are left.
const int kExpiryWarningDays = 3;

/// Central app state (MVVM view-model / state management via ChangeNotifier).
///
/// Holds subscription status, favorites, the currently playing source and the
/// active live channel. All content (movies/channels/schedule/pricing) is
/// fetched from the backend on [bootstrap]; the admin panel is the only
/// place that data is ever written. Entitlement (premium/expiry) is likewise
/// server truth, refreshed via [refreshDeviceStatus].
class SonicPaymentWait {
  const SonicPaymentWait({this.status, this.timedOut = false, this.cancelled = false});

  final SonicpesaStatusResult? status;
  final bool timedOut;
  final bool cancelled;
}

class AppState extends ChangeNotifier {
  final ApiClient _api = ApiClient();
  late final ContentRepository _repo = ContentRepository(_api);
  late final SonicpesaPaymentService _sonicPay = SonicpesaPaymentService(api: _api);

  /// Silent background refresh so admin changes show up without a restart.
  static const _autoRefreshInterval = Duration(seconds: 30);
  Timer? _autoRefreshTimer;
  StreamSubscription<String>? _fcmTokenSub;
  bool _refreshing = false;

  // ---- Account ----
  bool _subscribed = false; // new users start FREE
  DateTime _subEnd = DateTime(2026, 12, 12, 23, 59, 59);
  String _userName = 'Mtumiaji';
  String _phoneNumber = '';
  String? _deviceId;

  /// Support WhatsApp number (digits with country code). Fetched at boot.
  AppSettings _appSettings = const AppSettings();
  String _currentVersion = '';
  int _currentBuild = 0;

  List<SubscriptionPackage> _packages = [];
  SubscriptionPackage? _pendingPackage;
  bool _awaitingPaymentConfirmation = false;

  // ---- Content (fetched from the backend; admin is the only writer) ----
  List<Movie> _movies = [];
  List<Channel> _channels = [];
  List<ScheduleItem> _schedule = [];
  List<CarouselBanner> _banners = [];
  List<FreeOffer> _offers = [];
  final Set<String> _promptedOfferIds = {};
  bool loadingContent = true;
  String? contentError;

  bool get subscribed {
    if (!_subscribed) return false;
    // Lock again the moment the purchased period ends (server also refreshes this).
    return _subEnd.isAfter(DateTime.now());
  }
  DateTime get subEnd => _subEnd;

  /// True once the server has told us this install has (or had) a timed kifurushi.
  /// A brand-new free install never sets it, so it is never nagged to "renew".
  bool _hadTimedPremium = false;

  /// The kifurushi ran out and the user is locked out again.
  bool get subscriptionExpired =>
      _hadTimedPremium && !subscribed && !_subEnd.isAfter(DateTime.now());

  /// Active, but ending within [kExpiryWarningDays] days.
  bool get subscriptionEndingSoon =>
      subscribed && _subEnd.difference(DateTime.now()) <= const Duration(days: kExpiryWarningDays);

  String get userName => _userName;
  String get phoneNumber => _phoneNumber;
  String get supportWhatsApp => _appSettings.supportWhatsApp;
  AppSettings get appSettings => _appSettings;
  bool get maintenanceMode => _appSettings.maintenanceMode;
  bool get forceUpdateRequired =>
      _appSettings.updateRequired(currentVersion: _currentVersion, currentBuild: _currentBuild);
  String get currentAppVersion => _currentVersion;
  int get currentAppBuild => _currentBuild;
  List<SubscriptionPackage> get packages => List.unmodifiable(_packages);
  SubscriptionPackage? get pendingPackage => _pendingPackage;
  bool get awaitingPaymentConfirmation => _awaitingPaymentConfirmation;
  String get userInitial =>
      _userName.trim().isEmpty ? 'M' : _userName.trim()[0].toUpperCase();
  /// Stable per-install identifier, generated once and persisted. Empty
  /// until [ensureDeviceRegistered] has run once at boot.
  String get deviceId => _deviceId ?? '';

  List<Movie> get movies => List.unmodifiable(_movies);
  List<Channel> get channels => List.unmodifiable(_channels);
  List<ScheduleItem> get schedule => List.unmodifiable(_schedule);
  List<CarouselBanner> get banners => List.unmodifiable(_banners);
  List<FreeOffer> get activeOffers => List.unmodifiable(_offers);

  /// Active offers this device can still claim right now.
  List<FreeOffer> get claimableOffers =>
      _offers.where((o) => o.canClaim).toList(growable: false);

  /// Claimable offers that have not yet popped up during this app session.
  List<FreeOffer> get unpromptedClaimableOffers =>
      _offers.where((o) => o.canClaim && !_promptedOfferIds.contains(o.id)).toList(growable: false);

  void markOffersPrompted(Iterable<String> offerIds) {
    _promptedOfferIds.addAll(offerIds);
  }

  // ---- Curated home-screen rows from admin-saved API data ----
  List<Channel> get freeChannels =>
      _channels.where((c) => !c.premium).toList();

  List<Channel> channelsByCategory(String category) =>
      _channels.where((c) => c.category == category).toList();

  List<Movie> moviesByCategory(String category) =>
      _movies.where((m) => m.category == category).toList();

  List<Movie> get newlyAdded => List<Movie>.from(_movies).reversed.toList();

  List<Movie> get premiumFilms => _movies.where((m) => m.premium).toList();

  List<Movie> get topRated {
    final sorted = List<Movie>.from(_movies)
      ..sort((a, b) => (double.tryParse(b.rating) ?? 0).compareTo(double.tryParse(a.rating) ?? 0));
    return sorted;
  }

  List<Movie> related(String excludeId) =>
      _movies.where((m) => m.id != excludeId).toList();

  /// Resolve a carousel slide to a playable movie (title match), if any.
  Movie? movieForBanner(CarouselBanner banner) {
    final title = banner.title.trim().toLowerCase();
    for (final m in _movies) {
      if (m.title.trim().toLowerCase() == title) return m;
    }
    return null;
  }

  Duration get remaining {
    final d = _subEnd.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  // ---- Bootstrap ----
  /// Fetches everything the home/search/ratiba/pricing screens show. Called
  /// once from splash_screen.dart before the app navigates in.
  Future<void> bootstrap() async {
    loadingContent = true;
    contentError = null;
    notifyListeners();
    try {
      await _loadPackageInfo();
      await _loadContent();
      _startAutoRefresh();
    } on ApiException catch (e) {
      contentError = e.message;
    } catch (_) {
      contentError = 'Imeshindwa kuunganisha na seva. Angalia mtandao kisha jaribu tena.';
    } finally {
      loadingContent = false;
      notifyListeners();
    }
  }

  /// Pull-to-refresh / auto-poll entry point. Does not flip [loadingContent]
  /// so the UI stays put while data quietly updates.
  Future<void> refreshContent() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await _loadContent();
      if (_autoRefreshTimer == null) _startAutoRefresh();
      await refreshDeviceStatus();
    } catch (_) {
      // Keep last known content on transient DNS / network failures.
    } finally {
      _refreshing = false;
      notifyListeners();
    }
  }

  Future<void> _loadContent() async {
    try {
      _appSettings = await _repo.fetchSettings();
    } catch (_) {
      // Keep last known settings so a blip cannot drop an active gate.
    }
    final results = await Future.wait([
      _repo.fetchChannelsAndMovies(),
      _repo.fetchCarousel(),
      _repo.fetchSchedule(),
      _repo.fetchPackages(),
    ]);
    final content = results[0] as ContentResult;
    _channels = content.channels;
    _movies = content.movies;
    _banners = results[1] as List<CarouselBanner>;
    _schedule = results[2] as List<ScheduleItem>;
    final pkgs = results[3] as List<SubscriptionPackage>;
    if (pkgs.isNotEmpty) _packages = pkgs;
    await _loadOffersQuietly();
    contentError = null;
  }

  Future<void> _loadOffersQuietly() async {
    try {
      _offers = await _repo.fetchActiveOffers(deviceId: _deviceId);
    } catch (_) {
      // Keep last known offers on transient blips or if older server lacks /offers/active.
    }
  }

  Future<void> refreshOffers() async {
    await _loadOffersQuietly();
    notifyListeners();
  }

  /// Claims a limited-slot free offer on the backend and immediately unlocks
  /// Premium access for this device.
  Future<OfferClaimResult> claimOffer(FreeOffer offer) async {
    final id = _deviceId;
    if (id == null || id.isEmpty) {
      return const OfferClaimResult(
        success: false,
        message: 'Kitambulisho cha kifaa bado kinaandaliwa. Jaribu tena.',
      );
    }
    try {
      final res = await _repo.claimOffer(offer.id, deviceId: id, userName: _userName);
      final deviceJson = res['device'] as Map<String, dynamic>?;
      if (deviceJson != null) {
        _applyDeviceStatus(deviceJson);
      }
      final offerJson = res['offer'] as Map<String, dynamic>?;
      final updatedOffer = offerJson != null
          ? FreeOffer.fromJson(offerJson)
          : offer.copyWith(
              claimedCount: offer.claimedCount + 1,
              remainingSlots: (offer.remainingSlots - 1).clamp(0, offer.totalSlots),
              claimedByMe: true,
            );
      _offers = [
        for (final item in _offers) item.id == updatedOffer.id ? updatedOffer : item,
      ];
      _promptedOfferIds.add(updatedOffer.id);
      notifyListeners();
      final grantedRaw = res['grantedUntil'] as String?;
      final grantedUntil = grantedRaw != null ? DateTime.tryParse(grantedRaw) : _subEnd;
      return OfferClaimResult(
        success: true,
        message: 'Umepata ${updatedOffer.displayDuration} za kutazama chaneli zote BURE!',
        grantedUntil: grantedUntil,
        offer: updatedOffer,
      );
    } on ApiException catch (e) {
      unawaited(refreshOffers());
      return OfferClaimResult(success: false, message: e.message);
    } catch (_) {
      return const OfferClaimResult(
        success: false,
        message: 'Imeshindwa kuchukua ofa. Angalia mtandao kisha jaribu tena.',
      );
    }
  }

  Future<void> _loadPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      _currentVersion = info.version;
      _currentBuild = int.tryParse(info.buildNumber) ?? 0;
    } catch (_) {
      // Web / missing plugin — version gates fall back to app version string only.
    }
  }

  void _startAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
      refreshContent();
    });
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _fcmTokenSub?.cancel();
    super.dispose();
  }

  /// Generates (once) and persists a stable per-install device id, then
  /// registers/refreshes it with the backend. Safe to call every boot.
  Future<void> ensureDeviceRegistered() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('device_id');
    if (id == null) {
      id = 'LT-${const Uuid().v4()}';
      await prefs.setString('device_id', id);
    }
    _deviceId = id;
    notifyListeners();
    try {
      final res = await _repo.registerDevice(id, name: _userName, phone: _phoneNumber);
      _applyDeviceStatus(res);
      await _loadOffersQuietly();
      notifyListeners();
    } catch (_) {
      // Offline/first-run failure is non-fatal — stays on local FREE state.
      // Skip FCM upload: PUT /devices/:id/fcm-token 404s if register never landed.
      return;
    }
    unawaited(_registerForPush(id));
  }

  /// Requests notification permission (with sound) and registers this device's
  /// FCM token with the backend so admin broadcasts reach it.
  /// Best-effort: permission denial or a token fetch failure is non-fatal.
  Future<void> _registerForPush(String id) async {
    try {
      final token = await requestPushPermissionAndToken();
      if (token != null) await _repo.updateFcmToken(id, token);
      await subscribeLeotenaPushTopics(isPremium: _subscribed);
      await _fcmTokenSub?.cancel();
      _fcmTokenSub = FirebaseMessaging.instance.onTokenRefresh.listen((t) {
        _repo.updateFcmToken(id, t).catchError((_) {});
      });
    } catch (_) {
      // No Google Play services, permission denied, etc. — notifications
      // just won't arrive; the rest of the app is unaffected.
    }
  }

  /// Re-fetches this device's status from the server. Called at boot,
  /// whenever the account screen opens, and on each content auto-refresh.
  Future<void> refreshDeviceStatus() async {
    final id = _deviceId;
    if (id == null) return;
    try {
      final res = await _repo.fetchDeviceStatus(id);
      _applyDeviceStatus(res);
    } catch (_) {
      // Transient failure — keep last known state.
    }
  }

  void _applyDeviceStatus(Map<String, dynamic> json) {
    final access = json['hasPremiumAccess'] as bool?;
    final premiumUntil = json['premiumUntil'] as String?;
    DateTime? until;
    if (premiumUntil != null) {
      until = DateTime.tryParse(premiumUntil);
      if (until != null) {
        _subEnd = until;
        _hadTimedPremium = true;
      }
    }
    final wasPremium = _subscribed;
    if (access != null) {
      _subscribed = access;
      // Lifetime / repaired premium without an expiry must not be locked by a stale _subEnd.
      if (access && until == null && !_subEnd.isAfter(DateTime.now())) {
        _subEnd = DateTime.now().add(const Duration(days: 3650));
      }
    }
    // Expired entitlement must not keep channels unlocked.
    if (_subscribed && !_subEnd.isAfter(DateTime.now())) {
      _subscribed = false;
    }
    if (wasPremium != _subscribed) {
      unawaited(subscribeLeotenaPushTopics(isPremium: _subscribed));
    }
    if (_subscribed) _awaitingPaymentConfirmation = false;
    final name = json['name'] as String?;
    final phone = json['phone'] as String?;
    if (name != null && name.isNotEmpty) _userName = name;
    if (phone != null && phone.isNotEmpty) _phoneNumber = phone;
    notifyListeners();
  }

  /// Unlocks all premium channels/movies for [until] (or [fallbackDays] from now/existing).
  void _unlockPremium({DateTime? until, int? fallbackDays}) {
    _subscribed = true;
    _hadTimedPremium = true;
    final now = DateTime.now();
    if (until != null && until.isAfter(now)) {
      _subEnd = until;
    } else if (fallbackDays != null && fallbackDays > 0) {
      final base = _subEnd.isAfter(now) ? _subEnd : now;
      _subEnd = base.add(Duration(days: fallbackDays));
    } else if (!_subEnd.isAfter(now)) {
      _subEnd = now.add(const Duration(days: 30));
    }
    _awaitingPaymentConfirmation = false;
    unawaited(subscribeLeotenaPushTopics(isPremium: true));
    notifyListeners();
  }

  void setProfile({required String name, required String phone}) {
    _userName = name.trim().isEmpty ? 'Mtumiaji' : name.trim();
    _phoneNumber = phone.trim();
    notifyListeners();
    final id = _deviceId;
    if (id != null) {
      // Fire-and-forget: non-blocking UX, failure just means the admin
      // panel's Devices list won't see the new name/phone until next sync.
      _pushProfileUpdate(id);
    }
  }

  Future<void> _pushProfileUpdate(String id) async {
    try {
      await _repo.updateDeviceProfile(id, name: _userName, phone: _phoneNumber);
    } catch (_) {
      // non-blocking — ignore transient failures
    }
  }

  void submitPaymentPending(SubscriptionPackage pkg) {
    _pendingPackage = pkg;
    _awaitingPaymentConfirmation = true;
    notifyListeners();
  }

  /// Mock/manual-confirmation fallback — server refresh only; never unlocks alone.
  void confirmPayment() {
    unawaited(refreshDeviceStatus());
  }

  void activatePackage(SubscriptionPackage pkg, {required String name, required String phone}) {
    _userName = name.trim().isEmpty ? 'Mtumiaji' : name.trim();
    _phoneNumber = phone.trim();
    _pendingPackage = pkg;
    unawaited(refreshDeviceStatus());
  }

  /// Starts SonicPesa USSD push for [pkg]. Does not unlock premium until
  /// [pollSonicPayment] (or webhook) reports completion.
  Future<SonicpesaInitiateResult> initiateSonicPayment({
    required SubscriptionPackage pkg,
    required String name,
    required String phone,
  }) async {
    final id = _deviceId;
    if (id == null || id.isEmpty) {
      throw SonicpesaPaymentException('Kitambulisho cha kifaa hakipo. Anza upya programu.');
    }
    final trimmedName = name.trim().isEmpty ? 'Mtumiaji' : name.trim();
    final localPhone = PaymentConfig.normalizeTzLocalPhone(phone);
    if (localPhone == null) {
      throw SonicpesaPaymentException(
        'Weka namba ya simu sahihi: 07…, 06… (Halotel 061/062/063), au 255…',
      );
    }
    if (!PaymentConfig.isValidFullName(trimmedName)) {
      throw SonicpesaPaymentException('Tafadhali jaza jina kamili (angalau majina mawili).');
    }

    setProfile(name: trimmedName, phone: localPhone);
    submitPaymentPending(pkg);

    final init = await _sonicPay.initiate(
      deviceId: id,
      userName: trimmedName,
      phone: localPhone,
      planId: pkg.id,
    );

    // Only unlock immediately for explicit local/dev completes — never for a
    // pending SonicPesa USSD push (user must enter PIN first).
    if (init.completed && init.local) {
      DateTime? until = init.premiumUntil;
      if (init.deviceJson != null) {
        _applyDeviceStatus(init.deviceJson!);
        final rawUntil = init.deviceJson!['premiumUntil'] as String?;
        until ??= rawUntil != null ? DateTime.tryParse(rawUntil) : null;
      }
      _unlockPremium(until: until, fallbackDays: pkg.days);
      try {
        await refreshDeviceStatus();
      } catch (_) {}
      if (!subscribed) _unlockPremium(until: until, fallbackDays: pkg.days);
    }

    return init;
  }

  /// One status poll. On success, upgrades the account to premium for the
  /// purchased period and unlocks all premium channels/movies immediately.
  Future<SonicpesaStatusResult> pollSonicPayment({
    required String orderId,
    String? userName,
    String? phone,
    String? planId,
  }) async {
    final id = _deviceId;
    if (id == null || id.isEmpty) {
      throw SonicpesaPaymentException('Kitambulisho cha kifaa hakipo. Anza upya programu.');
    }
    final status = await _sonicPay.checkStatus(
      deviceId: id,
      orderId: orderId,
      userName: userName ?? _userName,
      phone: phone ?? _phoneNumber,
      planId: planId ?? _pendingPackage?.id,
    );
    if (status.completed) {
      DateTime? until = status.premiumUntil;
      if (status.deviceJson != null) {
        _applyDeviceStatus(status.deviceJson!);
        final rawUntil = status.deviceJson!['premiumUntil'] as String?;
        until ??= rawUntil != null ? DateTime.tryParse(rawUntil) : null;
      }
      final serverConfirmed =
          status.deviceJson?['hasPremiumAccess'] == true ||
          (until != null && until.isAfter(DateTime.now()));
      if (serverConfirmed) {
        _unlockPremium(until: until, fallbackDays: _pendingPackage?.days);
      }
      try {
        await refreshDeviceStatus();
      } catch (_) {}
    }
    return status;
  }

  /// Waits out a busy PIN queue, then the USSD window.
  /// Queue time does not consume the time the user has to enter the PIN.
  Future<SonicPaymentWait> awaitSonicPayment({
    required String orderId,
    required bool Function() alive,
    void Function(String message)? onProgress,
    String? userName,
    String? phone,
    String? planId,
  }) async {
    var queueWaits = 0;
    var pinWaits = 0;
    while (alive() && queueWaits < 150 && pinWaits < 60) {
      if (queueWaits + pinWaits > 0) {
        final waitingOnQueue = pinWaits == 0 && queueWaits > 0;
        await Future.delayed(
          waitingOnQueue
              ? const Duration(seconds: 2)
              : (pinWaits < 12 ? const Duration(seconds: 3) : const Duration(seconds: 5)),
        );
      }
      if (!alive()) break;
      try {
        final status = await pollSonicPayment(
          orderId: orderId,
          userName: userName ?? _userName,
          phone: phone ?? _phoneNumber,
          planId: planId ?? _pendingPackage?.id,
        );
        if (!alive()) break;
        if (status.queued) {
          queueWaits++;
          onProgress?.call(
            status.message != null && status.message!.trim().isNotEmpty
                ? status.message!.trim()
                : 'Ombi la PIN linatumwa kwa simu yako. Usifunge ukurasa.',
          );
          continue;
        }
        pinWaits++;
        if (status.completed && subscribed) {
          return SonicPaymentWait(status: status);
        }
        if (status.completed) {
          onProgress?.call('Tunasubiri kuwasha ufikiaji wa Premium…');
          continue;
        }
        if (status.failed) return SonicPaymentWait(status: status);
        final prompt = (phone != null && phone.trim().isNotEmpty)
            ? PaymentConfig.paymentPromptFor(phone)
            : 'Angalia simu yako na thibitisha PIN.';
        onProgress?.call(
          pinWaits < 8
              ? prompt
              : 'Bado tunasubiri uthibitisho wa ${PaymentConfig.networkLabel(PaymentConfig.detectNetwork(phone ?? ''))}…',
        );
      } on SonicpesaPaymentException catch (e) {
        final code = e.statusCode;
        if (code == 429 || code == 500 || code == 502 || code == 503 || code == 504) {
          onProgress?.call('Seva inaendelea kuchakata malipo…');
          await Future.delayed(const Duration(seconds: 5));
          continue;
        }
        onProgress?.call(
          phone != null && phone.trim().isNotEmpty ? PaymentConfig.paymentPromptFor(phone) : e.message,
        );
      }
    }
    if (!alive()) return const SonicPaymentWait(cancelled: true);
    return const SonicPaymentWait(timedOut: true);
  }

  // ---- Favorites ----
  final Set<String> _favorites = {};
  bool isFavorite(String id) => _favorites.contains(id);
  void toggleFavorite(String id) {
    if (!_favorites.add(id)) _favorites.remove(id);
    notifyListeners();
  }

  // ---- Playback ----
  PlaybackSource? _nowPlaying;
  PlaybackSource? get nowPlaying => _nowPlaying;
  String? get nowChannelId => _nowPlaying?.channelId;

  void play(PlaybackSource source) {
    _nowPlaying = source;
    notifyListeners();
  }

  void stop() {
    _nowPlaying = null;
    notifyListeners();
  }

  /// Switch live channel from inside the player. Returns false if the
  /// channel is premium and the user is not subscribed (caller should then
  /// route to the payment screen).
  bool switchChannel(Channel c) {
    if (c.premium && !subscribed) return false;
    _nowPlaying = PlaybackSource.fromChannel(c);
    notifyListeners();
    return true;
  }

  bool channelLocked(Channel c) => c.premium && !subscribed;

  bool movieLocked(Movie m) => m.premium && !subscribed;

  Channel? get currentChannel {
    final id = nowChannelId;
    if (id == null) return null;
    for (final c in _channels) {
      if (c.id == id) return c;
    }
    return null;
  }
}
