import 'package:flutter/material.dart';

/// Metadata for a football league available in the Ratiba Livescore tab.
class LeagueMeta {
  final String slug;
  final String name;
  final String shortName;
  final String country;
  final String logoUrl;
  final bool hasTable;

  const LeagueMeta({
    required this.slug,
    required this.name,
    required this.shortName,
    required this.country,
    required this.logoUrl,
    this.hasTable = true,
  });
}

/// Curated leagues with official ESPN league crests.
const List<LeagueMeta> kLivescoreLeagues = <LeagueMeta>[
  LeagueMeta(
    slug: 'all',
    name: 'Ligi Zote',
    shortName: 'Zote',
    country: 'Dunia',
    logoUrl: '',
    hasTable: false,
  ),
  LeagueMeta(
    slug: 'eng.1',
    name: 'Premier League',
    shortName: 'EPL',
    country: 'England',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/23.png',
  ),
  LeagueMeta(
    slug: 'uefa.champions',
    name: 'UEFA Champions League',
    shortName: 'UCL',
    country: 'Europe',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2.png',
  ),
  LeagueMeta(
    slug: 'esp.1',
    name: 'La Liga',
    shortName: 'La Liga',
    country: 'Spain',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/15.png',
  ),
  LeagueMeta(
    slug: 'ita.1',
    name: 'Serie A',
    shortName: 'Serie A',
    country: 'Italy',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/12.png',
  ),
  LeagueMeta(
    slug: 'ger.1',
    name: 'Bundesliga',
    shortName: 'Bundesliga',
    country: 'Germany',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/10.png',
  ),
  LeagueMeta(
    slug: 'fra.1',
    name: 'Ligue 1',
    shortName: 'Ligue 1',
    country: 'France',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/9.png',
  ),
  LeagueMeta(
    slug: 'caf.champions',
    name: 'CAF Champions League',
    shortName: 'CAF CL',
    country: 'Africa',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1801.png',
  ),
  LeagueMeta(
    slug: 'caf.confed',
    name: 'CAF Confederation Cup',
    shortName: 'CAF CC',
    country: 'Africa',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1802.png',
  ),
  LeagueMeta(
    slug: 'uefa.europa',
    name: 'UEFA Europa League',
    shortName: 'UEL',
    country: 'Europe',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2310.png',
  ),
  LeagueMeta(
    slug: 'ken.1',
    name: 'Kenya Premier League',
    shortName: 'Kenya PL',
    country: 'Kenya',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2080.png',
  ),
  LeagueMeta(
    slug: 'uga.1',
    name: 'Uganda Premier League',
    shortName: 'Uganda PL',
    country: 'Uganda',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2085.png',
  ),
  LeagueMeta(
    slug: 'rsa.1',
    name: 'South African Premiership',
    shortName: 'SA PSL',
    country: 'South Africa',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/1751.png',
  ),
  LeagueMeta(
    slug: 'ksa.1',
    name: 'Saudi Pro League',
    shortName: 'Saudi PL',
    country: 'Saudi Arabia',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/2488.png',
  ),
  LeagueMeta(
    slug: 'por.1',
    name: 'Primeira Liga',
    shortName: 'Portugal',
    country: 'Portugal',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/14.png',
  ),
  LeagueMeta(
    slug: 'ned.1',
    name: 'Eredivisie',
    shortName: 'Eredivisie',
    country: 'Netherlands',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/11.png',
  ),
  LeagueMeta(
    slug: 'eng.fa',
    name: 'English FA Cup',
    shortName: 'FA Cup',
    country: 'England',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/40.png',
    hasTable: false,
  ),
  LeagueMeta(
    slug: 'usa.1',
    name: 'MLS',
    shortName: 'MLS',
    country: 'USA',
    logoUrl: 'https://a.espncdn.com/i/leaguelogos/soccer/500/19.png',
  ),
];

/// Leagues that support a live standings table.
List<LeagueMeta> get kTableLeagues =>
    kLivescoreLeagues.where((l) => l.hasTable).toList(growable: false);

/// Core leagues aggregated when the user picks "Ligi Zote" (All).
const List<String> kFeaturedScoreboardSlugs = <String>[
  'eng.1',
  'uefa.champions',
  'esp.1',
  'ita.1',
  'ger.1',
  'fra.1',
  'caf.champions',
  'caf.confed',
  'uefa.europa',
  'ken.1',
  'uga.1',
  'rsa.1',
  'ksa.1',
  'eng.fa',
];

enum MatchState { scheduled, live, finished }

enum MatchEventKind {
  goal,
  penaltyGoal,
  ownGoal,
  yellowCard,
  redCard,
  substitution,
  whistle,
  other,
}

class MatchTeam {
  final String id;
  final String name;
  final String shortName;
  final String abbreviation;
  final String logoUrl;
  final String score;
  final String form;
  final bool winner;

  const MatchTeam({
    required this.id,
    required this.name,
    required this.shortName,
    required this.abbreviation,
    required this.logoUrl,
    this.score = '',
    this.form = '',
    this.winner = false,
  });

  /// Guaranteed real ESPN crest URL when team id is numeric and logo is empty.
  String get effectiveLogoUrl {
    if (logoUrl.trim().isNotEmpty) return logoUrl.trim();
    if (RegExp(r'^\d+$').hasMatch(id)) {
      return 'https://a.espncdn.com/i/teamlogos/soccer/500/$id.png';
    }
    return '';
  }
}

