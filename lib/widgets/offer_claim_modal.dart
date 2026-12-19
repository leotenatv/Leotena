import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import 'common.dart';

/// Professional popup modal shown on app open when admin has published free
/// limited-slot offers (e.g. 400 free slots). Displays live remaining slots,
/// real-time expiry countdown, multi-offer navigation, and one-tap claiming.
class OfferClaimModal extends StatefulWidget {
  /// Optional initial offers list (defaults to [AppState.claimableOffers]).
  final List<FreeOffer>? initialOffers;

  const OfferClaimModal({super.key, this.initialOffers});

  static Future<void> show(BuildContext context, {List<FreeOffer>? offers}) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'free-offer-modal',
      barrierColor: const Color(0xA606122A),
      transitionDuration: const Duration(milliseconds: 360),
      pageBuilder: (_, __, ___) => OfferClaimModal(initialOffers: offers),
      transitionBuilder: (_, anim, __, child) {
        final fade = CurvedAnimation(parent: anim, curve: Curves.easeOut);
        final scale = CurvedAnimation(parent: anim, curve: Curves.easeOutBack);
        return FadeTransition(
          opacity: fade,
          child: ScaleTransition(
            scale: Tween(begin: 0.9, end: 1.0).animate(scale),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<OfferClaimModal> createState() => _OfferClaimModalState();
}

class _OfferClaimModalState extends State<OfferClaimModal>
    with SingleTickerProviderStateMixin {
  Timer? _countdownTimer;
  Timer? _syncTimer;
  late final AnimationController _floatCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2200),
  )..repeat(reverse: true);

  int _index = 0;
  bool _claiming = false;
  String? _error;
  OfferClaimResult? _claimedResult;

  @override
  void initState() {
    super.initState();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    // Quietly refresh remaining slots every 12s while modal is open.
    _syncTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!mounted || _claimedResult != null) return;
      context.read<AppState>().refreshOffers();
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _syncTimer?.cancel();
    _floatCtrl.dispose();
    super.dispose();
  }

  List<FreeOffer> _resolveOffers(AppState state) {
    final live = state.claimableOffers;
    if (live.isNotEmpty) return live;
    return widget.initialOffers ?? const [];
  }

  Future<void> _claim(FreeOffer offer) async {
    if (_claiming) return;
    setState(() {
      _claiming = true;
      _error = null;
    });
    final result = await context.read<AppState>().claimOffer(offer);
    if (!mounted) return;
    if (result.success) {
      setState(() {
        _claiming = false;
        _claimedResult = result;
      });
    } else {
      setState(() {
        _claiming = false;
        _error = result.message;
      });
    }
  }

  String _formatEatExpiry(DateTime dt) {
    final eat = dt.toUtc().add(const Duration(hours: 3));
    const months = [
      'Jan', 'Feb', 'Mac', 'Apr', 'Mei', 'Jun',
      'Jul', 'Ago', 'Sep', 'Okt', 'Nov', 'Des',
    ];
    final hh = eat.hour.toString().padLeft(2, '0');
    final mm = eat.minute.toString().padLeft(2, '0');
    return '${eat.day} ${months[eat.month - 1]} ${eat.year} · $hh:$mm EAT';
  }

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    final state = context.watch<AppState>();
    final offers = _resolveOffers(state);
    final maxW = r.isTablet ? 440.0 : 390.0;

    if (_claimedResult != null) {
      return _modalFrame(
        maxWidth: maxW,
        child: _buildSuccessCard(_claimedResult!),
      );
    }

    if (offers.isEmpty) {
      return _modalFrame(
        maxWidth: maxW,
        child: _buildEmptyCard(),
      );
    }

    final safeIdx = _index.clamp(0, offers.length - 1);
    final offer = offers[safeIdx];

