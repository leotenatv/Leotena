import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';

/// Displays subscription packages in a clean, tactile 2-per-row card grid.
///
/// Used in both [PaymentSheet] and [PremiumLockModal] so pricing looks
/// consistent, compact, and scannable everywhere.
class PackagePriceGrid extends StatelessWidget {
  final List<SubscriptionPackage> packages;
  final String selectedId;
  final ValueChanged<SubscriptionPackage> onSelect;

  /// Set true when embedded inside a scrollable parent (e.g. PaymentSheet).
  final bool shrinkWrap;

  /// Slightly denser spacing/typography for the carousel modal card.
  final bool compact;

  const PackagePriceGrid({
    super.key,
    required this.packages,
    required this.selectedId,
    required this.onSelect,
    this.shrinkWrap = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (packages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(
          'Hakuna vifurushi kwa sasa.',
          textAlign: TextAlign.center,
          style: AppTheme.body(13, color: AppColors.textHint),
        ),
      );
    }

    return GridView.builder(
      shrinkWrap: shrinkWrap,
      physics: shrinkWrap
          ? const NeverScrollableScrollPhysics()
          : const BouncingScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: packages.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        crossAxisSpacing: compact ? 8 : 10,
        mainAxisSpacing: compact ? 8 : 10,
        childAspectRatio: compact ? 1.12 : 1.18,
      ),
      itemBuilder: (_, index) {
        final pkg = packages[index];
        final selected = pkg.id == selectedId;
        return _PackageCard(
          pkg: pkg,
          selected: selected,
          compact: compact,
          onTap: () => onSelect(pkg),
        );
      },
    );
  }
}

class _PackageCard extends StatefulWidget {
  final SubscriptionPackage pkg;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  const _PackageCard({
    required this.pkg,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  @override
  State<_PackageCard> createState() => _PackageCardState();
}

class _PackageCardState extends State<_PackageCard> {
  double _scale = 1.0;

  @override
  Widget build(BuildContext context) {
    final pkg = widget.pkg;
    final on = widget.selected;
    final compact = widget.compact;

    return GestureDetector(
      onTapDown: (_) => setState(() => _scale = 0.96),
      onTapUp: (_) => setState(() => _scale = 1.0),
      onTapCancel: () => setState(() => _scale = 1.0),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _scale,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.fromLTRB(
            compact ? 10 : 12,
            compact ? 10 : 12,
            compact ? 10 : 12,
            compact ? 10 : 11,
          ),
          decoration: BoxDecoration(
            gradient: on
                ? const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [AppColors.navy, AppColors.navyMid],
                  )
                : null,
            color: on ? null : Colors.white,
            borderRadius: BorderRadius.circular(compact ? 16 : 19),
            border: Border.all(
              color: on
                  ? AppColors.green
                  : (pkg.popular
                      ? AppColors.green.withValues(alpha: 0.45)
                      : const Color(0xFFD5E7F6)),
              width: on ? 2.0 : 1.2,
            ),
            boxShadow: on
                ? [
                    BoxShadow(
                      color: AppColors.navy.withValues(alpha: 0.24),
                      blurRadius: 16,
                      offset: const Offset(0, 8),
                    ),
                    BoxShadow(
                      color: AppColors.green.withValues(alpha: 0.22),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : AppColors.shadow(blur: 14, y: 6, opacity: 0.08),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top badge row + radio check indicator
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: pkg.popular
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.green,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                'MAARUFU',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.body(
                                  compact ? 8.5 : 9,
                                  color: Colors.white,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            )
                          : Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: on
                                    ? Colors.white.withValues(alpha: 0.14)
                                    : AppColors.section,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                'Siku ${pkg.days}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.body(
                                  compact ? 9 : 9.5,
                                  color: on
                                      ? const Color(0xFF7CFFB8)
                                      : AppColors.navyMid,
                                  weight: FontWeight.w800,
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: compact ? 19 : 21,
                    height: compact ? 19 : 21,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: on ? AppColors.green : Colors.transparent,
                      border: Border.all(
                        color: on ? AppColors.green : const Color(0xFFC5DCF0),
                        width: 1.8,
                      ),
                    ),
                    child: on
                        ? Icon(
                            Icons.check_rounded,
                            color: Colors.white,
                            size: compact ? 12 : 13,
                          )
                        : null,
                  ),
                ],
              ),
              const Spacer(),
              // Package title
              Text(
                pkg.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.body(
                  compact ? 12.5 : 13.5,
                  color: on ? Colors.white : AppColors.textPrimary,
                  weight: FontWeight.w800,
                ),
              ),
              SizedBox(height: compact ? 2 : 3),
              // Price prominence
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      'TSh ',
                      style: AppTheme.body(
                        compact ? 10 : 11,
                        color: on
                            ? const Color(0xFF7CFFB8)
                            : AppColors.greenDark,
                        weight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      pkg.price,
                      style: AppTheme.heading(
                        compact ? 16.5 : 18.5,
                        color: on ? Colors.white : AppColors.navy,
                      ),
                    ),
                  ],
                ),
              ),
              if (pkg.note.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  pkg.note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.body(
                    compact ? 9.5 : 10,
                    color: on
                        ? Colors.white.withValues(alpha: 0.72)
                        : AppColors.textHint,
                    weight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