class LiveMatchEvent {
  final String minute;
  final MatchEventKind kind;
  final String typeLabel;
  final String playerName;
  final String secondaryPlayer;
  final String text;
  final String teamId;
  final bool isHome;

  const LiveMatchEvent({
    required this.minute,
    required this.kind,
    required this.typeLabel,
    required this.playerName,
    this.secondaryPlayer = '',
    this.text = '',
    this.teamId = '',
    this.isHome = true,
  });

  bool get isGoal =>
      kind == MatchEventKind.goal ||
      kind == MatchEventKind.penaltyGoal ||
      kind == MatchEventKind.ownGoal;

  bool get isCard =>
      kind == MatchEventKind.yellowCard || kind == MatchEventKind.redCard;
}

class FootballMatch {
  final String id;
  final String leagueSlug;
  final String leagueName;
  final String leagueLogo;
  final DateTime kickoffUtc;
  final MatchState state;
  final String statusShort; // e.g. "67'", "HT", "FT", "16:30"
  final String statusDetail; // e.g. "Halftime", "Full Time", "In Progress"
  final MatchTeam home;
  final MatchTeam away;
  final String venue;
  final List<LiveMatchEvent> keyEvents;

  const FootballMatch({
    required this.id,
    required this.leagueSlug,
    required this.leagueName,
    required this.leagueLogo,
    required this.kickoffUtc,
    required this.state,
    required this.statusShort,
    required this.statusDetail,
    required this.home,
    required this.away,
    this.venue = '',
    this.keyEvents = const [],
  });

  bool get isLive => state == MatchState.live;
  bool get isFinished => state == MatchState.finished;
  bool get isScheduled => state == MatchState.scheduled;

  /// Kickoff time in Tanzania EAT (UTC+3).
  DateTime get kickoffEat => kickoffUtc.toUtc().add(const Duration(hours: 3));

  String get kickoffTimeEatLabel {
    final dt = kickoffEat;
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }
}

class StandingsRow {
  final int rank;
  final String teamId;
  final String teamName;
  final String shortName;
  final String teamLogo;
  final int played;
  final int wins;
  final int draws;
  final int losses;
  final int goalsFor;
  final int goalsAgainst;
  final int goalDiff;
  final int points;
  final String noteDescription;
  final Color? noteColor;

  const StandingsRow({
    required this.rank,
    required this.teamId,
    required this.teamName,
    required this.shortName,
    required this.teamLogo,
    required this.played,
    required this.wins,
    required this.draws,
    required this.losses,
    required this.goalsFor,
    required this.goalsAgainst,
    required this.goalDiff,
    required this.points,
    this.noteDescription = '',
    this.noteColor,
  });

  String get effectiveLogoUrl {
    if (teamLogo.trim().isNotEmpty) return teamLogo.trim();
    if (RegExp(r'^\d+$').hasMatch(teamId)) {
      return 'https://a.espncdn.com/i/teamlogos/soccer/500/$teamId.png';
    }
    return '';
  }

  String get gdFormatted => goalDiff > 0 ? '+$goalDiff' : '$goalDiff';
}

class StandingsGroup {
  final String name;
  final List<StandingsRow> rows;

  const StandingsGroup({required this.name, required this.rows});
}

class LeagueStandings {
  final String leagueSlug;
  final String leagueName;
  final String leagueLogo;
  final List<StandingsGroup> groups;

  const LeagueStandings({
    required this.leagueSlug,
    required this.leagueName,
    required this.leagueLogo,
    required this.groups,
  });

  bool get isEmpty => groups.isEmpty || groups.every((g) => g.rows.isEmpty);
}

class MatchStatPair {
  final String label;
  final String homeValue;
  final String awayValue;
  final double homeNum;
  final double awayNum;

  const MatchStatPair({
    required this.label,
    required this.homeValue,
    required this.awayValue,
    required this.homeNum,
    required this.awayNum,
  });
}

class LineupPlayer {
  final String name;
  final String jersey;
  final String position;
  final bool starter;
  final bool subbedIn;
  final bool subbedOut;

  const LineupPlayer({
    required this.name,
    required this.jersey,
    required this.position,
    required this.starter,
    this.subbedIn = false,
    this.subbedOut = false,
  });
}

class TeamLineup {
  final String teamId;
  final String teamName;
  final String teamLogo;
  final String formation;
  final List<LineupPlayer> starters;
  final List<LineupPlayer> subs;

  const TeamLineup({
    required this.teamId,
    required this.teamName,
    required this.teamLogo,
    required this.formation,
    required this.starters,
    required this.subs,
  });
}

class MatchDetailData {
  final FootballMatch match;
  final List<LiveMatchEvent> events;
  final List<MatchStatPair> stats;
  final TeamLineup? homeLineup;
  final TeamLineup? awayLineup;

  const MatchDetailData({
    required this.match,
    required this.events,
    required this.stats,
    this.homeLineup,
    this.awayLineup,
  });
}

/// An item in the global Live Events ticker inside Ratiba's "Matukio" tab.
class FeedLiveEvent {
  final FootballMatch match;
  final LiveMatchEvent event;

  const FeedLiveEvent({required this.match, required this.event});
}
