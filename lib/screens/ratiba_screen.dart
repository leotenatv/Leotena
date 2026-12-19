import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/livescore_service.dart';
import '../models/livescore_models.dart';
import '../services/radio_player_service.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/common.dart';
import '../widgets/team_crest.dart';
import 'match_detail_screen.dart';

/// Livescore hub titled "Ratiba" — Matches (Mechi), League Table (Msimamo),
/// and Live Events (Matukio), all featuring official real team crests.
class RatibaScreen extends StatefulWidget {
  final bool embeddedDesktop;

  const RatibaScreen({super.key, this.embeddedDesktop = false});

  @override
  State<RatibaScreen> createState() => _RatibaScreenState();
}

class _RatibaScreenState extends State<RatibaScreen> {
  // 0 = Mechi (Matches), 1 = Msimamo (Table), 2 = Matukio (Live Events)
  int _section = 0;

  // Matches state
  late DateTime _selectedDay;
  String _selectedLeagueSlug = 'all';
  bool _liveOnly = false;
  bool _loadingMatches = true;
  String? _matchesError;
  List<FootballMatch> _matches = const [];

  // Table (Standings) state
  String _tableLeagueSlug = 'eng.1';
  bool _loadingTable = false;
  String? _tableError;
  LeagueStandings? _standings;

  // Live Events feed filter ('zote', 'magoli', 'kadi')
  String _eventsFilter = 'zote';

  Timer? _autoRefreshTimer;

  static const _weekdayShort = [
    'Jpili',
    'Jtatu',
    'Jnn',
    'Jtano',
    'Alh',
    'Iju',
    'Jmosi',
  ];

  static const _monthShort = [
    'Jan',
    'Feb',
    'Mac',
    'Apr',
    'Mei',
    'Jun',
    'Jul',
    'Ago',
    'Sep',
    'Okt',
    'Nov',
    'Des',
  ];

  DateTime get _eatToday {
    final eat = DateTime.now().toUtc().add(const Duration(hours: 3));
    return DateTime(eat.year, eat.month, eat.day);
  }

