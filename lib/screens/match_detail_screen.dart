import 'dart:async';

import 'package:flutter/material.dart';

import '../data/livescore_service.dart';
import '../models/livescore_models.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/app_backdrop.dart';
import '../widgets/common.dart';
import '../widgets/team_crest.dart';

/// Full Match Center screen — Hero scoreboard with real team crests,
/// Live Events timeline (Matukio), Match Stats (Takwimu), and Lineups (Vikosi).
class MatchDetailScreen extends StatefulWidget {
  final FootballMatch initialMatch;

  const MatchDetailScreen({super.key, required this.initialMatch});

  static Future<void> open(BuildContext context, FootballMatch match) {
    return Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => MatchDetailScreen(initialMatch: match)),
    );
  }

  @override
  State<MatchDetailScreen> createState() => _MatchDetailScreenState();
}

class _MatchDetailScreenState extends State<MatchDetailScreen> {
  late MatchDetailData _detail;
  bool _loading = true;
  int _tab = 0; // 0 = Matukio, 1 = Takwimu, 2 = Vikosi
  int _lineupSide = 0; // 0 = home, 1 = away
  Timer? _livePoll;

  @override
  void initState() {
    super.initState();
    _detail = MatchDetailData(
      match: widget.initialMatch,
      events: widget.initialMatch.keyEvents,
      stats: const [],
    );
    _load();
    if (widget.initialMatch.isLive) {
      _livePoll = Timer.periodic(const Duration(seconds: 25), (_) {
        if (mounted) _load(silent: true);
      });
    }
  }

