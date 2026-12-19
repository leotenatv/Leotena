import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../state/app_state.dart';
import 'offer_claim_modal.dart';

/// Zero-size helper placed inside [RootShell] and [DesktopShell].
/// Automatically opens [OfferClaimModal] shortly after the app enters its main
/// shell whenever the admin has published at least one active, unclaimed offer.
class OfferPopupHost extends StatefulWidget {
  const OfferPopupHost({super.key});

  @override
  State<OfferPopupHost> createState() => _OfferPopupHostState();
}

class _OfferPopupHostState extends State<OfferPopupHost> {
  bool _opening = false;
  Timer? _delayTimer;
  AppState? _state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context.read<AppState>();
    if (_state != next) {
      _state?.removeListener(_scheduleCheck);
      _state = next;
      _state!.addListener(_scheduleCheck);
      _scheduleCheck();
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _state?.removeListener(_scheduleCheck);
    super.dispose();
  }

  void _scheduleCheck() {
    if (!mounted || _opening) return;
    final state = _state;
    if (state == null || state.unpromptedClaimableOffers.isEmpty) return;
    if (_delayTimer?.isActive ?? false) return;
    _delayTimer = Timer(const Duration(milliseconds: 650), _openIfReady);
  }

  Future<void> _openIfReady() async {
    if (!mounted || _opening) return;
    final state = _state;
    if (state == null) return;
    final unprompted = state.unpromptedClaimableOffers;
    if (unprompted.isEmpty) return;
    _opening = true;
    state.markOffersPrompted(unprompted.map((o) => o.id));
    try {
      await OfferClaimModal.show(context, offers: unprompted);
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
