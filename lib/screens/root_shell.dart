import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import '../theme/responsive.dart';
import '../widgets/account_status_bar.dart';
import '../widgets/app_backdrop.dart';
import '../widgets/offer_popup_host.dart';
import '../widgets/radio_mini_player.dart';
import '../widgets/reminder_tap_host.dart';
import 'home_screen.dart';
import 'ratiba_screen.dart';
import 'radio_screen.dart';
import 'mtumiaji_screen.dart';

/// Hosts the 4 main tabs (Nyumbani, Ratiba, Redio, Mtumiaji) with a floating,
/// animated bottom navigation bar and persistent radio mini-player.
class RootShell extends StatefulWidget {
  const RootShell({super.key});
  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  int _index = 0;
  DateTime? _lastBackAt;

  static const _tabs = [
    _TabDef(Icons.home_outlined, Icons.home_rounded, 'Nyumbani'),
    _TabDef(Icons.sports_soccer_outlined, Icons.sports_soccer_rounded, 'Ratiba'),
    _TabDef(Icons.radio_outlined, Icons.radio_rounded, 'Redio'),
    _TabDef(Icons.person_outline_rounded, Icons.person_rounded, 'Mtumiaji'),
  ];

  final _pages = const [
    HomeScreen(),
    RatibaScreen(),
    RadioScreen(),
    MtumiajiScreen(),
  ];

  void _onRootBack() {
    if (_index != 0) {
      setState(() => _index = 0);
      return;
    }
    final now = DateTime.now();
    final last = _lastBackAt;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackAt = now;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Bofya tena ili kufunga programu',
          style: AppTheme.body(13.5, color: Colors.white, weight: FontWeight.w700),
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.navy.withValues(alpha: 0.94),
        margin: const EdgeInsets.fromLTRB(20, 0, 20, 110),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final statusTop = MediaQuery.viewPaddingOf(context).top;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onRootBack();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.dark,
          systemNavigationBarDividerColor: Colors.transparent,
        ),
        child: Scaffold(
          backgroundColor: AppColors.bg,
          extendBody: true,
          body: AppBackdrop.fill(
            child: Stack(
              children: [
                const ReminderTapHost(),
                const OfferPopupHost(),
                Positioned.fill(
                  child: Padding(
                    padding: EdgeInsets.only(top: statusTop),
                    child: Column(
                      children: [
                        if (_index != 0)
                          const AccountStatusBar(
                            showIdentity: false,
                            showClock: false,
                          ),
                        Expanded(
                          child: Stack(
                            children: [
                              IndexedStack(
                                index: _index,
                                children: _pages,
                              ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const RadioMiniPlayer(
                                      margin: EdgeInsets.fromLTRB(16, 0, 16, 8),
                                    ),
                                    _FloatingNav(
                                      index: _index,
                                      tabs: _tabs,
                                      onTap: (i) => setState(() => _index = i),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabDef {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  const _TabDef(this.icon, this.activeIcon, this.label);
}

class _FloatingNav extends StatelessWidget {
  final int index;
  final List<_TabDef> tabs;
  final ValueChanged<int> onTap;
  const _FloatingNav({required this.index, required this.tabs, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    final barH = r.isCompact ? 64.0 : 70.0;
    final gap = math.max(4.0, bottom + (r.isCompact ? 10 : 14) - 15);

    return Padding(
      padding: EdgeInsets.fromLTRB(r.pageGutter, 0, r.pageGutter, gap),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: r.isTablet ? 480 : 420),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
              child: Container(
                height: barH,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.bgHighlight.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(28),
                  border: Border.all(color: const Color(0xFFC5DDF0).withValues(alpha: 0.9), width: 1.2),
                  boxShadow: [
                    ...AppColors.shadow(blur: 28, y: 14, opacity: 0.16),
                    BoxShadow(
                      color: AppColors.navy.withValues(alpha: 0.05),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final slot = constraints.maxWidth / tabs.length;
                    return Stack(
                      children: [
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 420),
                          curve: Curves.easeOutCubic,
                          left: slot * index,
                          top: 0,
                          bottom: 0,
                          width: slot,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [AppColors.navy, AppColors.navyMid],
                                ),
                                borderRadius: BorderRadius.circular(22),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.navy.withValues(alpha: 0.28),
                                    blurRadius: 14,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Row(
                          children: List.generate(tabs.length, (i) {
                            final active = i == index;
                            return Expanded(
                              child: _NavItem(
                                tab: tabs[i],
                                active: active,
                                onTap: () => onTap(i),
                              ),
                            );
                          }),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final _TabDef tab;
  final bool active;
  final VoidCallback onTap;
  const _NavItem({required this.tab, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final r = R.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(22),
        splashColor: AppColors.green.withValues(alpha: 0.12),
        highlightColor: Colors.transparent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.symmetric(horizontal: r.sp(4)),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedScale(
                scale: active ? 1.08 : 1.0,
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutBack,
                child: Icon(
                  active ? tab.activeIcon : tab.icon,
                  size: r.sp(22),
                  color: active ? Colors.white : AppColors.navy,
                ),
              ),
              SizedBox(height: r.sp(3)),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 280),
                style: AppTheme.body(
                  r.sp(active ? 11.5 : 10.5),
                  color: active ? Colors.white : AppColors.navy,
                  weight: active ? FontWeight.w800 : FontWeight.w600,
                ),
                child: Text(tab.label, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              SizedBox(height: r.sp(2)),
              AnimatedContainer(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                height: 3,
                width: active ? 14 : 0,
                decoration: BoxDecoration(
                  color: active ? AppColors.green : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