  @override
  void dispose() {
    _livePoll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    try {
      final res = await LivescoreService.instance.fetchMatchDetail(_detail.match);
      if (!mounted) return;
      setState(() {
        _detail = res;
        _loading = false;
      });
      if (!res.match.isLive) {
        _livePoll?.cancel();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    final match = _detail.match;
    final top = MediaQuery.viewPaddingOf(context).top;

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: AppBackdrop.fill(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: r.maxContentWidth),
            child: RefreshIndicator(
              color: AppColors.green,
              onRefresh: () => _load(silent: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  r.pageGutter,
                  top + 10,
                  r.pageGutter,
                  32 + MediaQuery.viewPaddingOf(context).bottom,
                ),
                children: [
                  _topBar(match),
                  const SizedBox(height: 14),
                  _heroScoreboard(match, r),
                  const SizedBox(height: 16),
                  _sectionTabs(),
                  const SizedBox(height: 14),
                  if (_loading && _detail.events.isEmpty && _detail.stats.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: CircularProgressIndicator(color: AppColors.green),
                      ),
                    )
                  else if (_tab == 0)
                    _buildEventsTab(match)
                  else if (_tab == 1)
                    _buildStatsTab(match)
                  else
                    _buildLineupsTab(match),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(FootballMatch match) {
    return Row(
      children: [
        GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppColors.shadow(blur: 14, y: 6, opacity: 0.1),
            ),
            child: const Icon(Icons.arrow_back_ios_new_rounded,
                size: 18, color: AppColors.navy),
          ),
        ),
        const SizedBox(width: 12),
        if (match.leagueLogo.isNotEmpty) ...[
          TeamCrest(
            logoUrl: match.leagueLogo,
            teamName: match.leagueName,
            size: 24,
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                match.leagueName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.heading(15),
              ),
              if (match.venue.isNotEmpty)
                Text(
                  match.venue,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(11, color: AppColors.textSecondary),
                ),
            ],
          ),
        ),
        GestureDetector(
          onTap: () => _load(silent: false),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppColors.shadow(blur: 14, y: 6, opacity: 0.1),
            ),
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.green,
                    ),
                  )
                : const Icon(Icons.refresh_rounded, size: 20, color: AppColors.navy),
          ),
        ),
      ],
    );
  }

  Widget _heroScoreboard(FootballMatch match, R r) {
    final isLive = match.isLive;
    final hasScore = !match.isScheduled &&
        match.home.score.isNotEmpty &&
        match.away.score.isNotEmpty;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.navyDeep, AppColors.navy, AppColors.navyMid],
        ),
        borderRadius: BorderRadius.circular(26),
        boxShadow: AppColors.shadow(blur: 28, y: 14, opacity: 0.28),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
            decoration: BoxDecoration(
              color: isLive
                  ? AppColors.green.withValues(alpha: 0.22)
                  : Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isLive
                    ? AppColors.green.withValues(alpha: 0.7)
                    : Colors.white.withValues(alpha: 0.18),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isLive) ...[
                  const PulseDot(size: 7),
                  const SizedBox(width: 6),
                ],
                Text(
                  isLive
                      ? 'MUBASHARA · ${match.statusShort}'
                      : (match.isFinished
                          ? 'IMEKWISHA · ${match.statusShort}'
                          : 'SAA ${match.kickoffTimeEatLabel} EAT'),
                  style: AppTheme.body(
                    11,
                    color: isLive ? const Color(0xFF7CFFB8) : Colors.white,
                    weight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  children: [
                    TeamCrest(
                      logoUrl: match.home.effectiveLogoUrl,
                      teamName: match.home.name,
                      size: 62,
                      framed: true,
                      frameColor: Colors.white,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      match.home.shortName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.body(13.5, color: Colors.white, weight: FontWeight.w800),
                    ),
                    if (match.home.form.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _formDots(match.home.form),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(
                  children: [
                    Text(
                      hasScore ? '${match.home.score} - ${match.away.score}' : 'VS',
                      style: AppTheme.heading(
                        hasScore ? 34 : 24,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      match.isScheduled ? 'Mechi Ijayo' : match.statusDetail,
                      style: AppTheme.body(
                        11,
                        color: Colors.white.withValues(alpha: 0.68),
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    TeamCrest(
                      logoUrl: match.away.effectiveLogoUrl,
                      teamName: match.away.name,
                      size: 62,
                      framed: true,
                      frameColor: Colors.white,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      match.away.shortName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.body(13.5, color: Colors.white, weight: FontWeight.w800),
                    ),
                    if (match.away.form.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _formDots(match.away.form),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _formDots(String form) {
    final chars = form.toUpperCase().split('').take(5).toList();
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: chars.map((ch) {
        Color bg;
        if (ch == 'W') {
          bg = AppColors.green;
        } else if (ch == 'L') {
          bg = const Color(0xFFE53935);
        } else {
          bg = const Color(0xFFF5A623);
        }
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 2),
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(5),
          ),
          alignment: Alignment.center,
          child: Text(
            ch,
            style: AppTheme.body(9, color: Colors.white, weight: FontWeight.w800),
          ),
        );
      }).toList(),
    );
  }

  Widget _sectionTabs() {
    const labels = [
      (0, 'Matukio', Icons.bolt_rounded),
      (1, 'Takwimu', Icons.bar_chart_rounded),
      (2, 'Vikosi', Icons.groups_rounded),
    ];
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFD6E8F6)),
        boxShadow: AppColors.shadow(blur: 16, y: 6, opacity: 0.08),
      ),
      child: Row(
        children: labels.map((item) {
          final active = _tab == item.$1;
          return Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _tab = item.$1),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  gradient: active
                      ? const LinearGradient(colors: [AppColors.navy, AppColors.navyMid])
                      : null,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      item.$3,
                      size: 16,
                      color: active ? AppColors.green : AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      item.$2,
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

  Widget _buildEventsTab(FootballMatch match) {
    final events = _detail.events;
    if (events.isEmpty) {
      return FloatingCard(
        padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
        child: Column(
          children: [
            const Icon(Icons.sports_soccer_rounded, size: 36, color: AppColors.textHint),
            const SizedBox(height: 10),
            Text(
              match.isScheduled
                  ? 'Mechi bado haijaanza'
                  : 'Hakuna matukio yaliyorekodiwa bado',
              style: AppTheme.heading(15),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              match.isScheduled
                  ? 'Matukio mubashara ya magoli, kadi na mabadiliko yataonekana hapa mechi ikianza.'
                  : 'Vuta chini kusasisha matukio ya mechi.',
              textAlign: TextAlign.center,
              style: AppTheme.body(12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      );
    }

    return FloatingCard(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      child: Column(
        children: [
          for (var i = 0; i < events.length; i++) ...[
            _eventRow(events[i], match),
            if (i < events.length - 1)
              Divider(
                height: 16,
                thickness: 1,
                color: AppColors.section.withValues(alpha: 0.9),
              ),
          ],
        ],
      ),
    );
  }

  Widget _eventRow(LiveMatchEvent ev, FootballMatch match) {
    if (ev.kind == MatchEventKind.whistle) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            const Expanded(child: Divider(color: AppColors.bgSoft)),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.section,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                [
                  if (ev.minute.isNotEmpty) ev.minute,
                  ev.typeLabel,
                ].join(' · '),
                style: AppTheme.body(11, color: AppColors.navy, weight: FontWeight.w800),
              ),
            ),
            const Expanded(child: Divider(color: AppColors.bgSoft)),
          ],
        ),
      );
    }

    final isHome = ev.isHome;
    final team = isHome ? match.home : match.away;
    final badge = _eventBadge(ev.kind);

    Widget content(CrossAxisAlignment align) {
      final isEnd = align == CrossAxisAlignment.end;
      return Column(
        crossAxisAlignment: align,
        children: [
          Row(
            mainAxisAlignment:
                isEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [
              if (!isEnd) ...[
                badge,
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  ev.playerName.isNotEmpty ? ev.playerName : ev.typeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(
                    13,
                    color: AppColors.textPrimary,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
              if (isEnd) ...[
                const SizedBox(width: 6),
                badge,
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            _eventSubtitle(ev),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: isEnd ? TextAlign.right : TextAlign.left,
            style: AppTheme.body(11, color: AppColors.textSecondary),
          ),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: isHome ? content(CrossAxisAlignment.end) : const SizedBox.shrink(),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: ev.isGoal ? AppColors.green : AppColors.navy,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  ev.minute.isNotEmpty ? ev.minute : "•",
                  style: AppTheme.body(10.5, color: Colors.white, weight: FontWeight.w800),
                ),
              ),
              const SizedBox(height: 4),
              TeamCrest(
                logoUrl: team.effectiveLogoUrl,
                teamName: team.name,
                size: 18,
              ),
            ],
          ),
        ),
        Expanded(
          child: !isHome ? content(CrossAxisAlignment.start) : const SizedBox.shrink(),
        ),
      ],
    );
  }

  String _eventSubtitle(LiveMatchEvent ev) {
    if (ev.kind == MatchEventKind.substitution && ev.secondaryPlayer.isNotEmpty) {
      return 'Ameingia badala ya ${ev.secondaryPlayer}';
    }
    if (ev.isGoal && ev.secondaryPlayer.isNotEmpty) {
      return 'Pasi ya goli: ${ev.secondaryPlayer}';
    }
    switch (ev.kind) {
      case MatchEventKind.goal:
        return 'Goli';
      case MatchEventKind.penaltyGoal:
        return 'Goli la Penalti';
      case MatchEventKind.ownGoal:
        return 'Goli la Kujifunga';
      case MatchEventKind.yellowCard:
        return 'Kadi ya Njano';
      case MatchEventKind.redCard:
        return 'Kadi Nyekundu';
      case MatchEventKind.substitution:
        return 'Mabadiliko';
      default:
        return ev.typeLabel;
    }
  }

  Widget _eventBadge(MatchEventKind kind) {
    switch (kind) {
      case MatchEventKind.goal:
      case MatchEventKind.penaltyGoal:
        return const Icon(Icons.sports_soccer_rounded, size: 16, color: AppColors.green);
      case MatchEventKind.ownGoal:
        return const Icon(Icons.sports_soccer_rounded, size: 16, color: Color(0xFFE53935));
      case MatchEventKind.yellowCard:
        return Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: const Color(0xFFFFC107),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(color: const Color(0xFFE0A800), width: 0.8),
          ),
        );
      case MatchEventKind.redCard:
        return Container(
          width: 11,
          height: 15,
          decoration: BoxDecoration(
            color: const Color(0xFFE53935),
            borderRadius: BorderRadius.circular(2.5),
          ),
        );
      case MatchEventKind.substitution:
        return const Icon(Icons.swap_horiz_rounded, size: 17, color: AppColors.navyMid);
      default:
        return const Icon(Icons.bolt_rounded, size: 15, color: AppColors.textSecondary);
    }
  }

  Widget _buildStatsTab(FootballMatch match) {
    final stats = _detail.stats;
    if (stats.isEmpty) {
      return FloatingCard(
        padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
        child: Column(
          children: [
            const Icon(Icons.bar_chart_rounded, size: 36, color: AppColors.textHint),
            const SizedBox(height: 10),
            Text('Takwimu hazipatikani bado', style: AppTheme.heading(15)),
            const SizedBox(height: 4),
            Text(
              'Takwimu za umiliki wa mpira, mashuti na kona zitaonekana hapa mechi ikianza.',
              textAlign: TextAlign.center,
              style: AppTheme.body(12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      );
    }

    return FloatingCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              TeamCrest(
                logoUrl: match.home.effectiveLogoUrl,
                teamName: match.home.name,
                size: 26,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  match.home.shortName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(12.5, color: AppColors.navy, weight: FontWeight.w800),
                ),
              ),
              Expanded(
                child: Text(
                  match.away.shortName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: AppTheme.body(12.5, color: AppColors.navy, weight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 8),
              TeamCrest(
                logoUrl: match.away.effectiveLogoUrl,
                teamName: match.away.name,
                size: 26,
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...stats.map((s) {
            final total = s.homeNum + s.awayNum;
            final homeFrac = total <= 0 ? 0.5 : (s.homeNum / total).clamp(0.06, 0.94);
            final homeLeads = s.homeNum >= s.awayNum;
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Text(
                        s.homeValue,
                        style: AppTheme.body(
                          13,
                          color: homeLeads ? AppColors.greenDark : AppColors.textPrimary,
                          weight: FontWeight.w800,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          s.label,
                          textAlign: TextAlign.center,
                          style: AppTheme.body(12, color: AppColors.textSecondary),
                        ),
                      ),
                      Text(
                        s.awayValue,
                        style: AppTheme.body(
                          13,
                          color: !homeLeads ? AppColors.navyMid : AppColors.textPrimary,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      height: 7,
                      child: Row(
                        children: [
                          Expanded(
                            flex: (homeFrac * 1000).round(),
                            child: Container(color: AppColors.green),
                          ),
                          const SizedBox(width: 2),
                          Expanded(
                            flex: ((1 - homeFrac) * 1000).round(),
                            child: Container(color: AppColors.navyMid),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildLineupsTab(FootballMatch match) {
    final home = _detail.homeLineup;
    final away = _detail.awayLineup;
    if (home == null && away == null) {
      return FloatingCard(
        padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 20),
        child: Column(
          children: [
            const Icon(Icons.groups_rounded, size: 36, color: AppColors.textHint),
            const SizedBox(height: 10),
            Text('Vikosi havijatangazwa bado', style: AppTheme.heading(15)),
            const SizedBox(height: 4),
            Text(
              'Kikosi cha kwanza na wachezaji wa akiba vitapatikana takriban saa 1 kabla ya mechi.',
              textAlign: TextAlign.center,
              style: AppTheme.body(12.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      );
    }

    final active = _lineupSide == 0 ? (home ?? away!) : (away ?? home!);

    return Column(
      children: [
        if (home != null && away != null)
          Container(
            padding: const EdgeInsets.all(4),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFD6E8F6)),
            ),
            child: Row(
              children: [
                _lineupToggle(0, match.home.shortName, match.home.effectiveLogoUrl, home.formation),
                _lineupToggle(1, match.away.shortName, match.away.effectiveLogoUrl, away.formation),
              ],
            ),
          ),
        FloatingCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  TeamCrest(
                    logoUrl: active.teamLogo.isNotEmpty
                        ? active.teamLogo
                        : (_lineupSide == 0
                            ? match.home.effectiveLogoUrl
                            : match.away.effectiveLogoUrl),
                    teamName: active.teamName,
                    size: 28,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(active.teamName, style: AppTheme.heading(15)),
                  ),
                  if (active.formation.isNotEmpty)
                    GreenBadge(active.formation, color: AppColors.navy),
                ],
              ),
              if (active.starters.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'Kikosi cha Kwanza (${active.starters.length})',
                  style: AppTheme.body(12, color: AppColors.greenDark, weight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                ...active.starters.map(_playerTile),
              ],
              if (active.subs.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'Wachezaji wa Akiba (${active.subs.length})',
                  style: AppTheme.body(12, color: AppColors.textSecondary, weight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                ...active.subs.map(_playerTile),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _lineupToggle(int idx, String name, String logo, String formation) {
    final on = _lineupSide == idx;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _lineupSide = idx),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
          decoration: BoxDecoration(
            color: on ? AppColors.navy : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TeamCrest(logoUrl: logo, teamName: name, size: 20),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  formation.isNotEmpty ? '$name ($formation)' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(
                    12,
                    color: on ? Colors.white : AppColors.textPrimary,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _playerTile(LineupPlayer p) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: p.starter ? AppColors.navy : AppColors.section,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Text(
              p.jersey.isEmpty ? '•' : p.jersey,
              style: AppTheme.body(
                11.5,
                color: p.starter ? Colors.white : AppColors.textPrimary,
                weight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              p.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.body(13, color: AppColors.textPrimary, weight: FontWeight.w700),
            ),
          ),
          if (p.subbedIn)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Icon(Icons.arrow_upward_rounded, size: 15, color: AppColors.green),
            ),
          if (p.subbedOut)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Icon(Icons.arrow_downward_rounded, size: 15, color: Color(0xFFE53935)),
            ),
          if (p.position.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.section,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                p.position,
                style: AppTheme.body(10.5, color: AppColors.textSecondary, weight: FontWeight.w800),
              ),
            ),
        ],
      ),
    );
  }
}
