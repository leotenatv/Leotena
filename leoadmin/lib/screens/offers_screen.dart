import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/api_client.dart';
import '../models/admin_models.dart';
import '../state/admin_state.dart';
import '../theme/admin_theme.dart';
import '../widgets/admin_page.dart';
import '../widgets/admin_widgets.dart';
import '../widgets/confirm_delete.dart';

/// Admin manager for limited-slot free-access offers (e.g. 400 free slots).
class OffersScreen extends StatefulWidget {
  const OffersScreen({super.key});

  @override
  State<OffersScreen> createState() => _OffersScreenState();
}

class _OffersScreenState extends State<OffersScreen> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String _formatRemaining(DateTime expiresAt) {
    final diff = expiresAt.difference(DateTime.now());
    if (diff.isNegative || diff.inSeconds <= 0) return 'Muda umeisha';
    if (diff.inDays >= 1) {
      final h = diff.inHours % 24;
      return 'Imebaki siku ${diff.inDays} saa $h';
    }
    if (diff.inHours >= 1) {
      final m = diff.inMinutes % 60;
      return 'Imebaki saa ${diff.inHours} dak $m';
    }
    return 'Imebaki dak ${diff.inMinutes.clamp(1, 59)}';
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AdminState>();
    final offers = state.offers;
    final liveOffers = offers.where((o) => o.isLive).length;
    final totalRemaining = offers
        .where((o) => o.isLive)
        .fold<int>(0, (sum, o) => sum + o.remainingSlots);
    final totalClaimed = offers.fold<int>(0, (sum, o) => sum + o.claimedCount);

