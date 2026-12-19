import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/radio_station.dart';
import '../services/radio_player_service.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import 'common.dart';

/// Shared station logo avatar with crisp fallback monogram.
class RadioLogoImage extends StatelessWidget {
  final RadioStation station;
  final double size;
  final double radius;

  const RadioLogoImage({
    super.key,
    required this.station,
    required this.size,
    this.radius = 14,
  });

  @override
  Widget build(BuildContext context) {
    final initials = station.name
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w[0].toUpperCase())
        .join();

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        color: AppColors.section,
        child: station.logoUrl.isEmpty
            ? _fallback(initials)
            : CachedNetworkImage(
                imageUrl: station.logoUrl,
                fit: BoxFit.cover,
                fadeInDuration: const Duration(milliseconds: 180),
                placeholder: (_, __) => _fallback(initials),
                errorWidget: (_, __, ___) => _fallback(initials),
              ),
      ),
    );
  }

  Widget _fallback(String initials) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.navy, AppColors.navyMid],
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        initials.isEmpty ? 'FM' : initials,
        style: AppTheme.heading(size * 0.28, color: Colors.white),
      ),
    );
  }
}

/// Floating glass mini-player shown above the bottom nav bar while a radio
/// station is active. Tapping expands the full player sheet.
class RadioMiniPlayer extends StatelessWidget {
  final EdgeInsetsGeometry? margin;

  const RadioMiniPlayer({super.key, this.margin});

