import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/radio_repository.dart';
import '../models/radio_station.dart';

/// Manages live radio playback, favorites, and station directory across tabs.
///
/// Uses `media_kit` (libmpv) on Windows for broad Shoutcast/Icecast codec
/// support and `audioplayers` on Android / iOS / Web.
class RadioPlayerService extends ChangeNotifier {
  static const _favPrefsKey = 'leotena_radio_favorites_v1';

  final RadioRepository _repo = RadioRepository();

  AudioPlayer? _audioPlayer;
  mk.Player? _mpvPlayer;
  final List<StreamSubscription<dynamic>> _subs = [];

  RadioStation? _current;
  bool _playing = false;
  bool _buffering = false;
  String? _error;
  double _volume = 1.0;
  bool _refreshing = false;
  int _playSeq = 0;

  final Set<String> _favorites = <String>{};
  final List<String> _recentIds = <String>[];

  RadioPlayerService() {
    _loadFavorites();
  }

  List<RadioStation> get stations => _repo.stations;
  RadioStation? get currentStation => _current;
  bool get isPlaying => _playing;
  bool get isBuffering => _buffering;
  String? get errorMessage => _error;
  double get volume => _volume;
  bool get isRefreshing => _refreshing;
  Set<String> get favoriteIds => Set.unmodifiable(_favorites);
  List<String> get recentIds => List.unmodifiable(_recentIds);

  bool isFavorite(String stationId) => _favorites.contains(stationId);
  bool isStationActive(String stationId) => _current?.id == stationId;

  bool get _useMpv => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Future<void> _loadFavorites() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_favPrefsKey);
      if (saved != null && saved.isNotEmpty) {
        _favorites
          ..clear()
          ..addAll(saved);
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> toggleFavorite(String stationId) async {
    if (!_favorites.add(stationId)) {
      _favorites.remove(stationId);
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_favPrefsKey, _favorites.toList());
    } catch (_) {}
  }

  Future<void> refreshCatalog() async {
    if (_refreshing) return;
    _refreshing = true;
    notifyListeners();
    try {
      await _repo.refresh();
    } finally {
      _refreshing = false;
      notifyListeners();
    }
  }

  void _ensureEngine() {
    if (_useMpv) {
      if (_mpvPlayer != null) return;
      final player = mk.Player(
        configuration: const mk.PlayerConfiguration(title: 'Leotena Radio'),
      );
      _mpvPlayer = player;
      _subs.add(player.stream.playing.listen((v) {
        _playing = v;
        if (v) {
          _buffering = false;
          _error = null;
        }
        notifyListeners();
      }));
      _subs.add(player.stream.buffering.listen((v) {
        _buffering = v;
        notifyListeners();
      }));
      _subs.add(player.stream.error.listen((err) {
        if (err.trim().isEmpty || _current == null) return;
        _buffering = false;
        _playing = false;
        _error = 'Kituo hakipatikani kwa sasa. Jaribu tena.';
        notifyListeners();
      }));
    } else {
      if (_audioPlayer != null) return;
      final player = AudioPlayer();
      _audioPlayer = player;
      _subs.add(player.onPlayerStateChanged.listen((state) {
        switch (state) {
          case PlayerState.playing:
            _playing = true;
            _buffering = false;
            _error = null;
            break;
          case PlayerState.paused:
          case PlayerState.stopped:
          case PlayerState.completed:
          case PlayerState.disposed:
            _playing = false;
            _buffering = false;
            break;
        }
        notifyListeners();
      }));
    }
  }

  Future<void> playStation(RadioStation station) async {
    final seq = ++_playSeq;
    _current = station;
    _buffering = true;
    _playing = false;
    _error = null;
    _recentIds.remove(station.id);
    _recentIds.insert(0, station.id);
    if (_recentIds.length > 12) _recentIds.removeLast();
    notifyListeners();

    _ensureEngine();
    final url = station.streamUrl.trim();
    if (url.isEmpty) {
      _buffering = false;
      _error = 'Kiungo cha matangazo hakipo.';
      notifyListeners();
      return;
    }

    try {
      if (_useMpv) {
        final mpv = _mpvPlayer!;
        await mpv.setVolume(_volume * 100.0);
        await mpv.open(
          mk.Media(
            url,
            httpHeaders: const {
              'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) LeotenaRadio/1.0',
              'Icy-MetaData': '1',
            },
          ),
          play: true,
        );
      } else {
        final ap = _audioPlayer!;
        await ap.stop();
        if (seq != _playSeq) return;
        await ap.setReleaseMode(ReleaseMode.stop);
        await ap.setVolume(_volume);
        await ap.play(UrlSource(url));
      }
      if (seq != _playSeq) return;
      _buffering = false;
      _playing = true;
      _error = null;
      notifyListeners();
    } catch (_) {
      if (seq != _playSeq) return;
      _buffering = false;
      _playing = false;
      _error = 'Imeshindwa kuunganisha na ${station.name}. Jaribu tena.';
      notifyListeners();
    }
  }

  Future<void> togglePlayPause() async {
    final station = _current;
    if (station == null) return;
    if (_playing || _buffering) {
      await pause();
    } else {
      await playStation(station);
    }
  }

  Future<void> pause() async {
    _playSeq++;
    _buffering = false;
    _playing = false;
    notifyListeners();
    try {
      if (_useMpv) {
        await _mpvPlayer?.pause();
      } else {
        await _audioPlayer?.pause();
      }
    } catch (_) {}
  }

  /// Stops radio completely and hides the floating mini-player.
  Future<void> stop() async {
    _playSeq++;
    _current = null;
    _playing = false;
    _buffering = false;
    _error = null;
    notifyListeners();
    try {
      if (_useMpv) {
        await _mpvPlayer?.stop();
      } else {
        await _audioPlayer?.stop();
      }
    } catch (_) {}
  }

  /// Quietly pauses radio when the user opens a TV channel or movie.
  Future<void> pauseForVideo() async {
    if (!_playing && !_buffering) return;
    await pause();
  }

  Future<void> setVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    notifyListeners();
    try {
      if (_useMpv) {
        await _mpvPlayer?.setVolume(_volume * 100.0);
      } else {
        await _audioPlayer?.setVolume(_volume);
      }
    } catch (_) {}
  }

  Future<void> playRelative(List<RadioStation> list, int delta) async {
    if (list.isEmpty) return;
    final cur = _current;
    if (cur == null) {
      await playStation(list.first);
      return;
    }
    final idx = list.indexWhere((s) => s.id == cur.id);
    final nextIdx = idx < 0 ? 0 : (idx + delta) % list.length;
    await playStation(list[nextIdx < 0 ? nextIdx + list.length : nextIdx]);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _audioPlayer?.dispose();
    _mpvPlayer?.dispose();
    super.dispose();
  }
}
