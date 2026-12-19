import 'dart:async';

import '../models/radio_station.dart';
import '../security/secure_http.dart';
import 'radio_catalog.dart';

/// Loads all Tanzanian radio stations from https://radio-tanzania.com/.
///
/// Ships with the full verified directory ([kTanzaniaRadioCatalog]) so the
/// Radio tab renders instantaneously, and supports pulling fresh listings
/// directly from radio-tanzania.com on pull-to-refresh.
class RadioRepository {
  static const _baseStationsUrl = 'https://radio-tanzania.com/stations';
  static const _headers = {
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0 Mobile Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml',
  };

  List<RadioStation> _stations = List<RadioStation>.unmodifiable(kTanzaniaRadioCatalog);

  List<RadioStation> get stations => _stations;

  /// Fetches fresh stations across all pages of https://radio-tanzania.com/stations.
  /// Keeps the existing catalog if the network is unavailable.
  Future<List<RadioStation>> refresh() async {
    final fetched = <RadioStation>[];
    final seen = <String>{};

    for (var page = 1; page <= 8; page++) {
      final uri = Uri.parse(page == 1 ? _baseStationsUrl : '$_baseStationsUrl?page=$page');
      try {
        final res = await secureHttpClient()
            .get(uri, headers: _headers)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode < 200 || res.statusCode >= 300) break;
        final pageStations = parseStationsHtml(res.body);
        if (pageStations.isEmpty) break;
        var added = 0;
        for (final s in pageStations) {
          if (seen.add(s.id)) {
            fetched.add(s);
            added++;
          }
        }
        if (added == 0) break;
      } catch (_) {
        break;
      }
    }

    if (fetched.length >= 20) {
      // Preserve any bundled stations not returned if a page timed out mid-way.
      for (final bundled in kTanzaniaRadioCatalog) {
        if (seen.add(bundled.id)) {
          fetched.add(bundled);
        }
      }
      _stations = List<RadioStation>.unmodifiable(fetched);
    }
    return _stations;
  }

  /// Parses `data-act="play"` station cards from radio-tanzania.com HTML.
  static List<RadioStation> parseStationsHtml(String html) {
    final out = <RadioStation>[];
    final seen = <String>{};
    final playRe = RegExp(r'data-act="play"[^>]*>');
    for (final m in playRe.allMatches(html)) {
      final tag = m.group(0) ?? '';
      String attr(String key) {
        final am = RegExp('$key="([^"]*)"').firstMatch(tag);
        return am == null ? '' : _decodeHtml(am.group(1) ?? '');
      }

      final id = attr('data-id');
      final name = attr('data-title');
      final stream = attr('data-stream-url');
      if (id.isEmpty || name.isEmpty || stream.isEmpty || !seen.add(id)) continue;
      out.add(
        RadioStation(
          id: id,
          name: name,
          logoUrl: attr('data-logo'),
          streamUrl: stream,
          meta: attr('data-meta'),
          pageUrl: attr('data-href'),
        ),
      );
    }
    return out;
  }

  static String _decodeHtml(String raw) {
    return raw
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#039;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .trim();
  }
}