    return AdminPage(
      onRefresh: () => context.read<AdminState>().refreshOffers(),
      toolbar: [
        Text(
          '${offers.length} ofa · $liveOffers hai',
          style: AdminTheme.body(14, color: AdminColors.textSecondary, weight: FontWeight.w700),
        ),
        const Spacer(),
        AdminPrimaryButton(
          label: 'Unda Ofa',
          icon: Icons.card_giftcard_rounded,
          onTap: () => _openEditor(context, state.newOfferDraft(), isNew: true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (offers.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: _SummaryPill(
                    label: 'Ofa Hai',
                    value: '$liveOffers',
                    color: AdminColors.green,
                    icon: Icons.bolt_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _SummaryPill(
                    label: 'Zimebaki',
                    value: '$totalRemaining',
                    color: AdminColors.info,
                    icon: Icons.confirmation_number_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _SummaryPill(
                    label: 'Waliopata',
                    value: '$totalClaimed',
                    color: AdminColors.warning,
                    icon: Icons.verified_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
          ],
          Expanded(
            child: offers.isEmpty
                ? adminPullMessage(
                    'Hakuna ofa bado. Bofya "Unda Ofa" kutengeneza ofa ya bure (mfano: nafasi 400).',
                  )
                : ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: offers.length,
                    itemBuilder: (_, i) {
                      final offer = offers[i];
                      return _OfferAdminCard(
                        offer: offer,
                        expiryLabel: _formatRemaining(offer.expiresAt),
                        onEdit: () => _openEditor(context, offer, isNew: false),
                        onToggle: () => runWithErrorSnackBar(
                          context,
                          () => context.read<AdminState>().toggleOfferActive(offer.id),
                        ),
                        onDelete: () => deleteWithConfirm(
                          context,
                          dialogTitle: 'Futa ofa',
                          itemName: offer.title,
                          onDelete: () => context.read<AdminState>().deleteOffer(offer.id),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    AdminOffer offer, {
    required bool isNew,
  }) async {
    final titleCtrl = TextEditingController(text: offer.title);
    final descCtrl = TextEditingController(text: offer.description);
    final slotsCtrl = TextEditingController(text: '${offer.totalSlots}');
    final amountCtrl = TextEditingController(text: '${offer.durationAmount}');
    var unit = offer.durationUnit;
    var expiresAt = offer.expiresAt;
    var active = offer.active;
    var saving = false;
    String? formError;

    const slotPresets = [50, 100, 250, 400, 1000];
    const units = <(String, String)>[
      ('minutes', 'Dakika'),
      ('hours', 'Saa'),
      ('days', 'Siku'),
      ('weeks', 'Wiki'),
    ];
    const expiryPresets = <(String, Duration)>[
      ('Saa 1', Duration(hours: 1)),
      ('Saa 6', Duration(hours: 6)),
      ('Saa 12', Duration(hours: 12)),
      ('Saa 24', Duration(hours: 24)),
      ('Siku 3', Duration(days: 3)),
      ('Siku 7', Duration(days: 7)),
    ];

    String formatEat(DateTime dt) {
      final eat = dt.toUtc().add(const Duration(hours: 3));
      final d = eat.day.toString().padLeft(2, '0');
      final m = eat.month.toString().padLeft(2, '0');
      final hh = eat.hour.toString().padLeft(2, '0');
      final mm = eat.minute.toString().padLeft(2, '0');
      return '$d/$m/${eat.year} · $hh:$mm EAT';
    }

    await showAdminSheet(
      context: context,
      title: isNew ? 'Unda Ofa Mpya' : 'Hariri Ofa',
      child: StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            adminFieldLabel('Kichwa cha Ofa'),
            adminTextField(
              controller: titleCtrl,
              hint: 'Mfano: Ofa Maalum ya Mechi Leo!',
            ),
            const SizedBox(height: 14),
            adminFieldLabel('Maelezo kwa Mtumiaji'),
            adminTextField(
              controller: descCtrl,
              hint: 'Dai ofa hii sasa utazame chaneli zote BURE!',
              maxLines: 2,
            ),
            const SizedBox(height: 14),
            adminFieldLabel('Idadi ya Ofa / Nafasi (mfano: 400)'),
            adminTextField(
              controller: slotsCtrl,
              hint: '400',
              keyboardType: TextInputType.number,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: slotPresets.map((preset) {
                final selected = int.tryParse(slotsCtrl.text.trim()) == preset;
                return ChoiceChip(
                  label: Text('$preset'),
                  selected: selected,
                  selectedColor: AdminColors.green,
                  backgroundColor: AdminColors.surfaceLight,
                  labelStyle: AdminTheme.body(
                    12,
                    color: selected ? Colors.white : AdminColors.textPrimary,
                    weight: FontWeight.w700,
                  ),
                  onSelected: (_) => setLocal(() => slotsCtrl.text = '$preset'),
                );
              }).toList(),
            ),
            const SizedBox(height: 14),
            adminFieldLabel('Muda wa Kutazama Bure (Anapopokea Ofa)'),
            Row(
              children: [
                SizedBox(
                  width: 96,
                  child: adminTextField(
                    controller: amountCtrl,
                    hint: '24',
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: units.map((u) {
                      final selected = unit == u.$1;
                      return ChoiceChip(
                        label: Text(u.$2),
                        selected: selected,
                        selectedColor: AdminColors.green,
                        backgroundColor: AdminColors.surfaceLight,
                        labelStyle: AdminTheme.body(
                          12,
                          color: selected ? Colors.white : AdminColors.textPrimary,
                          weight: FontWeight.w700,
                        ),
                        onSelected: (_) => setLocal(() => unit = u.$1),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            adminFieldLabel('Muda wa Kuisha kwa Ofa (Expire Time)'),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: AdminColors.surfaceLight.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AdminColors.border.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.timer_outlined, color: AdminColors.green, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      formatEat(expiresAt),
                      style: AdminTheme.body(13, color: AdminColors.textPrimary, weight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final now = DateTime.now();
                      final pickedDate = await showDatePicker(
                        context: ctx,
                        initialDate: expiresAt.isAfter(now) ? expiresAt : now,
                        firstDate: now,
                        lastDate: now.add(const Duration(days: 365)),
                      );
                      if (pickedDate == null || !ctx.mounted) return;
                      final pickedTime = await showTimePicker(
                        context: ctx,
                        initialTime: TimeOfDay.fromDateTime(expiresAt),
                      );
                      if (pickedTime == null) return;
                      setLocal(() {
                        expiresAt = DateTime(
                          pickedDate.year,
                          pickedDate.month,
                          pickedDate.day,
                          pickedTime.hour,
                          pickedTime.minute,
                        );
                      });
                    },
                    child: Text(
                      'Chagua Saa',
                      style: AdminTheme.body(12, color: AdminColors.green, weight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: expiryPresets.map((p) {
                return ActionChip(
                  label: Text('+ ${p.$1}'),
                  backgroundColor: AdminColors.surfaceLight,
                  labelStyle: AdminTheme.body(11.5, color: AdminColors.textPrimary, weight: FontWeight.w700),
                  onPressed: () => setLocal(() => expiresAt = DateTime.now().add(p.$2)),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Washa Ofa Mara Moja (Hai)', style: AdminTheme.body(14, color: AdminColors.textPrimary)),
              value: active,
              activeThumbColor: AdminColors.green,
              onChanged: (v) => setLocal(() => active = v),
            ),
            const SizedBox(height: 10),
            if (formError != null) adminFormError(formError!),
            adminSaveButton(
              label: isNew ? 'Chapisha Ofa' : 'Hifadhi Mabadiliko',
              loading: saving,
              onTap: () async {
                final title = titleCtrl.text.trim();
                final slots = int.tryParse(slotsCtrl.text.trim()) ?? 0;
                final amount = int.tryParse(amountCtrl.text.trim()) ?? 0;
                if (title.isEmpty) {
                  setLocal(() => formError = 'Tafadhali weka kichwa cha ofa.');
                  return;
                }
                if (slots < 1) {
                  setLocal(() => formError = 'Weka idadi sahihi ya nafasi (angalau 1).');
                  return;
                }
                if (amount < 1) {
                  setLocal(() => formError = 'Weka muda sahihi wa kutazama bure.');
                  return;
                }
                if (!expiresAt.isAfter(DateTime.now())) {
                  setLocal(() => formError = 'Muda wa kuisha lazima uwe mbele ya sasa.');
                  return;
                }

                final next = offer.copyWith(
                  title: title,
                  description: descCtrl.text.trim(),
                  totalSlots: slots,
                  durationAmount: amount,
                  durationUnit: unit,
                  expiresAt: expiresAt,
                  active: active,
                );

                setLocal(() {
                  saving = true;
                  formError = null;
                });

                final state = context.read<AdminState>();
                try {
                  if (isNew) {
                    await state.addOffer(next);
                  } else {
                    await state.updateOffer(next);
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                } on ApiException catch (e) {
                  setLocal(() {
                    saving = false;
                    formError = e.message;
                  });
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryPill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;

  const _SummaryPill({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AdminColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: color, size: 19),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value, style: AdminTheme.heading(17, color: AdminColors.textPrimary)),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AdminTheme.body(11, color: AdminColors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OfferAdminCard extends StatelessWidget {
  final AdminOffer offer;
  final String expiryLabel;
  final VoidCallback onEdit;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  const _OfferAdminCard({
    required this.offer,
    required this.expiryLabel,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final statusColor = !offer.active
        ? AdminColors.textHint
        : (offer.isExpired
            ? AdminColors.danger
            : (offer.isSoldOut ? AdminColors.warning : AdminColors.green));
    final statusText = !offer.active
        ? 'Imezimwa'
        : (offer.isExpired
            ? 'Muda Umeisha'
            : (offer.isSoldOut ? 'Zimeisha' : 'Hai Sasa'));

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AdminColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: offer.isLive
              ? AdminColors.green.withValues(alpha: 0.35)
              : AdminColors.border.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.card_giftcard_rounded, color: statusColor, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            offer.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AdminTheme.heading(15),
                          ),
                        ),
                        const SizedBox(width: 8),
                        StatusBadge(statusText, color: statusColor),
                        const SizedBox(width: 6),
                        StatusBadge('${offer.displayDuration} Bure', color: AdminColors.info),
                      ],
                    ),
                    if (offer.description.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        offer.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AdminTheme.body(12.5, color: AdminColors.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Hariri',
                onPressed: onEdit,
                icon: const Icon(Icons.edit_rounded, color: AdminColors.textSecondary, size: 20),
              ),
              Switch(
                value: offer.active,
                activeThumbColor: AdminColors.green,
                onChanged: (_) => onToggle(),
              ),
              DeleteIconButton(onDelete: onDelete),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: offer.claimProgress,
              minHeight: 7,
              backgroundColor: AdminColors.surfaceLight,
              valueColor: AlwaysStoppedAnimation<Color>(statusColor),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                '${offer.claimedCount} / ${offer.totalSlots} wamedai  ·  ',
                style: AdminTheme.body(12, color: AdminColors.textSecondary),
              ),
              Text(
                '${offer.remainingSlots} zimebaki',
                style: AdminTheme.body(
                  12,
                  color: offer.remainingSlots > 0 ? AdminColors.green : AdminColors.warning,
                  weight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              Icon(Icons.schedule_rounded, size: 14, color: statusColor),
              const SizedBox(width: 4),
              Text(
                expiryLabel,
                style: AdminTheme.body(12, color: statusColor, weight: FontWeight.w700),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