  List<DateTime> get _dateOptions {
    final today = _eatToday;
    return List.generate(7, (i) => today.add(Duration(days: i - 2)));
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _dayTopLabel(DateTime d) {
    final today = _eatToday;
    if (_sameDay(d, today)) return 'Leo';
    if (_sameDay(d, today.subtract(const Duration(days: 1)))) return 'Jana';
    if (_sameDay(d, today.add(const Duration(days: 1)))) return 'Kesho';
    return _weekdayShort[d.weekday % 7];
  }

  @override
  void initState() {
    super.initState();
    _selectedDay = _eatToday;
    _fetchMatches();
    _autoRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      if (_section == 0 || _section == 2) {
        _fetchMatches(silent: true, forceRefresh: true);
      }
    });
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _fetchMatches({bool silent = false, bool forceRefresh = false}) async {
    if (!silent) {
      setState(() {
        _loadingMatches = true;
        _matchesError = null;
      });
    }
    try {
      final list = await LivescoreService.instance.fetchMatches(
        leagueSlug: _selectedLeagueSlug,
        eatDay: _selectedDay,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _matches = list;
        _loadingMatches = false;
        _matchesError = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMatches = false;
        if (_matches.isEmpty) {
          _matchesError = 'Imeshindwa kupata mechi. Angalia mtandao kisha jaribu tena.';
        }
      });
    }
  }

  Future<void> _fetchTable({bool forceRefresh = false}) async {
    setState(() {
      _loadingTable = true;
      _tableError = null;
    });
    try {
      final table = await LivescoreService.instance.fetchStandings(
        _tableLeagueSlug,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _standings = table;
        _loadingTable = false;
        _tableError = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingTable = false;
        _tableError = 'Msimamo wa ligi hii haupatikani kwa sasa.';
      });
    }
  }

  void _openTableForLeague(String slug) {
    final supported = kTableLeagues.any((l) => l.slug == slug);
    final target = supported ? slug : 'eng.1';
    setState(() {
      _section = 1;
      _tableLeagueSlug = target;
    });
    _fetchTable();
  }

  void _switchSection(int idx) {
    if (_section == idx) return;
    setState(() => _section = idx);
    if (idx == 1 && (_standings == null || _standings!.leagueSlug != _tableLeagueSlug)) {
      _fetchTable();
    }
  }

  Future<void> _handleRefresh() async {
    if (_section == 1) {
      await _fetchTable(forceRefresh: true);
    } else {
      await _fetchMatches(silent: true, forceRefresh: true);
    }
  }

  List<FootballMatch> get _visibleMatches {
    if (!_liveOnly) return _matches;
    return _matches.where((m) => m.isLive).toList();
  }

  int get _liveCount => _matches.where((m) => m.isLive).length;

  List<FeedLiveEvent> get _liveFeedEvents {
    final out = <FeedLiveEvent>[];
    for (final m in _matches) {
      for (final ev in m.keyEvents) {
        if (_eventsFilter == 'magoli' && !ev.isGoal) continue;
        if (_eventsFilter == 'kadi' && !ev.isCard) continue;
        out.add(FeedLiveEvent(match: m, event: ev));
      }
    }
    // Live matches first, then higher minute first.
    out.sort((a, b) {
      final liveCmp = (b.match.isLive ? 1 : 0).compareTo(a.match.isLive ? 1 : 0);
      if (liveCmp != 0) return liveCmp;
      final minA = _minuteNumber(a.event.minute);
      final minB = _minuteNumber(b.event.minute);
      return minB.compareTo(minA);
    });
    return out;
  }

  int _minuteNumber(String raw) {
    final m = RegExp(r'\d+').firstMatch(raw);
    return m == null ? 0 : (int.tryParse(m.group(0)!) ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    final radioActive = context.select<RadioPlayerService, bool>(
      (s) => s.currentStation != null,
    );
    final bottomPad = widget.embeddedDesktop
        ? 28.0
        : (r.bottomNavClearance + (radioActive ? 74.0 : 12.0));

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.bgSoft, AppColors.bg],
          stops: [0, 0.32],
        ),
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: r.maxContentWidth),
          child: RefreshIndicator(
            color: AppColors.green,
            onRefresh: _handleRefresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.only(top: r.topContent, bottom: bottomPad),
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 12),
                  child: _buildHeader(r),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 14),
                  child: _buildSegmentedControl(),
                ),
                if (_section == 0)
                  ..._buildMatchesBody(r)
                else if (_section == 1)
                  ..._buildTableBody(r)
                else
                  ..._buildLiveEventsBody(r),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(R r) {
    final live = _liveCount;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('Ratiba', style: AppTheme.heading(r.sp(26))),
                  if (live > 0) ...[
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.green.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.green.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const PulseDot(size: 7),
                          const SizedBox(width: 5),
                          Text(
                            '$live LIVE',
                            style: AppTheme.body(
                              10.5,
                              color: AppColors.greenDark,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                'Matokeo mubashara, msimamo wa ligi na matukio',
                style: AppTheme.body(r.sp(12.5), color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: _handleRefresh,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppColors.shadow(blur: 16, y: 6, opacity: 0.1),
            ),
            child: (_loadingMatches && _section != 1) || (_loadingTable && _section == 1)
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: AppColors.green,
                    ),
                  )
                : const Icon(Icons.refresh_rounded, color: AppColors.navy, size: 20),
          ),
        ),
      ],
    );
  }

  Widget _buildSegmentedControl() {
    const items = <(int, String, IconData)>[
      (0, 'Mechi', Icons.sports_soccer_rounded),
      (1, 'Msimamo', Icons.leaderboard_rounded),
      (2, 'Matukio', Icons.bolt_rounded),
    ];

    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFD6E8F6)),
        boxShadow: AppColors.shadow(blur: 18, y: 8, opacity: 0.08),
      ),
      child: Row(
        children: items.map((it) {
          final active = _section == it.$1;
          return Expanded(
            child: GestureDetector(
              onTap: () => _switchSection(it.$1),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  gradient: active
                      ? const LinearGradient(colors: [AppColors.navy, AppColors.navyMid])
                      : null,
                  borderRadius: BorderRadius.circular(13),
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: AppColors.navy.withValues(alpha: 0.22),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ]
                      : null,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      it.$3,
                      size: 16,
                      color: active ? AppColors.green : AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      it.$2,
                      style: AppTheme.body(
                        12.5,
                        color: active ? Colors.white : AppColors.textPrimary,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // ==================== 1. MATCHES TAB (MECHI) ====================

  List<Widget> _buildMatchesBody(R r) {
    final days = _dateOptions;
    final visible = _visibleMatches;

    // Group matches by league while preserving priority ordering.
    final grouped = <String, List<FootballMatch>>{};
    for (final m in visible) {
      final key = '${m.leagueSlug}|${m.leagueName}';
      grouped.putIfAbsent(key, () => <FootballMatch>[]).add(m);
    }

    return [
      // Date picker + LIVE filter chip
      SizedBox(
        height: 64,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter),
          children: [
            GestureDetector(
              onTap: () => setState(() => _liveOnly = !_liveOnly),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 68,
                margin: const EdgeInsets.only(right: 9),
                decoration: BoxDecoration(
                  gradient: _liveOnly
                      ? const LinearGradient(
                          colors: [AppColors.green, AppColors.greenDark],
                        )
                      : null,
                  color: _liveOnly ? null : Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: _liveOnly
                        ? Colors.transparent
                        : AppColors.green.withValues(alpha: 0.4),
                    width: 1.2,
                  ),
                  boxShadow: AppColors.shadow(blur: 14, y: 6, opacity: 0.1),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    PulseDot(
                      color: _liveOnly ? Colors.white : AppColors.green,
                      size: 8,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      'LIVE',
                      style: AppTheme.body(
                        11.5,
                        color: _liveOnly ? Colors.white : AppColors.greenDark,
                        weight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '$_liveCount',
                      style: AppTheme.body(
                        10,
                        color: _liveOnly
                            ? Colors.white.withValues(alpha: 0.85)
                            : AppColors.textSecondary,
                        weight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ...days.map((d) {
              final active = !_liveOnly && _sameDay(d, _selectedDay);
              return GestureDetector(
                onTap: () {
                  setState(() {
                    _liveOnly = false;
                    _selectedDay = d;
                  });
                  _fetchMatches();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 60,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    gradient: active
                        ? const LinearGradient(colors: [AppColors.navy, AppColors.navyMid])
                        : null,
                    color: active ? null : Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: AppColors.shadow(blur: 14, y: 6, opacity: 0.1),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        _dayTopLabel(d),
                        style: AppTheme.body(
                          10.5,
                          color: active
                              ? Colors.white.withValues(alpha: 0.78)
                              : AppColors.textSecondary,
                          weight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${d.day}'.padLeft(2, '0'),
                        style: AppTheme.heading(
                          17,
                          color: active ? Colors.white : AppColors.textPrimary,
                        ),
                      ),
                      Text(
                        _monthShort[d.month - 1],
                        style: AppTheme.body(
                          9,
                          color: active
                              ? AppColors.green
                              : AppColors.textHint,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
      const SizedBox(height: 12),
      // League selector strip with real league crests
      SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter),
          itemCount: kLivescoreLeagues.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            final lg = kLivescoreLeagues[i];
            final active = _selectedLeagueSlug == lg.slug;
            return GestureDetector(
              onTap: () {
                if (_selectedLeagueSlug == lg.slug) return;
                setState(() => _selectedLeagueSlug = lg.slug);
                _fetchMatches();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: active ? AppColors.navy : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: active ? Colors.transparent : const Color(0xFFD6E8F6),
                  ),
                  boxShadow: AppColors.shadow(blur: 12, y: 5, opacity: 0.08),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (lg.logoUrl.isNotEmpty) ...[
                      TeamCrest(
                        logoUrl: lg.logoUrl,
                        teamName: lg.shortName,
                        size: 20,
                        framed: active,
                        frameColor: Colors.white,
                      ),
                      const SizedBox(width: 7),
                    ] else ...[
                      Icon(
                        Icons.public_rounded,
                        size: 16,
                        color: active ? AppColors.green : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      lg.shortName,
                      style: AppTheme.body(
                        12,
                        color: active ? Colors.white : AppColors.textPrimary,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      const SizedBox(height: 16),

      if (_loadingMatches && _matches.isEmpty)
        ..._buildMatchesShimmer(r)
      else if (_matchesError != null && _matches.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter, vertical: 20),
          child: _errorCard(_matchesError!, () => _fetchMatches(forceRefresh: true)),
        )
      else if (visible.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter, vertical: 16),
          child: FloatingCard(
            padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
            child: Column(
              children: [
                const Icon(Icons.sports_soccer_rounded, size: 38, color: AppColors.textHint),
                const SizedBox(height: 10),
                Text(
                  _liveOnly
                      ? 'Hakuna mechi mubashara sasa hivi'
                      : 'Hakuna mechi siku hii',
                  style: AppTheme.heading(15.5),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  _liveOnly
                      ? 'Zima kichujio cha LIVE kuona mechi zote za leo.'
                      : 'Chagua siku nyingine au ligi nyingine hapo juu.',
                  textAlign: TextAlign.center,
                  style: AppTheme.body(12.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        )
      else
        ...grouped.entries.map((entry) {
          final leagueMatches = entry.value;
          final sample = leagueMatches.first;
          final canViewTable = kTableLeagues.any((l) => l.slug == sample.leagueSlug);
          return Padding(
            padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8, left: 2, right: 2),
                  child: Row(
                    children: [
                      if (sample.leagueLogo.isNotEmpty) ...[
                        TeamCrest(
                          logoUrl: sample.leagueLogo,
                          teamName: sample.leagueName,
                          size: 22,
                          framed: true,
                        ),
                        const SizedBox(width: 8),
                      ] else ...[
                        Container(
                          width: 22,
                          height: 22,
                          decoration: const BoxDecoration(
                            color: AppColors.navy,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.emoji_events_rounded,
                            size: 13,
                            color: AppColors.green,
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          sample.leagueName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.heading(14.5),
                        ),
                      ),
                      if (canViewTable)
                        GestureDetector(
                          onTap: () => _openTableForLeague(sample.leagueSlug),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.section,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Msimamo',
                                  style: AppTheme.body(
                                    11,
                                    color: AppColors.navyMid,
                                    weight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(width: 3),
                                const Icon(
                                  Icons.chevron_right_rounded,
                                  size: 14,
                                  color: AppColors.navyMid,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                ...leagueMatches.map(
                  (match) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _MatchCard(
                      match: match,
                      onTap: () => MatchDetailScreen.open(context, match),
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
    ];
  }

  // ==================== 2. LEAGUE TABLE TAB (MSIMAMO) ====================

  List<Widget> _buildTableBody(R r) {
    final leagues = kTableLeagues;
    return [
      SizedBox(
        height: 42,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter),
          itemCount: leagues.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            final lg = leagues[i];
            final active = _tableLeagueSlug == lg.slug;
            return GestureDetector(
              onTap: () {
                if (_tableLeagueSlug == lg.slug) return;
                setState(() => _tableLeagueSlug = lg.slug);
                _fetchTable();
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: active ? AppColors.navy : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: active ? Colors.transparent : const Color(0xFFD6E8F6),
                  ),
                  boxShadow: AppColors.shadow(blur: 12, y: 5, opacity: 0.08),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TeamCrest(
                      logoUrl: lg.logoUrl,
                      teamName: lg.shortName,
                      size: 21,
                      framed: active,
                      frameColor: Colors.white,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      lg.name,
                      style: AppTheme.body(
                        12,
                        color: active ? Colors.white : AppColors.textPrimary,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      const SizedBox(height: 14),
      if (_loadingTable)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 64),
          child: Center(
            child: CircularProgressIndicator(color: AppColors.green),
          ),
        )
      else if (_tableError != null)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter, vertical: 12),
          child: _errorCard(_tableError!, () => _fetchTable(forceRefresh: true)),
        )
      else if (_standings == null || _standings!.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter, vertical: 16),
          child: FloatingCard(
            padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
            child: Column(
              children: [
                const Icon(Icons.leaderboard_rounded, size: 36, color: AppColors.textHint),
                const SizedBox(height: 10),
                Text('Hakuna jedwali la msimamo kwa sasa', style: AppTheme.heading(15)),
              ],
            ),
          ),
        )
      else
        ..._standings!.groups.map(
          (group) => Padding(
            padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 16),
            child: _StandingsTableCard(
              group: group,
              leagueLogo: _standings!.leagueLogo,
            ),
          ),
        ),
    ];
  }

  // ==================== 3. LIVE EVENTS TAB (MATUKIO) ====================

  List<Widget> _buildLiveEventsBody(R r) {
    final liveMatches = _matches.where((m) => m.isLive).toList();
    final feed = _liveFeedEvents;

    return [
      if (liveMatches.isNotEmpty) ...[
        Padding(
          padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 10),
          child: Row(
            children: [
              const PulseDot(size: 8),
              const SizedBox(width: 8),
              Text('Mechi Mubashara Sasa (${liveMatches.length})', style: AppTheme.heading(15)),
            ],
          ),
        ),
        SizedBox(
          height: 124,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: r.pageGutter),
            itemCount: liveMatches.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) => _LiveSpotlightCard(
              match: liveMatches[i],
              onTap: () => MatchDetailScreen.open(context, liveMatches[i]),
            ),
          ),
        ),
        const SizedBox(height: 16),
      ],
      Padding(
        padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 12),
        child: Row(
          children: [
            _eventFilterChip('zote', 'Matukio Yote'),
            const SizedBox(width: 8),
            _eventFilterChip('magoli', 'Magoli ⚽'),
            const SizedBox(width: 8),
            _eventFilterChip('kadi', 'Kadi 🟨🟥'),
          ],
        ),
      ),
      if (_loadingMatches && _matches.isEmpty)
        ..._buildMatchesShimmer(r)
      else if (feed.isEmpty)
        Padding(
          padding: EdgeInsets.symmetric(horizontal: r.pageGutter, vertical: 12),
          child: FloatingCard(
            padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
            child: Column(
              children: [
                const Icon(Icons.bolt_rounded, size: 38, color: AppColors.textHint),
                const SizedBox(height: 10),
                Text('Hakuna matukio ya hivi karibuni', style: AppTheme.heading(15)),
                const SizedBox(height: 4),
                Text(
                  'Magoli, penalti na kadi za mechi za leo zitaonekana hapa moja kwa moja.',
                  textAlign: TextAlign.center,
                  style: AppTheme.body(12.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
        )
      else
        ...feed.map(
          (item) => Padding(
            padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 10),
            child: _LiveEventFeedCard(
              item: item,
              onTap: () => MatchDetailScreen.open(context, item.match),
            ),
          ),
        ),
    ];
  }

  Widget _eventFilterChip(String key, String label) {
    final active = _eventsFilter == key;
    return GestureDetector(
      onTap: () => setState(() => _eventsFilter = key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: active ? AppColors.navy : Colors.white,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: active ? Colors.transparent : const Color(0xFFD6E8F6),
          ),
        ),
        child: Text(
          label,
          style: AppTheme.body(
            12,
            color: active ? Colors.white : AppColors.textPrimary,
            weight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  List<Widget> _buildMatchesShimmer(R r) {
    return List.generate(
      5,
      (_) => Padding(
        padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 12),
        child: Container(
          height: 92,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
          ),
        ),
      ),
    );
  }

  Widget _errorCard(String message, VoidCallback onRetry) {
    return FloatingCard(
      padding: const EdgeInsets.all(22),
      child: Column(
        children: [
          const Icon(Icons.wifi_off_rounded, size: 34, color: AppColors.textHint),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTheme.body(13.5, color: AppColors.textPrimary),
          ),
          const SizedBox(height: 14),
          PrimaryButton(
            label: 'Jaribu Tena',
            icon: Icons.refresh_rounded,
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 20),
            onTap: onRetry,
          ),
        ],
      ),
    );
  }
}

// ==================== SUB-WIDGETS ====================

class _MatchCard extends StatelessWidget {
  final FootballMatch match;
  final VoidCallback onTap;

  const _MatchCard({required this.match, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isLive = match.isLive;
    final hasScore = !match.isScheduled &&
        match.home.score.isNotEmpty &&
        match.away.score.isNotEmpty;

    final highlightEvents = match.keyEvents
        .where((e) => e.isGoal || e.kind == MatchEventKind.redCard)
        .take(4)
        .toList();

    return FloatingCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 12),
      radius: 20,
      shadow: isLive
          ? [
              BoxShadow(
                color: AppColors.green.withValues(alpha: 0.2),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ]
          : AppColors.shadow(blur: 18, y: 8, opacity: 0.1),
      child: Column(
        children: [
          Row(
            children: [
              // Status / Clock column
              SizedBox(
                width: 54,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (isLive) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.green.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const PulseDot(size: 6),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                match.statusShort,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.body(
                                  10.5,
                                  color: AppColors.greenDark,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else if (match.isFinished) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.section,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          match.statusShort,
                          style: AppTheme.body(
                            11,
                            color: AppColors.navy,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ] else ...[
                      Text(
                        match.kickoffTimeEatLabel,
                        style: AppTheme.heading(13.5, color: AppColors.navy),
                      ),
                      Text(
                        'EAT',
                        style: AppTheme.body(9, color: AppColors.textHint, weight: FontWeight.w700),
                      ),
                    ],
                  ],
                ),
              ),
              Container(
                width: 1.2,
                height: 48,
                margin: const EdgeInsets.only(right: 12),
                color: AppColors.section,
              ),
              // Teams & real team icons
              Expanded(
                child: Column(
                  children: [
                    _teamLine(
                      team: match.home,
                      hasScore: hasScore,
                      isLive: isLive,
                      isWinning: match.home.winner,
                    ),
                    const SizedBox(height: 8),
                    _teamLine(
                      team: match.away,
                      hasScore: hasScore,
                      isLive: isLive,
                      isWinning: match.away.winner,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: AppColors.textHint.withValues(alpha: 0.9),
              ),
            ],
          ),
          if (highlightEvents.isNotEmpty) ...[
            const SizedBox(height: 9),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.bg,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Wrap(
                spacing: 10,
                runSpacing: 4,
                children: highlightEvents.map((ev) {
                  final isRed = ev.kind == MatchEventKind.redCard;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isRed)
                        Container(
                          width: 7,
                          height: 10,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE53935),
                            borderRadius: BorderRadius.circular(1.5),
                          ),
                        )
                      else
                        const Icon(
                          Icons.sports_soccer_rounded,
                          size: 12,
                          color: AppColors.greenDark,
                        ),
                      const SizedBox(width: 4),
                      Text(
                        '${ev.playerName.isNotEmpty ? ev.playerName : ev.typeLabel} ${ev.minute}',
                        style: AppTheme.body(
                          10.5,
                          color: AppColors.textSecondary,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _teamLine({
    required MatchTeam team,
    required bool hasScore,
    required bool isLive,
    required bool isWinning,
  }) {
    return Row(
      children: [
        TeamCrest(
          logoUrl: team.effectiveLogoUrl,
          teamName: team.name,
          size: 26,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            team.shortName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.body(
              13.5,
              color: isWinning ? AppColors.navyDeep : AppColors.textPrimary,
              weight: isWinning ? FontWeight.w800 : FontWeight.w700,
            ),
          ),
        ),
        if (hasScore)
          Container(
            constraints: const BoxConstraints(minWidth: 26),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: isLive
                  ? AppColors.green.withValues(alpha: 0.14)
                  : (isWinning ? AppColors.navy : AppColors.section),
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Text(
              team.score,
              style: AppTheme.heading(
                14,
                color: isLive
                    ? AppColors.greenDark
                    : (isWinning ? Colors.white : AppColors.textPrimary),
              ),
            ),
          ),
      ],
    );
  }
}

class _StandingsTableCard extends StatelessWidget {
  final StandingsGroup group;
  final String leagueLogo;

  const _StandingsTableCard({
    required this.group,
    required this.leagueLogo,
  });

  @override
  Widget build(BuildContext context) {
    // Collect unique legend zones from row notes.
    final zones = <String, Color>{};
    for (final row in group.rows) {
      if (row.noteDescription.isNotEmpty && row.noteColor != null) {
        zones.putIfAbsent(row.noteDescription, () => row.noteColor!);
      }
    }

    return FloatingCard(
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 12),
      radius: 22,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
            child: Row(
              children: [
                if (leagueLogo.isNotEmpty) ...[
                  TeamCrest(logoUrl: leagueLogo, teamName: group.name, size: 22),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.heading(14.5),
                  ),
                ),
              ],
            ),
          ),
          // Table column headers
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            decoration: BoxDecoration(
              color: AppColors.bg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 26,
                  child: Text(
                    '#',
                    textAlign: TextAlign.center,
                    style: AppTheme.body(11, color: AppColors.textHint, weight: FontWeight.w800),
                  ),
                ),
                Expanded(
                  child: Text(
                    'Timu',
                    style: AppTheme.body(11, color: AppColors.textHint, weight: FontWeight.w800),
                  ),
                ),
                _colHeader('P'),
                _colHeader('W'),
                _colHeader('D'),
                _colHeader('L'),
                _colHeader('GD', width: 32),
                _colHeader('PTS', width: 34, bold: true),
              ],
            ),
          ),
          const SizedBox(height: 4),
          ...group.rows.asMap().entries.map((entry) {
            final idx = entry.key;
            final row = entry.value;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              decoration: BoxDecoration(
                color: idx.isOdd ? AppColors.bg.withValues(alpha: 0.45) : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 26,
                    child: Row(
                      children: [
                        Container(
                          width: 3,
                          height: 18,
                          decoration: BoxDecoration(
                            color: row.noteColor ?? Colors.transparent,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${row.rank}',
                            textAlign: TextAlign.center,
                            style: AppTheme.body(
                              11.5,
                              color: AppColors.navy,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Row(
                      children: [
                        TeamCrest(
                          logoUrl: row.effectiveLogoUrl,
                          teamName: row.teamName,
                          size: 22,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            row.shortName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.body(
                              12,
                              color: AppColors.textPrimary,
                              weight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _colCell('${row.played}'),
                  _colCell('${row.wins}'),
                  _colCell('${row.draws}'),
                  _colCell('${row.losses}'),
                  _colCell(
                    row.gdFormatted,
                    width: 32,
                    color: row.goalDiff > 0
                        ? AppColors.greenDark
                        : (row.goalDiff < 0
                            ? const Color(0xFFD32F2F)
                            : AppColors.textSecondary),
                  ),
                  SizedBox(
                    width: 34,
                    child: Text(
                      '${row.points}',
                      textAlign: TextAlign.center,
                      style: AppTheme.heading(12.5, color: AppColors.navy),
                    ),
                  ),
                ],
              ),
            );
          }),
          if (zones.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Divider(height: 1, color: AppColors.section),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Wrap(
                spacing: 12,
                runSpacing: 6,
                children: zones.entries.map((z) {
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: z.value,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        z.key,
                        style: AppTheme.body(
                          10.5,
                          color: AppColors.textSecondary,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ],
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _colHeader(String text, {double width = 24, bool bold = false}) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: AppTheme.body(
          10.5,
          color: bold ? AppColors.navy : AppColors.textHint,
          weight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _colCell(String text, {double width = 24, Color? color}) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: AppTheme.body(
          11.5,
          color: color ?? AppColors.textSecondary,
          weight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _LiveSpotlightCard extends StatelessWidget {
  final FootballMatch match;
  final VoidCallback onTap;

  const _LiveSpotlightCard({required this.match, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 236,
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppColors.navyDeep, AppColors.navyMid],
          ),
          borderRadius: BorderRadius.circular(22),
          boxShadow: AppColors.shadow(blur: 20, y: 10, opacity: 0.22),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const PulseDot(size: 7),
                const SizedBox(width: 6),
                Text(
                  match.statusShort,
                  style: AppTheme.body(
                    11,
                    color: const Color(0xFF7CFFB8),
                    weight: FontWeight.w800,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    match.leagueName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: AppTheme.body(
                      10,
                      color: Colors.white.withValues(alpha: 0.72),
                    ),
                  ),
                ),
              ],
            ),
            const Spacer(),
            Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      TeamCrest(
                        logoUrl: match.home.effectiveLogoUrl,
                        teamName: match.home.name,
                        size: 36,
                        framed: true,
                      ),
                      const SizedBox(height: 5),
                      Text(
                        match.home.shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body(11, color: Colors.white, weight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '${match.home.score} - ${match.away.score}',
                    style: AppTheme.heading(22, color: Colors.white),
                  ),
                ),
                Expanded(
                  child: Column(
                    children: [
                      TeamCrest(
                        logoUrl: match.away.effectiveLogoUrl,
                        teamName: match.away.name,
                        size: 36,
                        framed: true,
                      ),
                      const SizedBox(height: 5),
                      Text(
                        match.away.shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body(11, color: Colors.white, weight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveEventFeedCard extends StatelessWidget {
  final FeedLiveEvent item;
  final VoidCallback onTap;

  const _LiveEventFeedCard({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final m = item.match;
    final ev = item.event;
    final team = ev.isHome ? m.home : m.away;

    Color accent;
    Widget iconWidget;
    String badgeText;
    switch (ev.kind) {
      case MatchEventKind.goal:
        accent = AppColors.green;
        iconWidget = const Icon(Icons.sports_soccer_rounded, color: Colors.white, size: 18);
        badgeText = 'GOLI';
        break;
      case MatchEventKind.penaltyGoal:
        accent = AppColors.greenDark;
        iconWidget = const Icon(Icons.sports_soccer_rounded, color: Colors.white, size: 18);
        badgeText = 'PENALTI';
        break;
      case MatchEventKind.ownGoal:
        accent = const Color(0xFFE53935);
        iconWidget = const Icon(Icons.sports_soccer_rounded, color: Colors.white, size: 18);
        badgeText = 'KUJIFUNGA';
        break;
      case MatchEventKind.redCard:
        accent = const Color(0xFFD32F2F);
        iconWidget = Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(2),
          ),
        );
        badgeText = 'KADI NYEKUNDU';
        break;
      case MatchEventKind.yellowCard:
        accent = const Color(0xFFE0A800);
        iconWidget = Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: const Color(0xFFFFF176),
            borderRadius: BorderRadius.circular(2),
          ),
        );
        badgeText = 'KADI YA NJANO';
        break;
      default:
        accent = AppColors.navyMid;
        iconWidget = const Icon(Icons.bolt_rounded, color: Colors.white, size: 18);
        badgeText = 'TUKIO';
        break;
    }

    return FloatingCard(
      onTap: onTap,
      padding: const EdgeInsets.all(13),
      radius: 19,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: accent,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                iconWidget,
                if (ev.minute.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    ev.minute,
                    style: AppTheme.body(9.5, color: Colors.white, weight: FontWeight.w800),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    GreenBadge(badgeText, color: accent),
                    const SizedBox(width: 6),
                    if (m.isLive) const PulseDot(size: 6),
                    if (m.isLive) const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        m.leagueName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body(10.5, color: AppColors.textHint, weight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    TeamCrest(
                      logoUrl: team.effectiveLogoUrl,
                      teamName: team.name,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        ev.playerName.isNotEmpty ? ev.playerName : team.shortName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body(
                          13.5,
                          color: AppColors.textPrimary,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    TeamCrest(logoUrl: m.home.effectiveLogoUrl, teamName: m.home.name, size: 15),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        '${m.home.shortName} ${m.home.score} - ${m.away.score} ${m.away.shortName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.body(11.5, color: AppColors.textSecondary),
                      ),
                    ),
                    const SizedBox(width: 4),
                    TeamCrest(logoUrl: m.away.effectiveLogoUrl, teamName: m.away.name, size: 15),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.textHint),
        ],
      ),
    );
  }
}
