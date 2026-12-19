import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:leotena/models/models.dart';
import 'package:leotena/state/app_state.dart';
import 'package:leotena/widgets/offer_claim_modal.dart';
import 'package:leotena/widgets/package_price_grid.dart';

void main() {
  group('FreeOffer Model', () {
    test('parses slots, duration, and remaining time from JSON', () {
      final now = DateTime.now().toUtc();
      final expires = now.add(const Duration(hours: 6, minutes: 30));
      final offer = FreeOffer.fromJson({
        'id': 'off-1',
        'title': 'Ofa ya Wikendi 400',
        'description': 'Tazama chaneli zote bure!',
        'totalSlots': 400,
        'claimedCount': 127,
        'remainingSlots': 273,
        'durationAmount': 24,
        'durationUnit': 'hours',
        'durationLabel': 'Saa 24',
        'expiresAt': expires.toIso8601String(),
        'active': true,
        'claimedByMe': false,
        'serverNow': now.toIso8601String(),
      });

      expect(offer.remainingSlots, 273);
      expect(offer.totalSlots, 400);
      expect(offer.displayDuration, 'Saa 24');
      expect(offer.canClaim, isTrue);
      expect(offer.isExpired, isFalse);
      expect(offer.isSoldOut, isFalse);
      expect(offer.remainingTime.inHours, greaterThanOrEqualTo(6));
    });

    test('marks sold out and expired offers as non-claimable', () {
      final soldOut = FreeOffer(
        id: 'off-2',
        title: 'Sold out',
        totalSlots: 400,
        claimedCount: 400,
        remainingSlots: 0,
        expiresAt: DateTime.now().add(const Duration(hours: 2)),
      );
      expect(soldOut.isSoldOut, isTrue);
      expect(soldOut.canClaim, isFalse);

      final expired = FreeOffer(
        id: 'off-3',
        title: 'Expired',
        totalSlots: 400,
        claimedCount: 10,
        remainingSlots: 390,
        expiresAt: DateTime.now().subtract(const Duration(minutes: 5)),
      );
      expect(expired.isExpired, isTrue);
      expect(expired.canClaim, isFalse);
    });
  });

  group('OfferClaimModal Widget', () {
    testWidgets('shows remaining slots, live countdown tiles, and claim button',
        (tester) async {
      final offer1 = FreeOffer(
        id: 'off-400',
        title: 'Ofa Maalum 400!',
        description: 'Tazama chaneli zote za Premium BURE!',
        totalSlots: 400,
        claimedCount: 127,
        remainingSlots: 273,
        durationAmount: 24,
        durationUnit: 'hours',
        durationLabel: 'Saa 24',
        expiresAt: DateTime.now().add(const Duration(hours: 5, minutes: 20)),
      );
      final offer2 = FreeOffer(
        id: 'off-100',
        title: 'Ofa ya Mechi',
        description: 'Siku 3 bure!',
        totalSlots: 100,
        claimedCount: 10,
        remainingSlots: 90,
        durationAmount: 3,
        durationUnit: 'days',
        durationLabel: 'Siku 3',
        expiresAt: DateTime.now().add(const Duration(days: 2)),
      );

      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => AppState(),
          child: MaterialApp(
            home: Scaffold(
              body: OfferClaimModal(initialOffers: [offer1, offer2]),
            ),
          ),
        ),
      );

      expect(find.text('OFA MAALUM BURE'), findsOneWidget);
      expect(find.text('Ofa Maalum 400!'), findsOneWidget);
      expect(find.text('273'), findsOneWidget);
      expect(find.text('/ 400 ofa zimebaki'), findsOneWidget);
      expect(find.text('SAA'), findsOneWidget);
      expect(find.text('DAK'), findsOneWidget);
      expect(find.text('SEK'), findsOneWidget);
      expect(find.text('Dai Ofa Bure Sasa'), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);

      // Navigate to second offer
      final nextBtn = find.byIcon(Icons.chevron_right_rounded);
      await tester.ensureVisible(nextBtn);
      await tester.tap(nextBtn);
      await tester.pump();
      expect(find.text('Ofa ya Mechi'), findsOneWidget);
      expect(find.text('90'), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);
    });
  });

  group('PackagePriceGrid Widget', () {
    testWidgets('renders 2 price cards per row and updates selection on tap',
        (tester) async {
      const pkgs = [
        SubscriptionPackage(
          id: 'wiki',
          name: 'Wiki 1',
          price: '2,000',
          days: 7,
          note: 'Chaneli zote',
        ),
        SubscriptionPackage(
          id: 'mwezi',
          name: 'Mwezi 1',
          price: '5,000',
          days: 30,
          note: 'Okoa zaidi',
          popular: true,
        ),
      ];
      String picked = 'wiki';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) => PackagePriceGrid(
                packages: pkgs,
                selectedId: picked,
                shrinkWrap: true,
                onSelect: (p) => setState(() => picked = p.id),
              ),
            ),
          ),
        ),
      );

      final grid = tester.widget<GridView>(find.byType(GridView));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 2);
      expect(find.text('Wiki 1'), findsOneWidget);
      expect(find.text('Mwezi 1'), findsOneWidget);
      expect(find.text('MAARUFU'), findsOneWidget);

      await tester.tap(find.text('Mwezi 1'));
      await tester.pump();
      expect(picked, 'mwezi');
    });
  });
}
