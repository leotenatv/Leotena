import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/radio_station.dart';
import '../services/radio_player_service.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/common.dart';
import '../widgets/radio_mini_player.dart';

/// Tanzania Radio directory tab — lists ALL stations from radio-tanzania.com
/// in a crisp 3-per-row grid with instant live streaming, city filters, search,
/// and saved favorites.
class RadioScreen extends StatefulWidget {
  /// Set to true when hosted outside RootShell (e.g. DesktopShell) so the
  /// inline mini-player renders at the bottom of this view.
  final bool showInlineMiniPlayer;

  const RadioScreen({super.key, this.showInlineMiniPlayer = false});

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  final _searchCtrl = TextEditingController();
  String _selectedFilter = 'zote'; // 'zote', 'vipendwa', or city name

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<String> _buildCities(List<RadioStation> stations) {
    final counts = <String, int>{};
    for (final s in stations) {
      final c = s.city;
      if (c.isNotEmpty) {
        counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => e.key).toList();
  }

  List<RadioStation> _filteredStations(RadioPlayerService radio) {
    final q = _searchCtrl.text.trim().toLowerCase();
    return radio.stations.where((s) {
      if (_selectedFilter == 'vipendwa' && !radio.isFavorite(s.id)) {
        return false;
      }
      if (_selectedFilter != 'zote' &&
          _selectedFilter != 'vipendwa' &&
          s.city.toLowerCase() != _selectedFilter.toLowerCase()) {
        return false;
      }
      if (q.isEmpty) return true;
      return s.name.toLowerCase().contains(q) ||
          s.meta.toLowerCase().contains(q);
    }).toList();
  }

  void _onTapStation(RadioPlayerService radio, RadioStation station) {
    if (radio.isStationActive(station.id)) {
      if (radio.isPlaying) {
        RadioPlayerSheet.show(context);
      } else {
        radio.playStation(station);
      }
    } else {
      radio.playStation(station);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    final radio = context.watch<RadioPlayerService>();
    final allStations = radio.stations;
    final filtered = _filteredStations(radio);
    final cities = _buildCities(allStations);
    final hasMiniPlayer = radio.currentStation != null;

    final bottomPad = widget.showInlineMiniPlayer
        ? (hasMiniPlayer ? 92.0 : 24.0)
        : (r.bottomNavClearance + (hasMiniPlayer ? 76.0 : 12.0));

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.bgSoft, AppColors.bg],
          stops: [0, 0.32],
        ),
      ),
      child: Stack(
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: r.maxContentWidth),
              child: RefreshIndicator(
                color: AppColors.green,
                onRefresh: radio.refreshCatalog,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          r.pageGutter,
                          r.topContent,
                          r.pageGutter,
                          12,
                        ),
                        child: _buildHeader(r, radio, allStations.length, filtered.length),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 12),
                        child: _buildSearchBar(r),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 38,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.symmetric(horizontal: r.pageGutter),
                          children: [
                            _filterPill(
                              key: 'zote',
                              label: 'Zote (${allStations.length})',
                              icon: Icons.radio_rounded,
                            ),
                            const SizedBox(width: 8),
                            _filterPill(
                              key: 'vipendwa',
                              label: 'Vipendwa (${radio.favoriteIds.length})',
                              icon: Icons.favorite_rounded,
                            ),
                            ...cities.map(
                              (city) => Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: _filterPill(key: city, label: city),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SliverToBoxAdapter(child: SizedBox(height: 14)),
                    if (filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(r.pageGutter, 36, r.pageGutter, bottomPad),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 64,
                                height: 64,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(22),
                                  boxShadow: AppColors.shadow(blur: 18, y: 8, opacity: 0.1),
                                ),
                                child: const Icon(
                                  Icons.radio_rounded,
                                  size: 32,
                                  color: AppColors.textHint,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                _selectedFilter == 'vipendwa'
                                    ? 'Bado hujaongeza redio pendwa'
                                    : 'Hakuna redio iliyopatikana',
                                style: AppTheme.heading(15),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _selectedFilter == 'vipendwa'
                                    ? 'Bofya alama ya moyo kwenye redio unayopenda.'
                                    : 'Jaribu jina jingine au mji mwingine.',
                                textAlign: TextAlign.center,
                                style: AppTheme.body(12.5, color: AppColors.textSecondary),
                              ),
                            ],
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, bottomPad),
                        sliver: SliverGrid(
                          delegate: SliverChildBuilderDelegate(
                            (context, index) {
                              final station = filtered[index];
                              final active = radio.isStationActive(station.id);
                              return _RadioGridCard(
                                station: station,
                                active: active,
                                playing: active && radio.isPlaying,
                                buffering: active && radio.isBuffering,
                                favorite: radio.isFavorite(station.id),
                                onTap: () => _onTapStation(radio, station),
                                onToggleFav: () => radio.toggleFavorite(station.id),
                              );
                            },
                            childCount: filtered.length,
                          ),
                          // Strictly 3 radio stations per row.
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: r.isCompact ? 8 : 11,
                            mainAxisSpacing: r.isCompact ? 10 : 13,
                            childAspectRatio: r.isCompact ? 0.72 : 0.76,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.showInlineMiniPlayer && hasMiniPlayer)
            const Positioned(
              left: 0,
              right: 0,
              bottom: 14,
              child: RadioMiniPlayer(),
            ),
        ],
      ),
    );
  }

  Widget _buildHeader(R r, RadioPlayerService radio, int totalCount, int shownCount) {
    final isFiltered = _selectedFilter != 'zote' || _searchCtrl.text.trim().isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('Redio', style: AppTheme.heading(r.sp(26))),
                  const SizedBox(width: 9),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.navy,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      isFiltered ? '$shownCount / $totalCount' : '$totalCount Vituo',
                      style: AppTheme.body(10.5, color: Colors.white, weight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                'Redio zote za Tanzania mubashara (FM & Mtandao)',
                style: AppTheme.body(r.sp(12.5), color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: radio.refreshCatalog,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: AppColors.shadow(blur: 16, y: 6, opacity: 0.1),
            ),
            child: radio.isRefreshing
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

  Widget _buildSearchBar(R r) {
    final hasText = _searchCtrl.text.isNotEmpty;
    return Container(
      height: 46,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFD6E8F6)),
        boxShadow: AppColors.shadow(blur: 18, y: 8, opacity: 0.08),
      ),
      child: Row(
        children: [
          const SizedBox(width: 14),
          const Icon(Icons.search_rounded, color: AppColors.textHint, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              style: AppTheme.body(13.5, color: AppColors.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: 'Tafuta redio, mji au FM…',
                hintStyle: AppTheme.body(13, color: AppColors.textHint, weight: FontWeight.w500),
              ),
            ),
          ),
          if (hasText)
            IconButton(
              onPressed: () {
                _searchCtrl.clear();
                setState(() {});
              },
              icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }

  Widget _filterPill({required String key, required String label, IconData? icon}) {
    final active = _selectedFilter == key;
    return GestureDetector(
      onTap: () => setState(() => _selectedFilter = key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: active
              ? const LinearGradient(colors: [AppColors.navy, AppColors.navyMid])
              : null,
          color: active ? null : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active ? Colors.transparent : const Color(0xFFD6E8F6),
          ),
          boxShadow: active
              ? AppColors.shadow(blur: 14, y: 6, opacity: 0.16)
              : AppColors.shadow(blur: 10, y: 4, opacity: 0.06),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 14,
                color: active
                    ? (key == 'vipendwa' ? const Color(0xFFFF7A7A) : AppColors.green)
                    : (key == 'vipendwa' ? const Color(0xFFE53935) : AppColors.textSecondary),
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: AppTheme.body(
                12,
                color: active ? Colors.white : AppColors.textPrimary,
                weight: active ? FontWeight.w800 : FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RadioGridCard extends StatelessWidget {
  final RadioStation station;
  final bool active;
  final bool playing;
  final bool buffering;
  final bool favorite;
  final VoidCallback onTap;
  final VoidCallback onToggleFav;

  const _RadioGridCard({
    required this.station,
    required this.active,
    required this.playing,
    required this.buffering,
    required this.favorite,
    required this.onTap,
    required this.onToggleFav,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.fromLTRB(7, 7, 7, 8),
        decoration: BoxDecoration(
          color: active ? AppColors.bgHighlight : Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: active ? AppColors.green : const Color(0xFFE1EFFA),
            width: active ? 1.8 : 1.0,
          ),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: AppColors.green.withValues(alpha: 0.24),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : AppColors.shadow(blur: 16, y: 8, opacity: 0.1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final side = constraints.biggest.shortestSide;
                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      RadioLogoImage(
                        station: station,
                        size: side,
                        radius: 13,
                      ),
                      if (active)
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              width: side,
                              height: side,
                              decoration: BoxDecoration(
                                color: AppColors.navy.withValues(alpha: 0.48),
                                borderRadius: BorderRadius.circular(13),
                              ),
                              alignment: Alignment.center,
                              child: buffering
                                  ? const SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.5,
                                        color: Colors.white,
                                      ),
                                    )
                                  : playing
                                      ? Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: AppColors.navy.withValues(alpha: 0.85),
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                          child: const Equalizer(height: 15),
                                        )
                                      : const Icon(
                                          Icons.play_circle_filled_rounded,
                                          color: AppColors.green,
                                          size: 32,
                                        ),
                            ),
                          ),
                        ),
                      Positioned(
                        top: 3,
                        right: 3,
                        child: GestureDetector(
                          onTap: onToggleFav,
                          behavior: HitTestBehavior.opaque,
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.9),
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.navy.withValues(alpha: 0.14),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Icon(
                              favorite
                                  ? Icons.favorite_rounded
                                  : Icons.favorite_border_rounded,
                              size: 13.5,
                              color: favorite
                                  ? const Color(0xFFE53935)
                                  : AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      if (station.frequency.isNotEmpty)
                        Positioned(
                          left: 3,
                          bottom: 3,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.navy.withValues(alpha: 0.82),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              station.frequency.replaceAll(' FM', ''),
                              style: AppTheme.body(
                                8.5,
                                color: Colors.white,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            Text(
              station.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTheme.body(
                11.5,
                color: active ? AppColors.greenDark : AppColors.textPrimary,
                weight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              station.city.isNotEmpty ? station.city : 'Tanzania',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: AppTheme.body(
                9.5,
                color: AppColors.textHint,
                weight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
