import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../utils/color_hex.dart';
import '../utils/icon_map.dart';

/// Builds a Tanzania (EAT) wall-clock timestamp as a Z-suffixed ISO string
/// WITHOUT applying the running device's timezone offset — the numbers
/// travel to/from the server exactly as entered, always.
String tzIsoString(DateTime dt) {
  String p2(int v) => v.toString().padLeft(2, '0');
  return '${dt.year.toString().padLeft(4, '0')}-${p2(dt.month)}-${p2(dt.day)}T${p2(dt.hour)}:${p2(dt.minute)}:00.000Z';
}

enum UserPlan { free, premium }

enum PremiumDurationUnit { minutes, hours, days, weeks }

/// DRM protection applied to a channel's stream.
enum ChannelDrm { none, widevine, clearkey }

const kChannelDrmLabels = <ChannelDrm, String>{
  ChannelDrm.none: 'Hakuna',
  ChannelDrm.widevine: 'Widevine',
  ChannelDrm.clearkey: 'ClearKey',
};

/// Categories used on the Leotena user home chips.
const kChannelCategories = <String>[
  'football',
  'movies',
  'tamthilia',
  'katuni',
  'burudani',
  'wanyama',
];

const kCategoryLabels = <String, String>{
  'football': 'Football',
  'movies': 'Movies',
  'tamthilia': 'Tamthilia',
  'katuni': 'Katuni',
  'burudani': 'Burudani',
  'wanyama': 'Wanyama',
};

class AdminSettings {
  final String supportWhatsApp;
  final bool maintenanceMode;
  final String maintenanceMessage;
  final bool forceUpdateEnabled;
  final int minCodeVersion;
  final String minAppVersion;
  final String forceUpdateMessage;
  final String playStoreUrl;

  const AdminSettings({
    this.supportWhatsApp = '255712345678',
    this.maintenanceMode = false,
    this.maintenanceMessage = '',
    this.forceUpdateEnabled = false,
    this.minCodeVersion = 0,
    this.minAppVersion = '',
    this.forceUpdateMessage = '',
    this.playStoreUrl = 'https://play.google.com/store/apps/details?id=com.ghettodevelopers.leotena',
  });

  factory AdminSettings.fromJson(Map<String, dynamic> json) => AdminSettings(
        supportWhatsApp: json['supportWhatsApp'] as String? ?? '255712345678',
        maintenanceMode: json['maintenanceMode'] == true || json['maintenanceMode'] == 1 || json['maintenanceMode'] == 'true',
        maintenanceMessage: json['maintenanceMessage'] as String? ?? '',
        forceUpdateEnabled:
            json['forceUpdateEnabled'] == true || json['forceUpdateEnabled'] == 1 || json['forceUpdateEnabled'] == 'true',
        minCodeVersion: (json['minCodeVersion'] as num?)?.toInt() ??
            int.tryParse('${json['minCodeVersion'] ?? ''}') ??
            0,
        minAppVersion: json['minAppVersion'] as String? ?? '',
        forceUpdateMessage: json['forceUpdateMessage'] as String? ?? '',
        playStoreUrl: json['playStoreUrl'] as String? ??
            'https://play.google.com/store/apps/details?id=com.ghettodevelopers.leotena',
      );

  Map<String, dynamic> toJson() => {
        'supportWhatsApp': supportWhatsApp,
        'maintenanceMode': maintenanceMode,
        'maintenanceMessage': maintenanceMessage,
        'forceUpdateEnabled': forceUpdateEnabled,
        'minCodeVersion': minCodeVersion,
        'minAppVersion': minAppVersion,
        'forceUpdateMessage': forceUpdateMessage,
        'playStoreUrl': playStoreUrl,
      };

  AdminSettings copyWith({
    String? supportWhatsApp,
    bool? maintenanceMode,
    String? maintenanceMessage,
    bool? forceUpdateEnabled,
    int? minCodeVersion,
    String? minAppVersion,
    String? forceUpdateMessage,
    String? playStoreUrl,
  }) {
    return AdminSettings(
      supportWhatsApp: supportWhatsApp ?? this.supportWhatsApp,
      maintenanceMode: maintenanceMode ?? this.maintenanceMode,
      maintenanceMessage: maintenanceMessage ?? this.maintenanceMessage,
      forceUpdateEnabled: forceUpdateEnabled ?? this.forceUpdateEnabled,
      minCodeVersion: minCodeVersion ?? this.minCodeVersion,
      minAppVersion: minAppVersion ?? this.minAppVersion,
      forceUpdateMessage: forceUpdateMessage ?? this.forceUpdateMessage,
      playStoreUrl: playStoreUrl ?? this.playStoreUrl,
    );
  }
}

