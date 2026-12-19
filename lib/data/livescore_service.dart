import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/livescore_models.dart';
import '../security/secure_http.dart';

class _CacheEntry<T> {
  final T value;
  final DateTime expiresAt;
  const _CacheEntry(this.value, this.expiresAt);
}

/// Live football data service powered by ESPN's public soccer endpoints.
///
/// Provides live matches, scores, official club crests (real team icons),
/// league standings tables, and full match events / stats / lineups.
class LivescoreService {
  LivescoreService._();
  static final LivescoreService instance = LivescoreService._();

  static const _siteBase = 'https://site.api.espn.com/apis/site/v2/sports/soccer';
  static const _webBase = 'https://site.web.api.espn.com/apis/v2/sports/soccer';

  static const _headers = {
    'Accept': 'application/json',
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0 Mobile Safari/537.36',
  };

  final Map<String, _CacheEntry<List<FootballMatch>>> _matchesCache = {};
  final Map<String, _CacheEntry<LeagueStandings>> _standingsCache = {};

  static String formatEspnDate(DateTime eatDay) {
    final y = eatDay.year.toString().padLeft(4, '0');
    final m = eatDay.month.toString().padLeft(2, '0');
    final d = eatDay.day.toString().padLeft(2, '0');
    return '$y$m$d';
  }

  /// Fetches matches for [leagueSlug] ('all' or a specific league like 'eng.1')
  /// on [eatDay] (Tanzania UTC+3 calendar date).
  Future<List<FootballMatch>> fetchMatches({
    required String leagueSlug,
    required DateTime eatDay,
    bool forceRefresh = false,
  }) async {
    final dateStr = formatEspnDate(eatDay);
    final cacheKey = '$leagueSlug|$dateStr';
    if (!forceRefresh) {
      final cached = _matchesCache[cacheKey];
      if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
        return cached.value;
      }
    }

    List<FootballMatch> matches;
    if (leagueSlug == 'all') {
      matches = await _fetchAllLeaguesScoreboard(dateStr);
    } else {
      matches = await _fetchLeagueScoreboard(leagueSlug, dateStr);
    }

    // Sort: LIVE first, then league priority, then kickoff time.
    matches.sort((a, b) {
      final liveCmp = (b.isLive ? 1 : 0).compareTo(a.isLive ? 1 : 0);
      if (liveCmp != 0) return liveCmp;
      final pA = _leaguePriority(a.leagueSlug);
      final pB = _leaguePriority(b.leagueSlug);
      if (pA != pB) return pA.compareTo(pB);
      return a.kickoffUtc.compareTo(b.kickoffUtc);
    });

