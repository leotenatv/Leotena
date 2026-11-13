import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../data/api_client.dart';
import '../models/admin_models.dart';
import '../state/admin_state.dart';
import '../theme/admin_theme.dart';
import '../widgets/admin_page.dart';
import '../widgets/admin_widgets.dart';

enum _Filter { all, expired, expiring }

/// "Vikumbusho" — remind users whose kifurushi has ended, or ends within
/// 3 days, to pay again. Send by hand to everyone, to one person, or let the
/// server do it automatically (daytime only, once per subscription).
class RemindersScreen extends StatefulWidget {
  const RemindersScreen({super.key});

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  _Filter _filter = _Filter.all;
  bool _togglingAuto = false;

  @override
  void initState() {
    super.initState();
    // Expiry changes by the minute; always show fresh numbers on open.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<AdminState>().refreshReminders();
    });
  }

  Future<void> _toggleAuto(bool value) async {
    setState(() => _togglingAuto = true);
    try {
      await context.read<AdminState>().setAutoReminders(value);
    } on ApiException catch (e) {
      _toast(e.message, error: true);
    } catch (_) {
      _toast('Imeshindwa kubadilisha mpangilio', error: true);
    } finally {
      if (mounted) setState(() => _togglingAuto = false);
    }
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: AdminTheme.body(13, color: Colors.white, weight: FontWeight.w700)),
          backgroundColor: error ? AdminColors.danger : AdminColors.greenDark,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _compose(ReminderKind kind, {List<ReminderItem> only = const []}) async {
    final state = context.read<AdminState>();
    final overview = state.reminders;
    final preset = overview.messageFor(kind);
    final title = TextEditingController(text: preset.title);
    final body = TextEditingController(text: preset.body);
    final counts = overview.countsFor(kind);
    final single = only.length == 1 ? only.first : null;
    final audience = single != null
        ? single.displayName
        : (kind == ReminderKind.expired ? 'wote waliokwisha muda' : 'wote wanaokwisha ndani ya siku 3');
    final reachableCount = single != null ? (single.reachable ? 1 : 0) : counts.reachable;
    var force = false;
    var sending = false;
    String? formError;

    await showAdminSheet<void>(
      context: context,
      title: kind == ReminderKind.expired ? 'Kikumbusho: Kifurushi Kimeisha' : 'Kikumbusho: Kinakaribia Kuisha',
      child: StatefulBuilder(
        builder: (ctx, setLocal) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AdminColors.surfaceLight.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.people_alt_rounded, color: AdminColors.green, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Kwa: $audience • $reachableCount wanaoweza kupokea arifa',
                      style: AdminTheme.body(12.5, color: AdminColors.textPrimary, weight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            adminFieldLabel('Kichwa'),
            adminTextField(controller: title),
            const SizedBox(height: 14),
            adminFieldLabel('Ujumbe'),
            adminTextField(controller: body, maxLines: 4),
            const SizedBox(height: 8),
            Text(
              'Mteja akiigusa arifa, programu inafunguka na kuonyesha chaguo la kuongeza muda wa kifurushi.',
              style: AdminTheme.body(11, color: AdminColors.textHint),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: force,
              activeThumbColor: AdminColors.green,
              onChanged: sending ? null : (v) => setLocal(() => force = v),
              title: Text(
                'Tuma hata kama walikumbushwa hivi karibuni',
                style: AdminTheme.body(12.5, color: AdminColors.textPrimary, weight: FontWeight.w700),
              ),
              subtitle: Text(
                'Kwa kawaida mteja hakumbushwi zaidi ya mara moja ndani ya saa 20.',
                style: AdminTheme.body(11, color: AdminColors.textHint),
              ),
            ),
            const SizedBox(height: 10),
            if (formError != null) adminFormError(formError!),
            adminSaveButton(
              label: single != null ? 'Tuma kikumbusho' : 'Tuma kwa wote',
              loading: sending,
              onTap: () async {
                if (title.text.trim().isEmpty || body.text.trim().isEmpty) {
                  setLocal(() => formError = 'Jaza kichwa na ujumbe');
                  return;
                }
                setLocal(() {
                  sending = true;
                  formError = null;
                });
                try {
                  final result = await state.sendReminders(
                    kind,
                    ids: only.map((e) => e.id).toList(),
                    force: force,
                    title: title.text,
                    message: body.text,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  _toast(result.summary, error: result.attempted > 0 && result.successCount == 0);
                } on ApiException catch (e) {
                  setLocal(() {
                    sending = false;
                    formError = e.message;
                  });
                } catch (_) {
                  setLocal(() {
                    sending = false;
                    formError = 'Imeshindwa kutuma. Jaribu tena.';
                  });
                }
              },
            ),
          ],
        ),
      ),
    );

    title.dispose();
    body.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AdminState>();
    final overview = state.reminders;
    final wide = MediaQuery.sizeOf(context).width >= 720;

    final items = overview.items.where((i) {
      switch (_filter) {
        case _Filter.expired:
          return i.kind == ReminderKind.expired;
        case _Filter.expiring:
          return i.kind == ReminderKind.expiring;
        case _Filter.all:
          return true;
      }
    }).toList();

    return AdminPage(
      onRefresh: state.refreshReminders,
      toolbar: [
        Expanded(
          child: Text(
            '${overview.expired.total + overview.expiring.total} wanahitaji kikumbusho',
            style: AdminTheme.body(14, color: AdminColors.textSecondary, weight: FontWeight.w700),
          ),
        ),
        if (state.loadingReminders)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: AdminColors.green),
          ),
      ],
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (state.remindersError != null) ...[
            AdminCard(
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded, color: AdminColors.danger),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      state.remindersError!,
                      style: AdminTheme.body(13, color: AdminColors.danger, weight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          _autoCard(overview),
          const SizedBox(height: 12),
          if (wide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _summaryCard(overview, ReminderKind.expiring)),
                const SizedBox(width: 12),
                Expanded(child: _summaryCard(overview, ReminderKind.expired)),
              ],
            )
          else ...[
            _summaryCard(overview, ReminderKind.expiring),
            const SizedBox(height: 12),
            _summaryCard(overview, ReminderKind.expired),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _chip('Wote (${overview.items.length})', _Filter.all),
              _chip('Wamekwisha (${overview.expired.total})', _Filter.expired),
              _chip('Siku 3 (${overview.expiring.total})', _Filter.expiring),
            ],
          ),
          const SizedBox(height: 14),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text(
                  state.loadingReminders ? 'Inapakia…' : 'Hakuna mteja anayehitaji kikumbusho kwa sasa',
                  style: AdminTheme.body(13, color: AdminColors.textHint),
                ),
              ),
            )
          else
            for (final item in items) _tile(item),
        ],
      ),
    );
  }

  Widget _autoCard(ReminderOverview overview) {
    return AdminCard(
      padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AdminColors.green.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.autorenew_rounded, color: AdminColors.green),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tuma vikumbusho kiotomatiki',
                  style: AdminTheme.body(14.5, color: AdminColors.textPrimary, weight: FontWeight.w800),
                ),
                const SizedBox(height: 3),
                Text(
                  'Kila mteja hukumbushwa mara moja kwa kila kifurushi, saa 2 asubuhi hadi saa 2 usiku tu.',
                  style: AdminTheme.body(11.5, color: AdminColors.textSecondary),
                ),
              ],
            ),
          ),
          Switch(
            value: overview.auto,
            activeThumbColor: AdminColors.green,
            onChanged: _togglingAuto ? null : _toggleAuto,
          ),
        ],
      ),
    );
  }

  Widget _summaryCard(ReminderOverview overview, ReminderKind kind) {
    final expired = kind == ReminderKind.expired;
    final counts = overview.countsFor(kind);
    final color = expired ? AdminColors.danger : AdminColors.warning;
    final waiting = counts.total - counts.reminded;
    return AdminCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(expired ? Icons.event_busy_rounded : Icons.hourglass_bottom_rounded, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  expired ? 'Vifurushi Vilivyoisha' : 'Vinaisha Ndani ya Siku 3',
                  style: AdminTheme.body(14, color: AdminColors.textPrimary, weight: FontWeight.w800),
                ),
              ),
              Text('${counts.total}', style: AdminTheme.heading(28, color: color)),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              StatusBadge('${counts.reachable} wanapokea arifa', color: AdminColors.green),
              if (counts.total - counts.reachable > 0)
                StatusBadge('${counts.total - counts.reachable} hawana arifa', color: AdminColors.textHint),
              if (counts.reminded > 0) StatusBadge('${counts.reminded} wamekumbushwa', color: AdminColors.info),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: AdminPrimaryButton(
              label: waiting > 0 ? 'Tuma kwa wote ($waiting)' : 'Tuma kwa wote',
              icon: Icons.send_rounded,
              onTap: counts.total == 0
                  ? () => _toast('Hakuna mteja kwenye kundi hili')
                  : () => _compose(kind),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, _Filter value) {
    final on = _filter == value;
    return ChoiceChip(
      label: Text(
        label,
        style: AdminTheme.body(12, color: on ? Colors.white : AdminColors.textSecondary, weight: FontWeight.w800),
      ),
      selected: on,
      showCheckmark: false,
      selectedColor: AdminColors.green,
      backgroundColor: AdminColors.surface,
      side: BorderSide(color: AdminColors.border.withValues(alpha: 0.4)),
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  Widget _tile(ReminderItem item) {
    final expired = item.kind == ReminderKind.expired;
    final color = expired ? AdminColors.danger : AdminColors.warning;
    final when = DateFormat('d MMM yyyy, HH:mm').format(item.premiumUntil.toLocal());
    final status = expired
        ? ((item.daysAgo ?? 0) <= 0 ? 'Kimeisha leo' : 'Kimeisha siku ${item.daysAgo} zilizopita')
        : ((item.daysLeft ?? 0) <= 1 ? 'Kinaisha ndani ya siku 1' : 'Kinaisha ndani ya siku ${item.daysLeft}');
    final phone = item.phone.trim();
    return AdminListTile(
      leading: Container(
        width: 44,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
        child: Icon(expired ? Icons.event_busy_rounded : Icons.hourglass_bottom_rounded, color: color),
      ),
      title: item.displayName,
      subtitle: phone.isEmpty ? 'Hakuna namba ya simu' : phone,
      badges: [
        StatusBadge(status, color: color),
        StatusBadge(when, color: AdminColors.textHint),
        if (!item.reachable) const StatusBadge('Hana arifa', color: AdminColors.textHint),
        if (item.remindedThisCycle)
          StatusBadge(
            item.lastReminderAt == null
                ? 'Amekumbushwa'
                : 'Amekumbushwa ${DateFormat('d MMM, HH:mm').format(item.lastReminderAt!.toLocal())}',
            color: AdminColors.info,
          ),
      ],
      actions: [
        TextButton.icon(
          onPressed: item.reachable
              ? () => _compose(item.kind, only: [item])
              : () => _toast('Mteja huyu hana arifa zilizowashwa. Mwambie afungue programu na aruhusu arifa.', error: true),
          icon: Icon(Icons.send_rounded, size: 16, color: item.reachable ? AdminColors.green : AdminColors.textHint),
          label: Text(
            'Kumbusha',
            style: AdminTheme.body(
              12.5,
              color: item.reachable ? AdminColors.green : AdminColors.textHint,
              weight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }
}