class DashboardStats {
  final int totalUsers;
  final int premiumUsers;
  final String revenueTzs;
  final String adRevenueTzs;
  final double userGrowthPct;
  final double premiumGrowthPct;
  final double revenueGrowthPct;

  const DashboardStats({
    required this.totalUsers,
    required this.premiumUsers,
    required this.revenueTzs,
    required this.adRevenueTzs,
    required this.userGrowthPct,
    required this.premiumGrowthPct,
    required this.revenueGrowthPct,
  });
}

class AppUser {
  final String id;
  final String name;
  final String phone;
  final String deviceId;
  final UserPlan plan;
  final String joined;
  final bool active;
  /// When premium access ends. Null = no timed grant (legacy / manual plan only).
  final DateTime? premiumUntil;

  const AppUser({
    required this.id,
    required this.name,
    required this.phone,
    required this.deviceId,
    required this.plan,
    required this.joined,
    this.active = true,
    this.premiumUntil,
  });

  bool get hasPremiumAccess {
    if (premiumUntil != null) return premiumUntil!.isAfter(DateTime.now());
    return plan == UserPlan.premium;
  }

  /// Prefer profile name; fall back to Device ID so unnamed installs stay reachable.
  String get displayLabel {
    final n = name.trim();
    if (n.isNotEmpty) return n;
    final d = deviceId.trim();
    if (d.isNotEmpty) return d;
    return id;
  }

  factory AppUser.fromJson(Map<String, dynamic> json) => AppUser(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        deviceId: json['deviceId'] as String? ?? '',
        plan: (json['plan'] as String?) == 'PREMIUM' ? UserPlan.premium : UserPlan.free,
        joined: json['createdAt'] != null
            ? DateFormat('MMM yyyy').format(DateTime.parse(json['createdAt'] as String).toLocal())
            : '',
        active: json['active'] as bool? ?? true,
        premiumUntil: json['premiumUntil'] != null ? DateTime.parse(json['premiumUntil'] as String) : null,
      );

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'name': name,
        'phone': phone,
        'active': active,
      };

  AppUser copyWith({
    String? name,
    String? phone,
    String? deviceId,
    UserPlan? plan,
    String? joined,
    bool? active,
    DateTime? premiumUntil,
    bool clearPremiumUntil = false,
  }) {
    return AppUser(
      id: id,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      deviceId: deviceId ?? this.deviceId,
      plan: plan ?? this.plan,
      joined: joined ?? this.joined,
      active: active ?? this.active,
      premiumUntil: clearPremiumUntil ? null : (premiumUntil ?? this.premiumUntil),
    );
  }

  static String formatPremiumRemaining(DateTime? until, {UserPlan plan = UserPlan.free}) {
    if (until == null) {
      return plan == UserPlan.premium ? 'Premium' : 'Bure';
    }
    final diff = until.difference(DateTime.now());
    if (diff.isNegative) return 'Imeisha';
    if (diff.inMinutes < 60) return 'Dakika ${diff.inMinutes}';
    if (diff.inHours < 24) return 'Saa ${diff.inHours}';
    if (diff.inDays < 7) return 'Siku ${diff.inDays}';
    final weeks = diff.inDays ~/ 7;
    final days = diff.inDays % 7;
    if (days == 0) return 'Wiki $weeks';
    return 'Wiki $weeks, siku $days';
  }

  static Duration durationFrom(int amount, PremiumDurationUnit unit) {
    switch (unit) {
      case PremiumDurationUnit.minutes:
        return Duration(minutes: amount);
      case PremiumDurationUnit.hours:
        return Duration(hours: amount);
      case PremiumDurationUnit.days:
        return Duration(days: amount);
      case PremiumDurationUnit.weeks:
        return Duration(days: amount * 7);
    }
  }

  static String unitLabel(PremiumDurationUnit unit, {int amount = 1}) {
    switch (unit) {
      case PremiumDurationUnit.minutes:
        return amount == 1 ? 'Dakika' : 'Dakika';
      case PremiumDurationUnit.hours:
        return amount == 1 ? 'Saa' : 'Masaa';
      case PremiumDurationUnit.days:
        return amount == 1 ? 'Siku' : 'Siku';
      case PremiumDurationUnit.weeks:
        return amount == 1 ? 'Wiki' : 'Wiki';
    }
  }
}