  @override
  Widget build(BuildContext context) {
    final radio = context.watch<RadioPlayerService>();
    final station = radio.currentStation;
    if (station == null) return const SizedBox.shrink();

    final r = R.of(context);
    final playing = radio.isPlaying;
    final buffering = radio.isBuffering;
    final err = radio.errorMessage;

    return Padding(
      padding: margin ?? EdgeInsets.symmetric(horizontal: r.pageGutter),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: r.isTablet ? 520 : 440),
          child: GestureDetector(
            onTap: () => RadioPlayerSheet.show(context),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(22),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        AppColors.navy.withValues(alpha: 0.94),
                        AppColors.navyMid.withValues(alpha: 0.92),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: AppColors.green.withValues(alpha: 0.45),
                      width: 1.1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.navy.withValues(alpha: 0.28),
                        blurRadius: 22,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          RadioLogoImage(station: station, size: 44, radius: 12),
                          if (playing)
                            Positioned(
                              right: 2,
                              bottom: 2,
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  color: AppColors.navy.withValues(alpha: 0.85),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const PulseDot(size: 7),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    station.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.body(
                                      13.5,
                                      color: Colors.white,
                                      weight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                if (playing) ...[
                                  const SizedBox(width: 6),
                                  const Equalizer(height: 12),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              err ??
                                  (buffering
                                      ? 'Inaunganisha matangazo…'
                                      : (station.meta.isNotEmpty
                                          ? station.meta
                                          : 'Matangazo Mubashara · Tanzania')),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.body(
                                11,
                                color: err != null
                                    ? const Color(0xFFFFB4B4)
                                    : Colors.white.withValues(alpha: 0.72),
                                weight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      _MiniControlBtn(
                        onTap: radio.togglePlayPause,
                        filled: true,
                        child: buffering
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 22,
                              ),
                      ),
                      const SizedBox(width: 6),
                      _MiniControlBtn(
                        onTap: radio.stop,
                        child: Icon(
                          Icons.close_rounded,
                          color: Colors.white.withValues(alpha: 0.8),
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniControlBtn extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;
  final bool filled;

  const _MiniControlBtn({
    required this.onTap,
    required this.child,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: filled ? AppColors.green : Colors.white.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(width: 36, height: 36, child: Center(child: child)),
      ),
    );
  }
}

/// Expanded full-controls Now Playing sheet for Tanzania Radio.
class RadioPlayerSheet extends StatelessWidget {
  const RadioPlayerSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const RadioPlayerSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final radio = context.watch<RadioPlayerService>();
    final station = radio.currentStation;
    if (station == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      });
      return const SizedBox.shrink();
    }

    final fav = radio.isFavorite(station.id);
    final playing = radio.isPlaying;
    final buffering = radio.isBuffering;
    final err = radio.errorMessage;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [AppColors.bgHighlight, AppColors.bg],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      padding: EdgeInsets.fromLTRB(22, 12, 22, 22 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: AppColors.textHint.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: playing
                      ? AppColors.green.withValues(alpha: 0.14)
                      : AppColors.section,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (playing) ...[
                      const PulseDot(size: 7),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      buffering
                          ? 'INAUNGANISHA…'
                          : (playing ? 'HEWANI MUBASHARA' : 'IMESIMAMA'),
                      style: AppTheme.body(
                        10.5,
                        color: playing ? AppColors.greenDark : AppColors.textSecondary,
                        weight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              IconButton(
                onPressed: () => radio.toggleFavorite(station.id),
                icon: Icon(
                  fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  color: fav ? const Color(0xFFE53935) : AppColors.navy,
                ),
                tooltip: fav ? 'Ondoa kwenye vipendwa' : 'Ongeza kwenye vipendwa',
              ),
              IconButton(
                onPressed: () {
                  radio.stop();
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.close_rounded, color: AppColors.navy),
                tooltip: 'Funga redio',
              ),
            ],
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: playing
                    ? AppColors.green.withValues(alpha: 0.55)
                    : AppColors.bgSoft,
                width: 2,
              ),
              boxShadow: AppColors.shadow(blur: 32, y: 16, opacity: 0.18),
            ),
            child: RadioLogoImage(station: station, size: 154, radius: 22),
          ),
          const SizedBox(height: 20),
          Text(
            station.name,
            textAlign: TextAlign.center,
            style: AppTheme.heading(22),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.radio_rounded, size: 15, color: AppColors.green),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  station.meta.isNotEmpty ? station.meta : 'Tanzania Online Radio',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(13.5, color: AppColors.textSecondary),
                ),
              ),
              if (playing) ...[
                const SizedBox(width: 8),
                const Equalizer(height: 14),
              ],
            ],
          ),
          if (err != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF1F1),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFFFCDD2)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_rounded, size: 18, color: Color(0xFFD32F2F)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      err,
                      style: AppTheme.body(12, color: const Color(0xFFB71C1C)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _CircleAction(
                icon: Icons.skip_previous_rounded,
                size: 52,
                onTap: () => radio.playRelative(radio.stations, -1),
              ),
              const SizedBox(width: 22),
              GestureDetector(
                onTap: radio.togglePlayPause,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppColors.green, AppColors.greenDark],
                    ),
                    shape: BoxShape.circle,
                    boxShadow: AppColors.greenGlow(),
                  ),
                  child: Center(
                    child: buffering
                        ? const SizedBox(
                            width: 28,
                            height: 28,
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              color: Colors.white,
                            ),
                          )
                        : Icon(
                            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 38,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 22),
              _CircleAction(
                icon: Icons.skip_next_rounded,
                size: 52,
                onTap: () => radio.playRelative(radio.stations, 1),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              boxShadow: AppColors.shadow(blur: 18, y: 8, opacity: 0.08),
            ),
            child: Row(
              children: [
                Icon(
                  radio.volume <= 0.01
                      ? Icons.volume_off_rounded
                      : Icons.volume_down_rounded,
                  color: AppColors.textSecondary,
                  size: 20,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: AppColors.green,
                      inactiveTrackColor: AppColors.bgSoft,
                      thumbColor: AppColors.navy,
                      overlayColor: AppColors.green.withValues(alpha: 0.14),
                      trackHeight: 4,
                    ),
                    child: Slider(
                      value: radio.volume,
                      onChanged: radio.setVolume,
                    ),
                  ),
                ),
                const Icon(
                  Icons.volume_up_rounded,
                  color: AppColors.navy,
                  size: 20,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CircleAction extends StatelessWidget {
  final IconData icon;
  final double size;
  final VoidCallback onTap;

  const _CircleAction({
    required this.icon,
    required this.size,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 0,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.bgSoft, width: 1.5),
            boxShadow: AppColors.shadow(blur: 16, y: 8, opacity: 0.1),
          ),
          child: Icon(icon, color: AppColors.navy, size: 28),
        ),
      ),
    );
  }
}
