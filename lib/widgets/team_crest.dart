import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Displays an actual official club crest or league logo via [CachedNetworkImage],
/// falling back cleanly to team initials only if the remote asset is unavailable.
class TeamCrest extends StatelessWidget {
  final String logoUrl;
  final String teamName;
  final double size;
  final bool framed;
  final Color? frameColor;

  const TeamCrest({
    super.key,
    required this.logoUrl,
    required this.teamName,
    this.size = 28,
    this.framed = false,
    this.frameColor,
  });

  String get _initials {
    final words = teamName
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return 'FC';
    if (words.length == 1) {
      return words.first.substring(0, words.first.length.clamp(0, 3)).toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final url = logoUrl.trim();
    final innerSize = framed ? size * 0.76 : size;

    final image = url.isEmpty
        ? _fallback(innerSize)
        : CachedNetworkImage(
            imageUrl: url,
            width: innerSize,
            height: innerSize,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            fadeInDuration: const Duration(milliseconds: 160),
            placeholder: (_, __) => _placeholder(innerSize),
            errorWidget: (_, __, ___) => _fallback(innerSize),
          );

    if (!framed) {
      return SizedBox(width: size, height: size, child: Center(child: image));
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: frameColor ?? Colors.white,
        shape: BoxShape.circle,
        border: Border.all(
          color: AppColors.bgSoft.withValues(alpha: 0.9),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.navy.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: image,
    );
  }

  Widget _placeholder(double s) {
    return Container(
      width: s,
      height: s,
      decoration: const BoxDecoration(
        color: AppColors.section,
        shape: BoxShape.circle,
      ),
    );
  }

  Widget _fallback(double s) {
    return Container(
      width: s,
      height: s,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.navy, AppColors.navyMid],
        ),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        _initials,
        maxLines: 1,
        style: AppTheme.body(
          (s * 0.34).clamp(8.0, 16.0),
          color: Colors.white,
          weight: FontWeight.w800,
        ),
      ),
    );
  }
}