class AdminChannel {
  final String id;
  final String name;
  final String category;
  final String url;
  final ChannelDrm drm;
  final String clearKey;
  final bool premium;
  final int viewers;
  final bool live;
  final bool active;
  final String imageUrl;
  final List<Color> gradient;

  // Legacy VOD metadata (kept on the model / API for older rows).
  // The channel editor no longer collects these — movies use the same
  // fields as tamthilia.
  final String? genre;
  final String? year;
  final String? rating;
  final String? duration;
  final String? resolution;
  final String? language;
  final String? director;
  final String? description;
  final List<String> genres;

  const AdminChannel({
    required this.id,
    required this.name,
    required this.category,
    this.url = '',
    this.drm = ChannelDrm.none,
    this.clearKey = '',
    required this.premium,
    required this.viewers,
    required this.live,
    this.active = true,
    this.imageUrl = '',
    this.gradient = const [Color(0xFF1D4A82), Color(0xFF2C6DB5)],
    this.genre,
    this.year,
    this.rating,
    this.duration,
    this.resolution,
    this.language,
    this.director,
    this.description,
    this.genres = const [],
  });

  factory AdminChannel.fromJson(Map<String, dynamic> json) => AdminChannel(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        category: json['category'] as String? ?? 'football',
        url: json['url'] as String? ?? '',
        drm: ChannelDrm.values.firstWhere(
          (d) => d.name.toUpperCase() == (json['drm'] as String? ?? 'NONE'),
          orElse: () => ChannelDrm.none,
        ),
        clearKey: json['clearKey'] as String? ?? '',
        premium: json['premium'] as bool? ?? true,
        viewers: json['viewers'] as int? ?? 0,
        live: json['live'] as bool? ?? false,
        active: json['active'] as bool? ?? true,
        imageUrl: json['imageUrl'] as String? ?? '',
        gradient: gradientFromJson(json['gradient'] as List<dynamic>? ?? const []),
        genre: json['genre'] as String?,
        year: json['year'] as String?,
        rating: json['rating'] as String?,
        duration: json['duration'] as String?,
        resolution: json['resolution'] as String?,
        language: json['language'] as String?,
        director: json['director'] as String?,
        description: json['description'] as String?,
        genres: (json['genres'] as List<dynamic>? ?? const []).map((e) => e as String).toList(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'category': category,
        'url': url,
        'drm': drm.name.toUpperCase(),
        'clearKey': clearKey,
        'premium': premium,
        'viewers': viewers,
        'live': live,
        'active': active,
        'imageUrl': imageUrl,
        'gradient': gradientToJson(gradient),
        'genre': genre,
        'year': year,
        'rating': rating,
        'duration': duration,
        'resolution': resolution,
        'language': language,
        'director': director,
        'description': description,
        'genres': genres,
      };

  /// Up to two uppercase initials derived from [name], used for the avatar
  /// tile where an editable logo field would otherwise go.
  String get initials {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) return words.first.substring(0, words.first.length.clamp(0, 2)).toUpperCase();
    return (words[0][0] + words[1][0]).toUpperCase();
  }

  AdminChannel copyWith({
    String? name,
    String? category,
    String? url,
    ChannelDrm? drm,
    String? clearKey,
    bool? premium,
    int? viewers,
    bool? live,
    bool? active,
    String? imageUrl,
    List<Color>? gradient,
    String? genre,
    String? year,
    String? rating,
    String? duration,
    String? resolution,
    String? language,
    String? director,
    String? description,
    List<String>? genres,
  }) {
    return AdminChannel(
      id: id,
      name: name ?? this.name,
      category: category ?? this.category,
      url: url ?? this.url,
      drm: drm ?? this.drm,
      clearKey: clearKey ?? this.clearKey,
      premium: premium ?? this.premium,
      viewers: viewers ?? this.viewers,
      live: live ?? this.live,
      active: active ?? this.active,
      imageUrl: imageUrl ?? this.imageUrl,
      gradient: gradient ?? this.gradient,
      genre: genre ?? this.genre,
      year: year ?? this.year,
      rating: rating ?? this.rating,
      duration: duration ?? this.duration,
      resolution: resolution ?? this.resolution,
      language: language ?? this.language,
      director: director ?? this.director,
      description: description ?? this.description,
      genres: genres ?? this.genres,
    );
  }
}

