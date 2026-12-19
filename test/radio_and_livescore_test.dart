import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:leotena/data/radio_catalog.dart';
import 'package:leotena/data/radio_repository.dart';
import 'package:leotena/models/livescore_models.dart';
import 'package:leotena/screens/radio_screen.dart';
import 'package:leotena/screens/ratiba_screen.dart';
import 'package:leotena/screens/root_shell.dart';
import 'package:leotena/services/radio_player_service.dart';
import 'package:leotena/state/app_state.dart';

void main() {
  group('Tanzania Radio Catalog & Parser', () {
    test('contains all 223 stations from radio-tanzania.com with valid logos & streams', () {
      expect(kTanzaniaRadioCatalog.length, 223);
      for (final s in kTanzaniaRadioCatalog) {
        expect(s.id, isNotEmpty);
        expect(s.name, isNotEmpty);
        expect(s.logoUrl, startsWith('https://'));
        expect(
          s.streamUrl.startsWith('http://') || s.streamUrl.startsWith('https://'),
          isTrue,
          reason: 'Station ${s.name} should have a valid HTTP/HTTPS stream URL',
        );
      }
    });

    test('parses station cards from radio-tanzania.com HTML', () {
      const sampleHtml = '''
        <button data-act="play" data-id="35938"
          data-stream-url="http://eu6.fastcast4u.com:5306/;"
          data-title="Clouds FM"
          data-logo="https://cdn.radoxo.com/images/tanzania/clouds-fm.webp"
          data-meta="Dar es Salaam · 88.5 FM"
          data-href="https://radio-tanzania.com/311-clouds-fm.html">
        </button>
      ''';
      final parsed = RadioRepository.parseStationsHtml(sampleHtml);
      expect(parsed.length, 1);
      expect(parsed.first.name, 'Clouds FM');
      expect(parsed.first.city, 'Dar es Salaam');
      expect(parsed.first.frequency, '88.5 FM');
    });
  });

  group('Livescore Models', () {
    test('MatchTeam falls back to official ESPN real team icon URL by team id', () {
      const team = MatchTeam(
        id: '359',
        name: 'Arsenal',
        shortName: 'Arsenal',
        abbreviation: 'ARS',
        logoUrl: '',
      );
      expect(
        team.effectiveLogoUrl,
        'https://a.espncdn.com/i/teamlogos/soccer/500/359.png',
      );
    });

    test('StandingsRow falls back to official ESPN real team icon URL', () {
      const row = StandingsRow(
        rank: 1,
        teamId: '364',
        teamName: 'Liverpool',
        shortName: 'Liverpool',
        teamLogo: '',
        played: 15,
        wins: 11,
        draws: 3,
        losses: 1,
        goalsFor: 30,
        goalsAgainst: 11,
        goalDiff: 19,
        points: 36,
      );
      expect(
        row.effectiveLogoUrl,
        'https://a.espncdn.com/i/teamlogos/soccer/500/364.png',
      );
      expect(row.gdFormatted, '+19');
    });
  });

  group('UI Tabs & Layout', () {
    testWidgets('RootShell displays Nyumbani, Ratiba, Redio, and Mtumiaji tabs',
        (tester) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppState()),
            ChangeNotifierProvider(create: (_) => RadioPlayerService()),
          ],
          child: const MaterialApp(home: RootShell()),
        ),
      );

      expect(find.text('Nyumbani'), findsOneWidget);
      expect(find.text('Ratiba'), findsOneWidget);
      expect(find.text('Redio'), findsOneWidget);
      expect(find.text('Mtumiaji'), findsOneWidget);

      // Unmount and flush HomeScreen's 3.5s auto-slide Future.delayed timer.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('RadioScreen renders 3-column grid with Tanzania radio stations',
        (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => RadioPlayerService(),
          child: const MaterialApp(home: Scaffold(body: RadioScreen())),
        ),
      );

      expect(find.text('Redio'), findsOneWidget);
      expect(find.text('223 Vituo'), findsOneWidget);
      expect(find.text('Clouds FM'), findsOneWidget);

      final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 3);
    });

    testWidgets('RatibaScreen shows title Ratiba and Mechi / Msimamo / Matukio tabs',
        (tester) async {
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => RadioPlayerService(),
          child: const MaterialApp(home: Scaffold(body: RatibaScreen())),
        ),
      );

      expect(find.text('Ratiba'), findsOneWidget);
      expect(find.text('Mechi'), findsOneWidget);
      expect(find.text('Msimamo'), findsOneWidget);
      expect(find.text('Matukio'), findsOneWidget);
    });
  });
}