    final ttl = matches.any((m) => m.isLive)
        ? const Duration(seconds: 22)
        : const Duration(seconds: 75);
    _matchesCache[cacheKey] = _CacheEntry(matches, DateTime.now().add(ttl));
    return matches;
  }

  Future<List<FootballMatch>> _fetchAllLeaguesScoreboard(String dateStr) async {
    final futures = <Future<List<FootballMatch>>>[
      ...kFeaturedScoreboardSlugs.map((slug) => _fetchLeagueScoreboard(slug, dateStr)),
      _fetchLeagueScoreboard('all', dateStr),
    ];
    final results = await Future.wait(futures);
    final seen = <String>{};
    final combined = <FootballMatch>[];
    for (final batch in results) {
      for (final match in batch) {
        if (seen.add(match.id)) {
          combined.add(match);
        }
      }
    }
    return combined;
  }

  Future<List<FootballMatch>> _fetchLeagueScoreboard(String slug, String dateStr) async {
    try {
      final uri = Uri.parse('$_siteBase/$slug/scoreboard?dates=$dateStr');
      final res = await secureHttpClient()
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode < 200 || res.statusCode >= 300) return const [];
      final json = jsonDecode(res.body);
      if (json is! Map<String, dynamic>) return const [];

      final meta = _metaForSlug(slug);
      final leaguesArr = json['leagues'] as List<dynamic>? ?? const [];
      final firstLeague = leaguesArr.isNotEmpty && leaguesArr.first is Map<String, dynamic>
          ? leaguesArr.first as Map<String, dynamic>
          : null;

      final defaultLeagueName =
          meta?.name ?? (firstLeague?['name'] as String?) ?? _prettySlug(slug);
      final defaultLeagueLogo = _extractLogoFromList(firstLeague?['logos']) ??
          meta?.logoUrl ??
          '';

      final events = json['events'] as List<dynamic>? ?? const [];
      final out = <FootballMatch>[];
      for (final raw in events) {
        if (raw is! Map<String, dynamic>) continue;
        final parsed = _parseMatchEvent(
          raw,
          fallbackSlug: slug,
          fallbackLeagueName: defaultLeagueName,
          fallbackLeagueLogo: defaultLeagueLogo,
        );
        if (parsed != null) out.add(parsed);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Fetches the standings table for [leagueSlug] (e.g. 'eng.1').
  Future<LeagueStandings> fetchStandings(
    String leagueSlug, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final cached = _standingsCache[leagueSlug];
      if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
        return cached.value;
      }
    }

    final meta = _metaForSlug(leagueSlug);
    final uri = Uri.parse('$_webBase/$leagueSlug/standings');
    final res = await secureHttpClient()
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 10));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Imeshindwa kupata msimamo (${res.statusCode})');
    }

    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final leagueName = meta?.name ?? (json['name'] as String? ?? _prettySlug(leagueSlug));
    final leagueLogo = meta?.logoUrl ?? '';

    final children = json['children'] as List<dynamic>? ?? const [];
    final groups = <StandingsGroup>[];

    for (final child in children) {
      if (child is! Map<String, dynamic>) continue;
      final groupName = (child['name'] as String? ?? leagueName).trim();
      final standings = child['standings'] as Map<String, dynamic>?;
      final entries = standings?['entries'] as List<dynamic>? ?? const [];
      final rows = <StandingsRow>[];

      for (var i = 0; i < entries.length; i++) {
        final e = entries[i];
        if (e is! Map<String, dynamic>) continue;
        final team = e['team'] as Map<String, dynamic>? ?? const {};
        final statsList = e['stats'] as List<dynamic>? ?? const [];
        final statsMap = <String, dynamic>{};
        for (final s in statsList) {
          if (s is Map<String, dynamic> && s['name'] is String) {
            statsMap[s['name'] as String] = s;
          }
        }

        int statInt(String name, [int fallback = 0]) {
          final obj = statsMap[name] as Map<String, dynamic>?;
          if (obj == null) return fallback;
          final val = obj['value'];
          if (val is num) return val.round();
          return int.tryParse('${obj['displayValue'] ?? ''}') ?? fallback;
        }

        final note = e['note'] as Map<String, dynamic>?;
        final noteDesc = (note?['description'] as String? ?? '').trim();
        final noteColor = _parseHexColor(note?['color'] as String?);

        final teamId = '${team['id'] ?? ''}';
        final logo = _extractLogoFromList(team['logos']) ??
            (team['logo'] as String? ?? '');
        final displayName = (team['displayName'] as String? ??
                team['name'] as String? ??
                'Team')
            .trim();
        final shortName = (team['shortDisplayName'] as String? ?? displayName).trim();

        rows.add(
          StandingsRow(
            rank: statInt('rank', i + 1),
            teamId: teamId,
            teamName: displayName,
            shortName: shortName,
            teamLogo: logo,
            played: statInt('gamesPlayed'),
            wins: statInt('wins'),
            draws: statInt('ties'),
            losses: statInt('losses'),
            goalsFor: statInt('pointsFor'),
            goalsAgainst: statInt('pointsAgainst'),
            goalDiff: statInt('pointDifferential'),
            points: statInt('points'),
            noteDescription: noteDesc,
            noteColor: noteColor,
          ),
        );
      }

      rows.sort((a, b) => a.rank.compareTo(b.rank));
      if (rows.isNotEmpty) {
        groups.add(StandingsGroup(name: groupName, rows: rows));
      }
    }

    final result = LeagueStandings(
      leagueSlug: leagueSlug,
      leagueName: leagueName,
      leagueLogo: leagueLogo,
      groups: groups,
    );
    _standingsCache[leagueSlug] = _CacheEntry(
      result,
      DateTime.now().add(const Duration(minutes: 4)),
    );
    return result;
  }

  /// Fetches full live match events, team stats, and lineups for [match].
  Future<MatchDetailData> fetchMatchDetail(FootballMatch match) async {
    final slug = match.leagueSlug.isEmpty ? 'all' : match.leagueSlug;
    final uri = Uri.parse('$_siteBase/$slug/summary?event=${match.id}');
    final res = await secureHttpClient()
        .get(uri, headers: _headers)
        .timeout(const Duration(seconds: 10));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return MatchDetailData(
        match: match,
        events: match.keyEvents,
        stats: const [],
      );
    }

    final json = jsonDecode(res.body) as Map<String, dynamic>;

    // Refresh header score/status if present.
    final updatedMatch = _mergeHeaderIntoMatch(match, json['header'] as Map<String, dynamic>?);

    // 1. Parse keyEvents (timeline).
    final rawKeyEvents = json['keyEvents'] as List<dynamic>? ?? const [];
    final events = <LiveMatchEvent>[];
    for (final item in rawKeyEvents) {
      if (item is! Map<String, dynamic>) continue;
      final parsed = _parseSummaryKeyEvent(item, updatedMatch.home.id);
      if (parsed != null) events.add(parsed);
    }

    // Fall back to scoreboard keyEvents if summary keyEvents is empty.
    final finalEvents = events.isNotEmpty ? events : updatedMatch.keyEvents;

    // 2. Parse team boxscore stats.
    final stats = _parseBoxscoreStats(
      json['boxscore'] as Map<String, dynamic>?,
      updatedMatch.home.id,
      updatedMatch.away.id,
    );

    // 3. Parse rosters / lineups.
    TeamLineup? homeLineup;
    TeamLineup? awayLineup;
    final rosters = json['rosters'] as List<dynamic>? ?? const [];
    for (final r in rosters) {
      if (r is! Map<String, dynamic>) continue;
      final lineup = _parseTeamLineup(r);
      if (lineup == null) continue;
      if (lineup.teamId == updatedMatch.home.id ||
          (r['homeAway'] as String? ?? '') == 'home') {
        homeLineup = lineup;
      } else {
        awayLineup = lineup;
      }
    }

    return MatchDetailData(
      match: updatedMatch,
      events: finalEvents,
      stats: stats,
      homeLineup: homeLineup,
      awayLineup: awayLineup,
    );
  }

  // ---- Parsing helpers ----

  FootballMatch? _parseMatchEvent(
    Map<String, dynamic> raw, {
    required String fallbackSlug,
    required String fallbackLeagueName,
    required String fallbackLeagueLogo,
  }) {
    final id = '${raw['id'] ?? ''}';
    if (id.isEmpty) return null;
    final comps = raw['competitions'] as List<dynamic>? ?? const [];
    if (comps.isEmpty || comps.first is! Map<String, dynamic>) return null;
    final comp = comps.first as Map<String, dynamic>;

    final competitors = comp['competitors'] as List<dynamic>? ?? const [];
    if (competitors.length < 2) return null;

    Map<String, dynamic>? homeRaw;
    Map<String, dynamic>? awayRaw;
    for (final c in competitors) {
      if (c is! Map<String, dynamic>) continue;
      if (c['homeAway'] == 'home') {
        homeRaw = c;
      } else if (c['homeAway'] == 'away') {
        awayRaw = c;
      }
    }
    homeRaw ??= competitors[0] as Map<String, dynamic>;
    awayRaw ??= competitors[1] as Map<String, dynamic>;

    final home = _parseTeam(homeRaw);
    final away = _parseTeam(awayRaw);

    final statusObj =
        (comp['status'] ?? raw['status']) as Map<String, dynamic>? ?? const {};
    final statusType = statusObj['type'] as Map<String, dynamic>? ?? const {};
    final stateStr = (statusType['state'] as String? ?? 'pre').toLowerCase();
    final completed = statusType['completed'] == true || stateStr == 'post';
    final state = stateStr == 'in'
        ? MatchState.live
        : (completed ? MatchState.finished : MatchState.scheduled);

    final kickoff = DateTime.tryParse('${comp['date'] ?? raw['date'] ?? ''}') ??
        DateTime.now().toUtc();

    final displayClock = (statusObj['displayClock'] as String? ?? '').trim();
    final shortDetail = (statusType['shortDetail'] as String? ?? '').trim();
    final description = (statusType['description'] as String? ?? '').trim();

    String statusShort;
    if (state == MatchState.live) {
      if (shortDetail.toUpperCase() == 'HT' ||
          description.toLowerCase().contains('halftime')) {
        statusShort = 'HT';
      } else if (displayClock.isNotEmpty) {
        statusShort = displayClock;
      } else {
        statusShort = shortDetail.isNotEmpty ? shortDetail : 'LIVE';
      }
    } else if (state == MatchState.finished) {
      statusShort = shortDetail.isNotEmpty && shortDetail.length <= 8
          ? shortDetail
          : 'FT';
    } else {
      final eat = kickoff.toUtc().add(const Duration(hours: 3));
      statusShort =
          '${eat.hour.toString().padLeft(2, '0')}:${eat.minute.toString().padLeft(2, '0')}';
    }

    // Resolve league name/logo for 'all' events using season slug if needed.
    var leagueSlug = fallbackSlug;
    var leagueName = fallbackLeagueName;
    var leagueLogo = fallbackLeagueLogo;
    if (fallbackSlug == 'all') {
      final seasonSlug = (raw['season'] as Map<String, dynamic>?)?['slug'] as String? ?? '';
      if (seasonSlug.isNotEmpty) {
        leagueName = _prettySeasonSlug(seasonSlug);
      } else {
        leagueName = 'Mechi za Kimataifa';
      }
      leagueSlug = 'all';
      leagueLogo = '';
    }

    final venueObj = comp['venue'] as Map<String, dynamic>?;
    final venue = (venueObj?['fullName'] as String? ?? '').trim();

    // Parse inline scoreboard details (goals, yellow/red cards).
    final rawDetails = comp['details'] as List<dynamic>? ?? const [];
    final keyEvents = <LiveMatchEvent>[];
    for (final d in rawDetails) {
      if (d is! Map<String, dynamic>) continue;
      final ev = _parseScoreboardDetail(d, home.id);
      if (ev != null) keyEvents.add(ev);
    }

    return FootballMatch(
      id: id,
      leagueSlug: leagueSlug,
      leagueName: leagueName,
      leagueLogo: leagueLogo,
      kickoffUtc: kickoff,
      state: state,
      statusShort: statusShort,
      statusDetail: description.isNotEmpty ? description : shortDetail,
      home: home,
      away: away,
      venue: venue,
      keyEvents: keyEvents,
    );
  }

  MatchTeam _parseTeam(Map<String, dynamic> c) {
    final team = c['team'] as Map<String, dynamic>? ?? const {};
    final id = '${team['id'] ?? ''}';
    final name = (team['displayName'] as String? ??
            team['name'] as String? ??
            'Team')
        .trim();
    final shortName =
        (team['shortDisplayName'] as String? ?? name).trim();
    final abbr = (team['abbreviation'] as String? ?? '').trim();
    final logo = (team['logo'] as String? ?? '').trim().isNotEmpty
        ? (team['logo'] as String).trim()
        : (_extractLogoFromList(team['logos']) ?? '');
    final rawScore = c['score'];
    final score = rawScore == null ? '' : '$rawScore'.trim();
    final form = (c['form'] as String? ?? '').trim();
    final winner = c['winner'] == true;
    return MatchTeam(
      id: id,
      name: name,
      shortName: shortName,
      abbreviation: abbr,
      logoUrl: logo,
      score: score,
      form: form,
      winner: winner,
    );
  }

  LiveMatchEvent? _parseScoreboardDetail(Map<String, dynamic> d, String homeId) {
    final typeObj = d['type'] as Map<String, dynamic>? ?? const {};
    final typeText = (typeObj['text'] as String? ?? '').trim();
    final clock = (d['clock'] as Map<String, dynamic>?)?['displayValue'] as String? ?? '';
    final teamId = '${(d['team'] as Map<String, dynamic>?)?['id'] ?? ''}';
    final scoring = d['scoringPlay'] == true;
    final ownGoal = d['ownGoal'] == true;
    final penalty = d['penaltyKick'] == true;
    final redCard = d['redCard'] == true;
    final yellowCard = d['yellowCard'] == true;

    MatchEventKind kind;
    if (ownGoal) {
      kind = MatchEventKind.ownGoal;
    } else if (scoring && penalty) {
      kind = MatchEventKind.penaltyGoal;
    } else if (scoring) {
      kind = MatchEventKind.goal;
    } else if (redCard) {
      kind = MatchEventKind.redCard;
    } else if (yellowCard) {
      kind = MatchEventKind.yellowCard;
    } else {
      return null;
    }

    final athletes = d['athletesInvolved'] as List<dynamic>? ?? const [];
    final player = athletes.isNotEmpty && athletes.first is Map<String, dynamic>
        ? ((athletes.first as Map<String, dynamic>)['displayName'] as String? ?? '').trim()
        : '';
    final secondary = athletes.length > 1 && athletes[1] is Map<String, dynamic>
        ? ((athletes[1] as Map<String, dynamic>)['displayName'] as String? ?? '').trim()
        : '';

    return LiveMatchEvent(
      minute: clock,
      kind: kind,
      typeLabel: typeText,
      playerName: player,
      secondaryPlayer: secondary,
      text: typeText,
      teamId: teamId,
      isHome: teamId == homeId,
    );
  }

  LiveMatchEvent? _parseSummaryKeyEvent(Map<String, dynamic> e, String homeId) {
    final typeObj = e['type'] as Map<String, dynamic>? ?? const {};
    final typeText = (typeObj['text'] as String? ?? '').trim();
    final lowerType = typeText.toLowerCase();
    final clock = ((e['clock'] as Map<String, dynamic>?)?['displayValue'] as String? ?? '').trim();
    final teamId = '${(e['team'] as Map<String, dynamic>?)?['id'] ?? ''}';
    final text = ((e['shortText'] as String?) ?? (e['text'] as String?) ?? '').trim();

    // Filter out noisy injury delay pairs.
    if (lowerType.contains('delay')) return null;

    final scoring = e['scoringPlay'] == true || lowerType.contains('goal');
    final ownGoal = e['ownGoal'] == true || lowerType.contains('own goal');
    final penalty = lowerType.contains('penalty') && scoring;
    final redCard = e['redCard'] == true || lowerType.contains('red card');
    final yellowCard = e['yellowCard'] == true || lowerType.contains('yellow card');
    final isSub = lowerType.contains('sub');
    final isWhistle = lowerType.contains('kickoff') ||
        lowerType.contains('halftime') ||
        lowerType.contains('2nd half') ||
        lowerType.contains('end regular') ||
        lowerType.contains('full time');

    MatchEventKind kind;
    if (ownGoal) {
      kind = MatchEventKind.ownGoal;
    } else if (penalty) {
      kind = MatchEventKind.penaltyGoal;
    } else if (scoring) {
      kind = MatchEventKind.goal;
    } else if (redCard) {
      kind = MatchEventKind.redCard;
    } else if (yellowCard) {
      kind = MatchEventKind.yellowCard;
    } else if (isSub) {
      kind = MatchEventKind.substitution;
    } else if (isWhistle) {
      kind = MatchEventKind.whistle;
    } else {
      return null;
    }

    final participants = e['participants'] as List<dynamic>? ?? const [];
    String athleteAt(int idx) {
      if (idx >= participants.length) return '';
      final p = participants[idx];
      if (p is! Map<String, dynamic>) return '';
      final a = p['athlete'] as Map<String, dynamic>?;
      return (a?['displayName'] as String? ?? '').trim();
    }

    final player = athleteAt(0);
    final secondary = athleteAt(1);

    return LiveMatchEvent(
      minute: clock,
      kind: kind,
      typeLabel: typeText,
      playerName: player,
      secondaryPlayer: secondary,
      text: text,
      teamId: teamId,
      isHome: teamId.isEmpty ? true : teamId == homeId,
    );
  }

  FootballMatch _mergeHeaderIntoMatch(
    FootballMatch fallback,
    Map<String, dynamic>? header,
  ) {
    if (header == null) return fallback;
    final comps = header['competitions'] as List<dynamic>? ?? const [];
    if (comps.isEmpty || comps.first is! Map<String, dynamic>) return fallback;
    final comp = comps.first as Map<String, dynamic>;
    final competitors = comp['competitors'] as List<dynamic>? ?? const [];
    if (competitors.length < 2) return fallback;

    Map<String, dynamic>? homeRaw;
    Map<String, dynamic>? awayRaw;
    for (final c in competitors) {
      if (c is! Map<String, dynamic>) continue;
      if (c['homeAway'] == 'home') homeRaw = c;
      if (c['homeAway'] == 'away') awayRaw = c;
    }
    if (homeRaw == null || awayRaw == null) return fallback;

    final statusObj = comp['status'] as Map<String, dynamic>? ?? const {};
    final statusType = statusObj['type'] as Map<String, dynamic>? ?? const {};
    final stateStr = (statusType['state'] as String? ?? '').toLowerCase();
    final state = stateStr == 'in'
        ? MatchState.live
        : ((statusType['completed'] == true || stateStr == 'post')
            ? MatchState.finished
            : fallback.state);
    final displayClock = (statusObj['displayClock'] as String? ?? '').trim();
    final shortDetail = (statusType['shortDetail'] as String? ?? '').trim();
    final desc = (statusType['description'] as String? ?? '').trim();

    String statusShort = fallback.statusShort;
    if (state == MatchState.live) {
      statusShort = desc.toLowerCase().contains('halftime')
          ? 'HT'
          : (displayClock.isNotEmpty ? displayClock : fallback.statusShort);
    } else if (state == MatchState.finished) {
      statusShort = shortDetail.isNotEmpty && shortDetail.length <= 8
          ? shortDetail
          : 'FT';
    }

    return FootballMatch(
      id: fallback.id,
      leagueSlug: fallback.leagueSlug,
      leagueName: fallback.leagueName,
      leagueLogo: fallback.leagueLogo,
      kickoffUtc: fallback.kickoffUtc,
      state: state,
      statusShort: statusShort,
      statusDetail: desc.isNotEmpty ? desc : fallback.statusDetail,
      home: _parseTeam(homeRaw),
      away: _parseTeam(awayRaw),
      venue: fallback.venue,
      keyEvents: fallback.keyEvents,
    );
  }

  List<MatchStatPair> _parseBoxscoreStats(
    Map<String, dynamic>? boxscore,
    String homeId,
    String awayId,
  ) {
    if (boxscore == null) return const [];
    final teams = boxscore['teams'] as List<dynamic>? ?? const [];
    if (teams.length < 2) return const [];

    Map<String, String> statsFor(Map<String, dynamic> t) {
      final map = <String, String>{};
      final list = t['statistics'] as List<dynamic>? ?? const [];
      for (final s in list) {
        if (s is Map<String, dynamic> && s['name'] is String) {
          map[s['name'] as String] = '${s['displayValue'] ?? '0'}';
        }
      }
      return map;
    }

    Map<String, dynamic> t0 = teams[0] as Map<String, dynamic>;
    Map<String, dynamic> t1 = teams[1] as Map<String, dynamic>;
    final id0 = '${(t0['team'] as Map<String, dynamic>?)?['id'] ?? ''}';
    final homeStats = id0 == homeId ? statsFor(t0) : statsFor(t1);
    final awayStats = id0 == homeId ? statsFor(t1) : statsFor(t0);

    const orderedKeys = <(String, String, bool)>[
      ('possessionPct', 'Umiliki wa Mpira', true),
      ('totalShots', 'Mashuti Yote', false),
      ('shotsOnTarget', 'Mashuti Lengoni', false),
      ('wonCorners', 'Kona', false),
      ('totalPasses', 'Pasi Zote', false),
      ('accuratePasses', 'Pasi Sahihi', false),
      ('foulsCommitted', 'Faulo', false),
      ('offsides', 'Ofaidi', false),
      ('saves', 'Uokoaji wa Kipa', false),
      ('yellowCards', 'Kadi za Njano', false),
      ('redCards', 'Kadi Nyekundu', false),
    ];

    final out = <MatchStatPair>[];
    for (final (key, label, isPct) in orderedKeys) {
      final hv = homeStats[key];
      final av = awayStats[key];
      if (hv == null && av == null) continue;
      final hStr = hv ?? '0';
      final aStr = av ?? '0';
      final hNum = double.tryParse(hStr.replaceAll('%', '')) ?? 0;
      final aNum = double.tryParse(aStr.replaceAll('%', '')) ?? 0;
      out.add(
        MatchStatPair(
          label: label,
          homeValue: isPct && !hStr.endsWith('%') ? '$hStr%' : hStr,
          awayValue: isPct && !aStr.endsWith('%') ? '$aStr%' : aStr,
          homeNum: hNum,
          awayNum: aNum,
        ),
      );
    }
    return out;
  }

  TeamLineup? _parseTeamLineup(Map<String, dynamic> r) {
    final team = r['team'] as Map<String, dynamic>? ?? const {};
    final id = '${team['id'] ?? ''}';
    final name = (team['displayName'] as String? ?? '').trim();
    if (name.isEmpty) return null;
    final logo = _extractLogoFromList(team['logos']) ??
        (team['logo'] as String? ?? '');
    final formation = (r['formation'] as String? ?? '').trim();
    final roster = r['roster'] as List<dynamic>? ?? const [];

    final starters = <LineupPlayer>[];
    final subs = <LineupPlayer>[];
    for (final p in roster) {
      if (p is! Map<String, dynamic>) continue;
      final athlete = p['athlete'] as Map<String, dynamic>? ?? const {};
      final pName = (athlete['displayName'] as String? ?? '').trim();
      if (pName.isEmpty) continue;
      final pos = ((p['position'] as Map<String, dynamic>?)?['abbreviation'] as String? ?? '').trim();
      final jersey = '${p['jersey'] ?? ''}'.trim();
      final starter = p['starter'] == true;
      final player = LineupPlayer(
        name: pName,
        jersey: jersey,
        position: pos,
        starter: starter,
        subbedIn: p['subbedIn'] == true,
        subbedOut: p['subbedOut'] == true,
      );
      if (starter) {
        starters.add(player);
      } else {
        subs.add(player);
      }
    }
    if (starters.isEmpty && subs.isEmpty) return null;
    return TeamLineup(
      teamId: id,
      teamName: name,
      teamLogo: logo,
      formation: formation,
      starters: starters,
      subs: subs,
    );
  }

  static LeagueMeta? _metaForSlug(String slug) {
    for (final l in kLivescoreLeagues) {
      if (l.slug == slug) return l;
    }
    return null;
  }

  static int _leaguePriority(String slug) {
    final idx = kLivescoreLeagues.indexWhere((l) => l.slug == slug);
    return idx < 0 ? 999 : idx;
  }

  static String? _extractLogoFromList(dynamic logos) {
    if (logos is! List || logos.isEmpty) return null;
    for (final item in logos) {
      if (item is Map<String, dynamic>) {
        final href = item['href'] as String?;
        if (href != null && href.trim().isNotEmpty) return href.trim();
      }
    }
    return null;
  }

  static Color? _parseHexColor(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length != 6 && clean.length != 8) return null;
    final hex = clean.length == 6 ? 'FF$clean' : clean;
    final v = int.tryParse(hex, radix: 16);
    return v == null ? null : Color(v);
  }

  static String _prettySlug(String slug) =>
      slug.replaceAll('.', ' ').replaceAll('_', ' ').toUpperCase();

  static String _prettySeasonSlug(String slug) {
    final cleaned = slug
        .replaceFirst(RegExp(r'^\d{4}-\d{2,4}-'), '')
        .replaceAll('-', ' ')
        .trim();
    if (cleaned.isEmpty) return 'Mechi za Kimataifa';
    return cleaned
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
  }
}