/// A schedule entry ("kipindi"). If [team1] and [team2] are both set it's a
/// match ([isMatch]) and renders as team-vs-team; otherwise it's a plain
/// programme/movie shown by [title]. [dateTime] is always Tanzania (EAT)
/// wall-clock time — the app only ever targets that one timezone.
class AdminScheduleItem {
  final String id;
  final DateTime dateTime;
  final String title;
  final String subtitle;
  final String channel;
  final String team1;
  final String team2;
  final IconData icon;
  final bool live;
  final bool active;
  final List<Color> gradient;

  const AdminScheduleItem({
    required this.id,
    required this.dateTime,
    required this.title,
    this.subtitle = '',
    this.channel = '',
    this.team1 = '',
    this.team2 = '',
    required this.icon,
    this.live = false,
    this.active = true,
    this.gradient = const [Color(0xFF1D4A82), Color(0xFF2C6DB5)],
  });

  bool get isMatch => team1.isNotEmpty && team2.isNotEmpty;

  factory AdminScheduleItem.fromJson(Map<String, dynamic> json) => AdminScheduleItem(
        id: json['id'] as String,
        dateTime: DateTime.parse(json['dateTime'] as String),
        title: json['title'] as String? ?? '',
        subtitle: json['subtitle'] as String? ?? '',
        channel: json['channel'] as String? ?? '',
        team1: json['team1'] as String? ?? '',
        team2: json['team2'] as String? ?? '',
        icon: iconFromKey(json['icon'] as String?),
        live: json['live'] as bool? ?? false,
        active: json['active'] as bool? ?? true,
        gradient: gradientFromJson(json['gradient'] as List<dynamic>? ?? const []),
      );

  Map<String, dynamic> toJson() => {
        'dateTime': tzIsoString(dateTime),
        'title': title,
        'subtitle': subtitle,
        'channel': channel,
        'team1': team1,
        'team2': team2,
        'icon': keyFromIcon(icon),
        'live': live,
        'active': active,
        'gradient': gradientToJson(gradient),
      };

  AdminScheduleItem copyWith({
    DateTime? dateTime,
    String? title,
    String? subtitle,
    String? channel,
    String? team1,
    String? team2,
    IconData? icon,
    bool? live,
    bool? active,
    List<Color>? gradient,
  }) {
    return AdminScheduleItem(
      id: id,
      dateTime: dateTime ?? this.dateTime,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      channel: channel ?? this.channel,
      team1: team1 ?? this.team1,
      team2: team2 ?? this.team2,
      icon: icon ?? this.icon,
      live: live ?? this.live,
      active: active ?? this.active,
      gradient: gradient ?? this.gradient,
    );
  }

  /// Swahili day-period bucket for the leading time tile (asubuhi/mchana/…).
  static String periodLabel(DateTime dt) {
    final h = dt.hour;
    if (h >= 5 && h < 12) return 'asubuhi';
    if (h >= 12 && h < 16) return 'mchana';
    if (h >= 16 && h < 19) return 'jioni';
    return 'usiku';
  }

  static String timeLabel(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  static String dateLabel(DateTime dt) => '${dt.day} ${_months[dt.month - 1]}';
}

class AdminCarouselSlide {
  final String id;
  final String title;
  final String imageUrl;
  final int order;
  final bool active;
  final List<Color> gradient;

  const AdminCarouselSlide({
    required this.id,
    required this.title,
    this.imageUrl = '',
    required this.order,
    this.active = true,
    this.gradient = const [Color(0xFF0F2748), Color(0xFF19B26B)],
  });

  factory AdminCarouselSlide.fromJson(Map<String, dynamic> json) => AdminCarouselSlide(
        id: json['id'] as String,
        title: json['title'] as String? ?? '',
        imageUrl: json['imageUrl'] as String? ?? '',
        order: json['order'] as int? ?? 0,
        active: json['active'] as bool? ?? true,
        gradient: gradientFromJson(json['gradient'] as List<dynamic>? ?? const []),
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'imageUrl': imageUrl,
        'active': active,
        'gradient': gradientToJson(gradient),
      };

