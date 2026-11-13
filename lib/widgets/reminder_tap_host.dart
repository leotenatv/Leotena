import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/push_notifications.dart';
import '../screens/payment_sheet.dart';
import '../state/app_state.dart';

/// Zero-size helper placed inside a main shell. When the user taps an expiry
/// reminder, it opens the "Ongeza muda wa kifurushi" sheet. It lives in the
/// shells (not at app root) so it never fires during splash or integrity checks.
class ReminderTapHost extends StatefulWidget {
  const ReminderTapHost({super.key});

  @override
  State<ReminderTapHost> createState() => _ReminderTapHostState();
}

class _ReminderTapHostState extends State<ReminderTapHost> {
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    ReminderTap.pending.addListener(_onTap);
    // A tap that launched the app is already waiting.
    WidgetsBinding.instance.addPostFrameCallback((_) => _onTap());
  }

  @override
  void dispose() {
    ReminderTap.pending.removeListener(_onTap);
    super.dispose();
  }

  Future<void> _onTap() async {
    if (!mounted || _opening || !ReminderTap.pending.value) return;
    ReminderTap.pending.value = false;
    _opening = true;
    try {
      final state = context.read<AppState>();
      // They may have renewed since the reminder was sent.
      await state.refreshDeviceStatus();
      if (!mounted) return;
      if (state.subscribed && !state.subscriptionEndingSoon) return;
      await ExtendSubscription.open(context);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