    return _modalFrame(
      maxWidth: maxW,
      child: _buildOfferCard(offer, offers.length, safeIdx),
    );
  }

  Widget _modalFrame({required double maxWidth, required Widget child}) {
    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Material(
              color: Colors.transparent,
              child: SingleChildScrollView(child: child),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOfferCard(FreeOffer offer, int totalOffers, int idx) {
    final remaining = offer.remainingTime;
    final days = remaining.inDays;
    final hours = remaining.inHours % 24;
    final mins = remaining.inMinutes % 60;
    final secs = remaining.inSeconds % 60;
    final expired = offer.isExpired;
    final soldOut = offer.isSoldOut;
    final urgent = !soldOut &&
        (offer.remainingFraction <= 0.2 || offer.remainingSlots <= 25);

    return Container(
      decoration: BoxDecoration(
        color: AppColors.bgHighlight,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(
          color: AppColors.green.withValues(alpha: 0.35),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.navyDeep.withValues(alpha: 0.45),
            blurRadius: 42,
            offset: const Offset(0, 22),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(29),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Hero Banner Header ────────────────────────────────────
            Container(
              padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [AppColors.navyDeep, AppColors.navy, AppColors.navyMid],
                ),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: AppColors.green.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: AppColors.green.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const PulseDot(size: 7),
                            const SizedBox(width: 6),
                            Text(
                              'OFA MAALUM BURE',
                              style: AppTheme.body(
                                10.5,
                                color: const Color(0xFF7CFFB8),
                                weight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      if (totalOffers > 1)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${idx + 1} / $totalOffers',
                              style: AppTheme.body(
                                10.5,
                                color: Colors.white,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      GestureDetector(
                        onTap: () => Navigator.of(context).pop(),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.close_rounded,
                            color: Colors.white,
                            size: 19,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  AnimatedBuilder(
                    animation: _floatCtrl,
                    builder: (_, child) => Transform.translate(
                      offset: Offset(0, -4 * _floatCtrl.value),
                      child: child,
                    ),
                    child: Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [AppColors.green, AppColors.greenDark],
                        ),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.green.withValues(alpha: 0.55),
                            blurRadius: 20,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.card_giftcard_rounded,
                        color: Colors.white,
                        size: 32,
                      ),
                    ),
                  ),
                  const SizedBox(height: 11),
                  Text(
                    offer.title,
                    textAlign: TextAlign.center,
                    style: AppTheme.heading(21, color: Colors.white),
                  ),
                  if (offer.description.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      offer.description,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.body(
                        13,
                        color: Colors.white.withValues(alpha: 0.8),
                        weight: FontWeight.w500,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.live_tv_rounded,
                          size: 15,
                          color: Color(0xFF7CFFB8),
                        ),
                        const SizedBox(width: 7),
                        Text(
                          'Chaneli Zote BURE · ${offer.displayDuration}',
                          style: AppTheme.body(
                            12.5,
                            color: Colors.white,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ── Body: Remaining Slots + Live Expiry Countdown + CTA ──
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Remaining slots card
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: urgent
                            ? const Color(0xFFFFB74D)
                            : const Color(0xFFD6E8F6),
                        width: 1.2,
                      ),
                      boxShadow: AppColors.shadow(blur: 16, y: 8, opacity: 0.08),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.local_fire_department_rounded,
                              size: 18,
                              color: urgent ? const Color(0xFFE65100) : AppColors.green,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Nafasi Zilizobaki',
                              style: AppTheme.body(
                                12.5,
                                color: AppColors.textSecondary,
                                weight: FontWeight.w700,
                              ),
                            ),
                            const Spacer(),
                            if (urgent)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFF3E0),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Zinakaribia kuisha!',
                                  style: AppTheme.body(
                                    10,
                                    color: const Color(0xFFE65100),
                                    weight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Text(
                              '${offer.remainingSlots}',
                              style: AppTheme.heading(
                                28,
                                color: soldOut
                                    ? const Color(0xFFD32F2F)
                                    : (urgent ? const Color(0xFFE65100) : AppColors.greenDark),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '/ ${offer.totalSlots} ofa zimebaki',
                              style: AppTheme.body(
                                13,
                                color: AppColors.textSecondary,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: offer.remainingFraction,
                            minHeight: 8,
                            backgroundColor: AppColors.section,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              urgent ? const Color(0xFFF59E0B) : AppColors.green,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Watu ${offer.claimedCount} tayari wamechukua ofa hii',
                          style: AppTheme.body(11, color: AppColors.textHint, weight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Live expiry countdown card
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xFFD6E8F6)),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.timer_outlined,
                              size: 15,
                              color: AppColors.navyMid,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              expired
                                  ? 'MUDA WA OFA UMEISHA'
                                  : 'OFA INAISHA BAADA YA',
                              style: AppTheme.body(
                                10.5,
                                color: expired ? const Color(0xFFD32F2F) : AppColors.navyMid,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (days > 0) ...[
                              _CountdownTile(value: days, label: 'SIKU'),
                              _countdownColon(),
                            ],
                            _CountdownTile(value: hours, label: 'SAA'),
                            _countdownColon(),
                            _CountdownTile(value: mins, label: 'DAK'),
                            _countdownColon(),
                            _CountdownTile(value: secs, label: 'SEK', accent: true),
                          ],
                        ),
                      ],
                    ),
                  ),

                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF1F1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFFFCDD2)),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            size: 17,
                            color: Color(0xFFD32F2F),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _error!,
                              style: AppTheme.body(
                                12,
                                color: const Color(0xFFB71C1C),
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 16),

                  // Claim CTA button
                  GestureDetector(
                    onTap: (_claiming || expired || soldOut) ? null : () => _claim(offer),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(vertical: 15),
                      decoration: BoxDecoration(
                        gradient: (expired || soldOut)
                            ? null
                            : const LinearGradient(
                                colors: [AppColors.green, AppColors.greenDark],
                              ),
                        color: (expired || soldOut) ? AppColors.section : null,
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: (expired || soldOut) ? null : AppColors.greenGlow(),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_claiming)
                            const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: Colors.white,
                              ),
                            )
                          else ...[
                            Icon(
                              (expired || soldOut)
                                  ? Icons.lock_clock_rounded
                                  : Icons.bolt_rounded,
                              color: (expired || soldOut)
                                  ? AppColors.textSecondary
                                  : Colors.white,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              soldOut
                                  ? 'Nafasi Zote Zimekwisha'
                                  : (expired ? 'Muda wa Ofa Umeisha' : 'Dai Ofa Bure Sasa'),
                              style: AppTheme.body(
                                15,
                                color: (expired || soldOut)
                                    ? AppColors.textSecondary
                                    : Colors.white,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // Multi-offer switcher + Later button
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (totalOffers > 1)
                        IconButton(
                          onPressed: idx > 0
                              ? () => setState(() {
                                    _index = idx - 1;
                                    _error = null;
                                  })
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded),
                          color: AppColors.navy,
                        ),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(
                          'Baadaye',
                          style: AppTheme.body(
                            13,
                            color: AppColors.textSecondary,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (totalOffers > 1)
                        IconButton(
                          onPressed: idx < totalOffers - 1
                              ? () => setState(() {
                                    _index = idx + 1;
                                    _error = null;
                                  })
                              : null,
                          icon: const Icon(Icons.chevron_right_rounded),
                          color: AppColors.navy,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _countdownColon() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(5, 0, 5, 14),
      child: Text(
        ':',
        style: AppTheme.heading(20, color: AppColors.green),
      ),
    );
  }

  Widget _buildSuccessCard(OfferClaimResult result) {
    final grantedUntil = result.grantedUntil;
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 28, 22, 22),
      decoration: BoxDecoration(
        color: AppColors.bgHighlight,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(
          color: AppColors.green.withValues(alpha: 0.45),
          width: 1.8,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.navyDeep.withValues(alpha: 0.4),
            blurRadius: 40,
            offset: const Offset(0, 20),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [AppColors.green, AppColors.greenDark],
              ),
              shape: BoxShape.circle,
              boxShadow: AppColors.greenGlow(),
            ),
            child: const Icon(Icons.verified_rounded, color: Colors.white, size: 44),
          ),
          const SizedBox(height: 18),
          Text(
            'Hongera! Ofa Imefanikiwa',
            textAlign: TextAlign.center,
            style: AppTheme.heading(21),
          ),
          const SizedBox(height: 8),
          Text(
            result.message,
            textAlign: TextAlign.center,
            style: AppTheme.body(14, color: AppColors.textSecondary),
          ),
          if (grantedUntil != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.section,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.schedule_rounded, size: 16, color: AppColors.greenDark),
                  const SizedBox(width: 7),
                  Text(
                    'Hadi ${_formatEatExpiry(grantedUntil)}',
                    style: AppTheme.body(
                      12.5,
                      color: AppColors.navy,
                      weight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 22),
          PrimaryButton(
            label: 'Anza Kutazama Sasa',
            icon: Icons.play_arrow_rounded,
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyCard() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.bgHighlight,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.card_giftcard_rounded, size: 42, color: AppColors.textHint),
          const SizedBox(height: 12),
          Text('Ofa zote zimekwisha kwa sasa', style: AppTheme.heading(16)),
          const SizedBox(height: 16),
          PrimaryButton(
            label: 'Sawa',
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

class _CountdownTile extends StatelessWidget {
  final int value;
  final String label;
  final bool accent;

  const _CountdownTile({
    required this.value,
    required this.label,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          width: 52,
          height: 46,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: accent
                  ? const [AppColors.green, AppColors.greenDark]
                  : const [AppColors.navy, AppColors.navyMid],
            ),
            borderRadius: BorderRadius.circular(13),
            boxShadow: [
              BoxShadow(
                color: (accent ? AppColors.green : AppColors.navy)
                    .withValues(alpha: 0.25),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Text(
            value.toString().padLeft(2, '0'),
            style: AppTheme.heading(20, color: Colors.white),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: AppTheme.body(9.5, color: AppColors.textSecondary, weight: FontWeight.w800),
        ),
      ],
    );
  }
}

/// Compact floating banner shown on HomeScreen whenever active unclaimed offers
/// exist, allowing the user to reopen the claim popup anytime if they closed it.
class OfferHomeBanner extends StatefulWidget {
  const OfferHomeBanner({super.key});

  @override
  State<OfferHomeBanner> createState() => _OfferHomeBannerState();
}

class _OfferHomeBannerState extends State<OfferHomeBanner> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _compactCountdown(Duration d) {
    if (d <= Duration.zero) return '00:00:00';
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final offers = context.watch<AppState>().claimableOffers;
    if (offers.isEmpty) return const SizedBox.shrink();

    final offer = offers.first;
    final r = R.of(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, 14),
      child: GestureDetector(
        onTap: () => OfferClaimModal.show(context),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.navyDeep, AppColors.navyMid],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: AppColors.green.withValues(alpha: 0.55),
              width: 1.2,
            ),
            boxShadow: AppColors.shadow(blur: 20, y: 10, opacity: 0.2),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [AppColors.green, AppColors.greenDark],
                  ),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Icon(
                  Icons.card_giftcard_rounded,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const PulseDot(size: 6),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            offer.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.body(
                              13,
                              color: Colors.white,
                              weight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${offer.remainingSlots}/${offer.totalSlots} zimebaki · ${_compactCountdown(offer.remainingTime)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.body(
                        11,
                        color: const Color(0xFF7CFFB8),
                        weight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.green,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  'Dai Bure',
                  style: AppTheme.body(11.5, color: Colors.white, weight: FontWeight.w800),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