  AdminCarouselSlide copyWith({
    String? title,
    String? imageUrl,
    bool? active,
    int? order,
    List<Color>? gradient,
  }) {
    return AdminCarouselSlide(
      id: id,
      title: title ?? this.title,
      imageUrl: imageUrl ?? this.imageUrl,
      order: order ?? this.order,
      active: active ?? this.active,
      gradient: gradient ?? this.gradient,
    );
  }
}

class SubscriptionRecord {
  final String id;
  final String user;
  final String packageName;
  final String amount;
  final String date;
  final bool success;
  /// Original timestamp from the API (UTC). Used to bucket daily revenue in EAT.
  final DateTime? createdAt;

  const SubscriptionRecord({
    required this.id,
    required this.user,
    required this.packageName,
    required this.amount,
    required this.date,
    required this.success,
    this.createdAt,
  });

  factory SubscriptionRecord.fromJson(Map<String, dynamic> json) {
    final createdAt = json['date'] != null ? DateTime.tryParse(json['date'] as String) : null;
    return SubscriptionRecord(
      id: json['id'] as String,
      user: json['user'] as String? ?? '',
      packageName: json['packageName'] as String? ?? '',
      amount: json['amount'] as String? ?? '',
      date: createdAt != null ? DateFormat('MMM d, yyyy').format(createdAt.toLocal()) : '',
      success: json['success'] as bool? ?? true,
      createdAt: createdAt,
    );
  }
}

/// A broadcast push notification the admin sent, with delivery counts.
class NotificationLog {
  final String id;
  final String title;
  final String body;
  final int successCount;
  final int failureCount;
  final DateTime createdAt;

  const NotificationLog({
    required this.id,
    required this.title,
    required this.body,
    required this.successCount,
    required this.failureCount,
    required this.createdAt,
  });

  factory NotificationLog.fromJson(Map<String, dynamic> json) => NotificationLog(
        id: json['id'] as String,
        title: json['title'] as String? ?? '',
        body: json['body'] as String? ?? '',
        successCount: json['successCount'] as int? ?? 0,
        failureCount: json['failureCount'] as int? ?? 0,
        createdAt: DateTime.parse(json['createdAt'] as String),
      );
}

enum ReminderKind { expired, expiring }

/// One user whose subscription has ended, or ends within 3 days.
class ReminderItem {
  final String id;
  final String deviceId;
  final String name;
  final String phone;
  final ReminderKind kind;
  final DateTime premiumUntil;
  final int? daysLeft;
  final int? daysAgo;
  /// False when the install has no push token (notifications off, or Windows).
  final bool reachable;
  final DateTime? lastReminderAt;
  final bool remindedThisCycle;

  const ReminderItem({
    required this.id,
    required this.deviceId,
    required this.name,
    required this.phone,
    required this.kind,
    required this.premiumUntil,
    this.daysLeft,
    this.daysAgo,
    required this.reachable,
    this.lastReminderAt,
    required this.remindedThisCycle,
  });

  String get displayName => name.trim().isEmpty ? deviceId : name.trim();

  factory ReminderItem.fromJson(Map<String, dynamic> json) => ReminderItem(
        id: json['id'] as String,
        deviceId: json['deviceId'] as String? ?? '',
        name: json['name'] as String? ?? '',
        phone: json['phone'] as String? ?? '',
        kind: json['kind'] == 'expired' ? ReminderKind.expired : ReminderKind.expiring,
        premiumUntil: DateTime.parse(json['premiumUntil'] as String),
        daysLeft: json['daysLeft'] as int?,
        daysAgo: json['daysAgo'] as int?,
        reachable: json['reachable'] as bool? ?? false,
        lastReminderAt:
            json['lastReminderAt'] != null ? DateTime.tryParse(json['lastReminderAt'] as String) : null,
        remindedThisCycle: json['remindedThisCycle'] as bool? ?? false,
      );
}

class ReminderCounts {
  final int total;
  final int reachable;
  final int reminded;

  const ReminderCounts({this.total = 0, this.reachable = 0, this.reminded = 0});

  factory ReminderCounts.fromJson(Map<String, dynamic>? json) => ReminderCounts(
        total: json?['total'] as int? ?? 0,
        reachable: json?['reachable'] as int? ?? 0,
        reminded: json?['reminded'] as int? ?? 0,
      );
}

class ReminderMessage {
  final String title;
  final String body;

  const ReminderMessage({required this.title, required this.body});

  factory ReminderMessage.fromJson(Map<String, dynamic>? json) => ReminderMessage(
        title: json?['title'] as String? ?? '',
        body: json?['body'] as String? ?? '',
      );
}

/// Everything the Vikumbusho screen shows, loaded in one request.
class ReminderOverview {
  final bool auto;
  final ReminderCounts expired;
  final ReminderCounts expiring;
  final ReminderMessage expiredMessage;
  final ReminderMessage expiringMessage;
  final List<ReminderItem> items;

  const ReminderOverview({
    this.auto = false,
    this.expired = const ReminderCounts(),
    this.expiring = const ReminderCounts(),
    this.expiredMessage = const ReminderMessage(title: '', body: ''),
    this.expiringMessage = const ReminderMessage(title: '', body: ''),
    this.items = const [],
  });

  factory ReminderOverview.fromJson(Map<String, dynamic> json) {
    final counts = json['counts'] as Map<String, dynamic>? ?? const {};
    final messages = json['messages'] as Map<String, dynamic>? ?? const {};
    return ReminderOverview(
      auto: json['auto'] as bool? ?? false,
      expired: ReminderCounts.fromJson(counts['expired'] as Map<String, dynamic>?),
      expiring: ReminderCounts.fromJson(counts['expiring'] as Map<String, dynamic>?),
      expiredMessage: ReminderMessage.fromJson(messages['expired'] as Map<String, dynamic>?),
      expiringMessage: ReminderMessage.fromJson(messages['expiring'] as Map<String, dynamic>?),
      items: (json['items'] as List<dynamic>? ?? const [])
          .map((e) => ReminderItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  ReminderCounts countsFor(ReminderKind kind) => kind == ReminderKind.expired ? expired : expiring;

  ReminderMessage messageFor(ReminderKind kind) =>
      kind == ReminderKind.expired ? expiredMessage : expiringMessage;

  ReminderOverview copyWith({bool? auto}) => ReminderOverview(
        auto: auto ?? this.auto,
        expired: expired,
        expiring: expiring,
        expiredMessage: expiredMessage,
        expiringMessage: expiringMessage,
        items: items,
      );
}

/// Outcome of one "send reminders" request.
class ReminderSendResult {
  final int attempted;
  final int successCount;
  final int failureCount;
  final int noToken;
  final int cooldown;

  const ReminderSendResult({
    required this.attempted,
    required this.successCount,
    required this.failureCount,
    required this.noToken,
    required this.cooldown,
  });

  factory ReminderSendResult.fromJson(Map<String, dynamic> json) {
    final skipped = json['skipped'] as Map<String, dynamic>? ?? const {};
    return ReminderSendResult(
      attempted: json['attempted'] as int? ?? 0,
      successCount: json['successCount'] as int? ?? 0,
      failureCount: json['failureCount'] as int? ?? 0,
      noToken: skipped['noToken'] as int? ?? 0,
      cooldown: skipped['cooldown'] as int? ?? 0,
    );
  }

  String get summary {
    if (attempted == 0) {
      if (cooldown > 0) return 'Wote walikumbushwa ndani ya saa 20 zilizopita.';
      if (noToken > 0) return 'Hakuna aliyepatikana kupokea arifa ($noToken hawana arifa).';
      return 'Hakuna wa kutumia kikumbusho kwa sasa.';
    }
    final parts = <String>['$successCount wamepokea'];
    if (failureCount > 0) parts.add('$failureCount wameshindwa');
    if (cooldown > 0) parts.add('$cooldown walikumbushwa hivi karibuni');
    if (noToken > 0) parts.add('$noToken hawana arifa');
    return parts.join(' • ');
  }
}

class ActivityItem {
  final String title;
  final String subtitle;
  final String time;
  final Color color;

  const ActivityItem({
    required this.title,
    required this.subtitle,
    required this.time,
    required this.color,
  });
}

class TopContentItem {
  final String title;
  final String subtitle;
  final String views;
  final double growthPct;
  final IconData icon;
  final List<Color> gradient;

  const TopContentItem({
    required this.title,
    required this.subtitle,
    required this.views,
    required this.growthPct,
    required this.icon,
    required this.gradient,
  });
}

class AdminNavItem {
  final String id;
  final String label;
  final IconData icon;

  const AdminNavItem(this.id, this.label, this.icon);
}

class PricingPlan {
  final String id;
  final String name;
  final String price;
  final int days;
  final String note;
  final bool popular;
  final bool active;
  final int subscribers;

  const PricingPlan({
    required this.id,
    required this.name,
    required this.price,
    required this.days,
    required this.note,
    this.popular = false,
    this.active = true,
    this.subscribers = 0,
  });

  String get priceLabel => 'TSh $price';

  factory PricingPlan.fromJson(Map<String, dynamic> json) => PricingPlan(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        price: json['price'] as String? ?? '0',
        days: json['days'] as int? ?? 7,
        note: json['note'] as String? ?? '',
        popular: json['popular'] as bool? ?? false,
        active: json['active'] as bool? ?? true,
        subscribers: json['subscribers'] as int? ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'price': price,
        'days': days,
        'note': note,
        'popular': popular,
        'active': active,
      };

  PricingPlan copyWith({
    String? name,
    String? price,
    int? days,
    String? note,
    bool? popular,
    bool? active,
    int? subscribers,
  }) {
    return PricingPlan(
      id: id,
      name: name ?? this.name,
      price: price ?? this.price,
      days: days ?? this.days,
      note: note ?? this.note,
      popular: popular ?? this.popular,
      active: active ?? this.active,
      subscribers: subscribers ?? this.subscribers,
    );
  }
}

/// Admin-created limited-slot free-access offer (e.g. 400 free slots).
class AdminOffer {
  final String id;
  final String title;
  final String description;
  final int totalSlots;
  final int claimedCount;
  final int durationAmount;
  final String durationUnit; // minutes | hours | days | weeks
  final String durationLabel;
  final DateTime expiresAt;
  final bool active;
  final DateTime? createdAt;

  const AdminOffer({
    required this.id,
    required this.title,
    this.description = '',
    required this.totalSlots,
    this.claimedCount = 0,
    this.durationAmount = 24,
    this.durationUnit = 'hours',
    this.durationLabel = 'Saa 24',
    required this.expiresAt,
    this.active = true,
    this.createdAt,
  });

  int get remainingSlots => (totalSlots - claimedCount).clamp(0, totalSlots);
  bool get isExpired => !expiresAt.isAfter(DateTime.now());
  bool get isSoldOut => remainingSlots <= 0;
  bool get isLive => active && !isExpired && !isSoldOut;
  double get claimProgress =>
      totalSlots <= 0 ? 1.0 : (claimedCount / totalSlots).clamp(0.0, 1.0);

  String get displayDuration {
    if (durationLabel.trim().isNotEmpty) return durationLabel;
    const labels = {
      'minutes': 'Dakika',
      'hours': 'Saa',
      'days': 'Siku',
      'weeks': 'Wiki',
    };
    return '${labels[durationUnit] ?? 'Saa'} $durationAmount';
  }

  factory AdminOffer.fromJson(Map<String, dynamic> json) => AdminOffer(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? '',
        description: json['description'] as String? ?? '',
        totalSlots: (json['totalSlots'] as num?)?.toInt() ?? 0,
        claimedCount: (json['claimedCount'] as num?)?.toInt() ?? 0,
        durationAmount: (json['durationAmount'] as num?)?.toInt() ?? 24,
        durationUnit: json['durationUnit'] as String? ?? 'hours',
        durationLabel: json['durationLabel'] as String? ?? '',
        expiresAt: DateTime.tryParse(json['expiresAt'] as String? ?? '') ??
            DateTime.now().add(const Duration(hours: 24)),
        active: json['active'] as bool? ?? true,
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt'] as String)
            : null,
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'description': description,
        'totalSlots': totalSlots,
        'durationAmount': durationAmount,
        'durationUnit': durationUnit,
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'active': active,
      };

  AdminOffer copyWith({
    String? title,
    String? description,
    int? totalSlots,
    int? claimedCount,
    int? durationAmount,
    String? durationUnit,
    String? durationLabel,
    DateTime? expiresAt,
    bool? active,
  }) {
    return AdminOffer(
      id: id,
      title: title ?? this.title,
      description: description ?? this.description,
      totalSlots: totalSlots ?? this.totalSlots,
      claimedCount: claimedCount ?? this.claimedCount,
      durationAmount: durationAmount ?? this.durationAmount,
      durationUnit: durationUnit ?? this.durationUnit,
      durationLabel: durationLabel ?? this.durationLabel,
      expiresAt: expiresAt ?? this.expiresAt,
      active: active ?? this.active,
      createdAt: createdAt,
    );
  }
}
