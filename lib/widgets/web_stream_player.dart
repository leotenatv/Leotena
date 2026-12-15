import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/models.dart';
import '../player/playback_http_headers.dart';
import '../player/playback_proxy_stub.dart'
    if (dart.library.io) '../player/playback_proxy.dart';
import '../player/stream_url_utils.dart';

typedef StreamStateCallback = void Function({
  bool? playing,
  bool? buffering,
  double? position,
  double? duration,
});

class WebStreamController {
  InAppWebViewController? _web;

  Future<void> play() => _run('window.leotenaPlayer&&window.leotenaPlayer.play&&window.leotenaPlayer.play()');
  Future<void> pause() => _run('window.leotenaPlayer&&window.leotenaPlayer.pause&&window.leotenaPlayer.pause()');
  Future<void> seek(double seconds) =>
      _run('window.leotenaPlayer&&window.leotenaPlayer.seek&&window.leotenaPlayer.seek(${seconds.isFinite ? seconds : 0})');
  Future<void> setQuality(String quality) => _run(
        'window.leotenaPlayer&&window.leotenaPlayer.setQuality&&window.leotenaPlayer.setQuality(${jsonEncode(quality)})',
      );
  Future<void> setLanguage(String language) => _run(
        'window.leotenaPlayer&&window.leotenaPlayer.setLanguage&&window.leotenaPlayer.setLanguage(${jsonEncode(language)})',
      );
  Future<void> setZoom(String mode) => _run(
        'window.leotenaPlayer&&window.leotenaPlayer.setZoom&&window.leotenaPlayer.setZoom(${jsonEncode(mode)})',
      );

  Future<void> _run(String source) async {
    try {
      await _web?.evaluateJavascript(source: source);
    } catch (_) {
      // The view may be closing or reloading; the next state event reconciles UI.
    }
  }
}

/// Plays channel/movie URLs inside a WebView.
///
/// - Direct media (`.m3u8` / `.mpd` / `.mp4` …) → Shaka Player with a real
///   page origin so CORS is not blocked by `about:blank`.
/// - HTML embed / `player.php` pages → loaded as the WebView document itself
///   (these are not manifests; Shaka cannot play them).
class WebStreamPlayer extends StatefulWidget {
  final PlaybackSource source;
  final WebStreamController controller;
  final StreamStateCallback onState;
  final ValueChanged<List<String>> onQualities;
  final ValueChanged<List<String>> onLanguages;
  final ValueChanged<String> onQualityChanged;
  final ValueChanged<String> onLanguageChanged;
  final ValueChanged<String> onError;
  /// True while a bot-check / reCAPTCHA page is showing — host UI must not
  /// cover the WebView or steal taps.
  final ValueChanged<bool> onHumanCheck;

  const WebStreamPlayer({
    super.key,
    required this.source,
    required this.controller,
    required this.onState,
    required this.onQualities,
    required this.onLanguages,
    required this.onQualityChanged,
    required this.onLanguageChanged,
    required this.onError,
    required this.onHumanCheck,
  });

  @override
  State<WebStreamPlayer> createState() => _WebStreamPlayerState();
}

class _WebStreamPlayerState extends State<WebStreamPlayer> {
  bool get _isMediaStream => _looksLikeMediaUrl(widget.source.url);
  Widget? _cachedView;
  String? _cachedUrl;
  String? _proxyOrigin;
  bool _proxyReady = false;
  InAppWebViewController? _embedController;
  Timer? _embedStallTimer;
  int _embedLoadGen = 0;
  int _embedAutoReloads = 0;
  bool _embedPlayingConfirmed = false;

  static const _maxEmbedAutoReloads = 2;
  static const _embedStallTimeout = Duration(milliseconds: 6500);

  // Stable callback slots so the platform WebView is not rebuilt on every
  // parent setState (that rebuild cycle causes Huawei jank / "scratches").
  late StreamStateCallback _onState = widget.onState;
  late ValueChanged<List<String>> _onQualities = widget.onQualities;
  late ValueChanged<List<String>> _onLanguages = widget.onLanguages;
  late ValueChanged<String> _onQualityChanged = widget.onQualityChanged;
  late ValueChanged<String> _onLanguageChanged = widget.onLanguageChanged;
  late ValueChanged<String> _onError = widget.onError;
  late ValueChanged<bool> _onHumanCheck = widget.onHumanCheck;

  @override
  void initState() {
    super.initState();
    final useLocalProxy = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        _isMediaStream;
    if (!useLocalProxy) {
      _proxyReady = true;
      return;
    }
    preconnectLocalPlayback(widget.source.url.trim());
    localPlaybackProxyOrigin().then((origin) {
      if (!mounted) return;
      setState(() {
        _proxyOrigin = origin;
        _proxyReady = true;
        _cachedView = null;
        _cachedUrl = null;
      });
    }).catchError((_) {
      if (!mounted) return;
      setState(() => _proxyReady = true);
    });
  }

  @override
  void dispose() {
    _embedStallTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant WebStreamPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _onState = widget.onState;
    _onQualities = widget.onQualities;
    _onLanguages = widget.onLanguages;
    _onQualityChanged = widget.onQualityChanged;
    _onLanguageChanged = widget.onLanguageChanged;
    _onError = widget.onError;
    _onHumanCheck = widget.onHumanCheck;
    if (oldWidget.source.url.trim() != widget.source.url.trim() ||
        oldWidget.source.clearKey != widget.source.clearKey) {
      _embedStallTimer?.cancel();
      _embedAutoReloads = 0;
      _embedPlayingConfirmed = false;
      _cachedView = null;
      _cachedUrl = null;
    }
  }

  void _armEmbedStallWatchdog(String url, int gen) {
    _embedStallTimer?.cancel();
    if (_isMediaStream) return;
    _embedStallTimer = Timer(_embedStallTimeout, () async {
      if (!mounted || gen != _embedLoadGen || _embedPlayingConfirmed) return;
      if (_embedAutoReloads >= _maxEmbedAutoReloads) return;
      final ctrl = _embedController;
      if (ctrl == null) return;
      try {
        final raw = await ctrl.evaluateJavascript(source: '''
(function () {
  try {
    var html = (document.documentElement && document.documentElement.innerHTML || '').toLowerCase();
    if (html.indexOf('lsrecaptcha') !== -1 || html.indexOf('bot verification') !== -1 ||
        document.querySelector('iframe[src*="recaptcha"],.g-recaptcha,[data-sitekey]')) {
      return 'captcha';
    }
    var v = document.querySelector('video');
    if (v && v.readyState >= 2 && !v.paused && v.currentTime > 0) return 'playing';
    var ov = document.getElementById('playButtonOverlay');
    if (ov && !ov.classList.contains('hidden')) {
      try { ov.click(); } catch (_) {}
    }
    if (v && v.paused) {
      try { var p = v.play(); if (p && p.catch) p.catch(function () {}); } catch (_) {}
    }
    return v ? 'stalled' : 'waiting';
  } catch (_) {
    return 'waiting';
  }
})();
''');
        if (!mounted || gen != _embedLoadGen || _embedPlayingConfirmed) return;
        final state = raw?.toString().replaceAll('"', '').trim() ?? 'waiting';
        if (state == 'captcha') return;
        if (state == 'playing') {
          _embedPlayingConfirmed = true;
          _onState(playing: true, buffering: false);
          return;
        }
        _embedAutoReloads += 1;
        await ctrl.loadUrl(
          urlRequest: URLRequest(
            url: WebUri(url),
            headers: webViewNavigationHeaders(url),
          ),
        );
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.source.url.trim();
    if (url.isEmpty) {
      return const _PlayerMessage(
        icon: Icons.link_off_rounded,
        message: 'Kituo hiki hakina URL ya video.',
      );
    }

    if (!_proxyReady) {
      return const ColoredBox(color: Colors.black);
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) {
      return const _PlayerMessage(
        icon: Icons.desktop_windows_rounded,
        message: 'Web player inatumika kwenye Android, iOS na Web.',
      );
    }

    if (_cachedView != null && _cachedUrl == url) {
      return _cachedView!;
    }
    _cachedUrl = url;
    _cachedView = RepaintBoundary(child: _buildWebView(url));
    return _cachedView!;
  }

  Widget _buildWebView(String url) {
    // Hybrid composition is required for video frames on many Huawei devices.
    // Texture/VirtualDisplay often yields audio-only (blank picture).
    const hybrid = true;

    final settings = InAppWebViewSettings(
      javaScriptEnabled: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      transparentBackground: false,
      disableContextMenu: true,
      supportZoom: false,
      useHybridComposition: hybrid,
      allowsBackForwardNavigationGestures: false,
      iframeAllow: 'accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; fullscreen',
      iframeAllowFullscreen: true,
      allowsLinkPreview: false,
      isInspectable: kDebugMode,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowContentAccess: true,
      allowFileAccess: true,
      domStorageEnabled: true,
      databaseEnabled: false,
      thirdPartyCookiesEnabled: true,
      hardwareAcceleration: true,
      preferredContentMode: UserPreferredContentMode.MOBILE,
      cacheEnabled: true,
      userAgent: playbackUserAgent,
    );

    final playerPage = _proxyOrigin == null
        ? null
        : publishLocalPlayer(_shakaHtml(widget.source, _proxyOrigin));

    return ColoredBox(
      color: Colors.black,
      child: InAppWebView(
        key: ValueKey('${_isMediaStream ? 'media' : 'embed'}|$url|${playerPage ?? ''}'),
        initialUrlRequest: !_isMediaStream
            ? URLRequest(
                url: WebUri(url),
                headers: webViewNavigationHeaders(url),
              )
            : (playerPage != null
                ? URLRequest(url: WebUri(playerPage))
                : null),
        initialData: _isMediaStream && playerPage == null
            ? InAppWebViewInitialData(
                data: _shakaHtml(widget.source, null),
                baseUrl: WebUri(_pageOrigin(url)),
                historyUrl: WebUri(_pageOrigin(url)),
                mimeType: 'text/html',
                encoding: 'utf-8',
              )
            : null,
        initialSettings: settings,
        initialUserScripts: _isMediaStream
            ? null
            : UnmodifiableListView<UserScript>([
                UserScript(
                  source: '(function () {\n'
                      '  var APP_PKG = ${jsonEncode(playbackAppPackage)};\n'
                      r'''
  // Attach X-Requested-With on same-origin fetch/XHR calls so Windows WebView2 and
  // iOS/macOS WKWebView match Android WebView on app-gated gateway handshakes without
  // ever modifying cross-origin CDN media requests.
  function isSameOrigin(targetUrl) {
    try {
      var u = new URL(String(targetUrl || ''), window.location.href);
      return u.origin === window.location.origin;
    } catch (_) {
      return false;
    }
  }
  try {
    if (window.fetch && !window.fetch.__leotenaXrw) {
      var origFetch = window.fetch.bind(window);
      var wrappedFetch = function (input, init) {
        try {
          var target = typeof input === 'string' ? input : (input && input.url);
          if (isSameOrigin(target)) {
            var nextInit = init ? Object.assign({}, init) : {};
            var h = new Headers(nextInit.headers || (typeof input !== 'string' && input && input.headers) || undefined);
            if (!h.has('X-Requested-With')) h.set('X-Requested-With', APP_PKG);
            nextInit.headers = h;
            return origFetch(input, nextInit);
          }
        } catch (_) {}
        return origFetch(input, init);
      };
      wrappedFetch.__leotenaXrw = true;
      window.fetch = wrappedFetch;
    }
  } catch (_) {}
  try {
    if (window.XMLHttpRequest && !XMLHttpRequest.prototype.__leotenaXrw) {
      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__leotenaSameOrigin = isSameOrigin(url);
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        if (this.__leotenaSameOrigin) {
          try { this.setRequestHeader('X-Requested-With', APP_PKG); } catch (_) {}
        }
        return origSend.apply(this, arguments);
      };
      XMLHttpRequest.prototype.__leotenaXrw = true;
    }
  } catch (_) {}

  window.__leotenaShakas = window.__leotenaShakas || [];
  function patchRecaptcha(api) {
    if (!api || api.__leotenaPatched) return api;
    try {
      var ex = api.execute && api.execute.bind(api);
      if (ex) {
        api.execute = function () {
          try { return ex.apply(api, arguments); }
          catch (e) { return undefined; }
        };
      }
      api.__leotenaPatched = true;
    } catch (_) {}
    return api;
  }
  var currentCaptcha;
  try {
    Object.defineProperty(window, 'grecaptcha', {
      configurable: true,
      enumerable: true,
      get: function () { return currentCaptcha; },
      set: function (v) { currentCaptcha = patchRecaptcha(v); }
    });
  } catch (_) {}

  // Capture every Shaka Player created by the embed page so quality/language
  // controls can drive it from Flutter.
  function hookShaka() {
    if (!window.shaka || !window.shaka.Player || window.shaka.Player.__leotenaHooked) {
      return !!(window.shaka && window.shaka.Player);
    }
    try {
      var Orig = window.shaka.Player;
      var Wrapped = class extends Orig {
        constructor() {
          super(...arguments);
          window.__leotenaShaka = this;
          window.__leotenaShakas.push(this);
        }
      };
      Object.keys(Orig).forEach(function (k) {
        try { Wrapped[k] = Orig[k]; } catch (_) {}
      });
      if (Orig.isBrowserSupported) Wrapped.isBrowserSupported = function () { return Orig.isBrowserSupported(); };
      Wrapped.__leotenaHooked = true;
      window.shaka.Player = Wrapped;
      return true;
    } catch (_) {
      try {
        var Orig2 = window.shaka.Player;
        var old = Orig2;
        window.shaka.Player = function () {
          var inst = new old();
          window.__leotenaShaka = inst;
          window.__leotenaShakas.push(inst);
          return inst;
        };
        window.shaka.Player.prototype = old.prototype;
        window.shaka.Player.isBrowserSupported = old.isBrowserSupported.bind(old);
        window.shaka.Player.__leotenaHooked = true;
        return true;
      } catch (__) {
        return false;
      }
    }
  }
  var tries = 0;
  var timer = setInterval(function () {
    if (hookShaka() || ++tries > 80) clearInterval(timer);
  }, 120);
})();
''',
                  injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                ),
              ]),
        onWebViewCreated: (controller) {
          _embedController = controller;
          widget.controller._web = controller;
          _bindHandlers(controller);
        },
        onLoadStart: (_, __) {
          _embedLoadGen += 1;
          _embedPlayingConfirmed = false;
          _onState(playing: false, buffering: true);
          if (!_isMediaStream) {
            _armEmbedStallWatchdog(url, _embedLoadGen);
          }
        },
        onLoadStop: (controller, loadedUrl) async {
          if (_isMediaStream) return;
          final page = await _classifyEmbedPage(controller);
          if (page == _EmbedPage.forbidden) {
            _onHumanCheck(false);
            _onError(
              'Seva ya stream imezuia ufikiaji (403). '
              'Weka URL halisi ya .m3u8/.mpd kwenye LeoAdmin.',
            );
            return;
          }
          if (page == _EmbedPage.captcha) {
            await _prepareCaptchaPage(controller);
            _onState(playing: false, buffering: false);
            _onHumanCheck(true);
            return;
          }
          _onHumanCheck(false);
          await _injectEmbedHelpers(controller);
          _onState(playing: true, buffering: false);
          _onLanguages(const ['sw', 'en']);
          _onQualities(const ['360p', '480p', '720p', '1080p', 'Auto']);
          _onLanguageChanged('sw');
          _onQualityChanged('360p');
        },
        onReceivedError: (_, request, error) {
          final isMain = request.isForMainFrame ?? true;
          if (isMain && !_isMediaStream) {
            _onError(error.description);
          }
        },
        onReceivedHttpError: (_, request, response) {
          final isMain = request.isForMainFrame ?? true;
          if (!isMain) return;
          final code = response.statusCode ?? 0;
          if (code == 403) {
            _onError(
              'Seva ya stream imezuia ufikiaji (403). '
              'Weka URL halisi ya .m3u8/.mpd kwenye LeoAdmin.',
            );
            return;
          }
          if (_isMediaStream && code >= 400) {
            _onError('HTTP $code — stream haipatikani.');
          }
        },
        onConsoleMessage: (_, msg) {
          if (kDebugMode && msg.messageLevel == ConsoleMessageLevel.ERROR) {
            final text = msg.message;
            if (text.contains('grecaptcha') || text.contains('requestStorageAccess')) return;
            debugPrint('WebPlayer: $text');
          }
        },
      ),
    );
  }

  void _bindHandlers(InAppWebViewController controller) {
    controller.addJavaScriptHandler(
      handlerName: 'playerState',
      callback: (args) {
        if (args.isEmpty || args.first is! Map) return null;
        final data = Map<String, dynamic>.from(args.first as Map);
        final isPlaying = data['playing'] as bool?;
        final isBuffering = data['buffering'] as bool?;
        final pos = (data['position'] as num?)?.toDouble();
        if (isPlaying == true && isBuffering == false && (pos == null || pos > 0)) {
          _embedPlayingConfirmed = true;
          _embedStallTimer?.cancel();
        }
        _onState(
          playing: isPlaying,
          buffering: isBuffering,
          position: pos,
          duration: (data['duration'] as num?)?.toDouble(),
        );
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'playerTracks',
      callback: (args) {
        if (args.isEmpty || args.first is! Map) return null;
        final data = Map<String, dynamic>.from(args.first as Map);
        final qualities = (data['qualities'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        final languages = (data['languages'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        _onQualities(qualities);
        _onLanguages(languages);
        final quality = data['activeQuality'] as String?;
        final language = data['activeLanguage'] as String?;
        if (quality != null) _onQualityChanged(quality);
        if (language != null && language.isNotEmpty) {
          _onLanguageChanged(language);
        }
        return null;
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'playerError',
      callback: (args) {
        _onError(args.isEmpty ? 'Video haikuweza kuchezwa.' : args.first.toString());
        return null;
      },
    );
  }

  /// Classifies remote HTML documents so we do not treat 403 pages as video.
  Future<_EmbedPage> _classifyEmbedPage(InAppWebViewController controller) async {
    try {
      final result = await controller.evaluateJavascript(source: r'''
(function () {
  var title = (document.title || '').toLowerCase();
  var body = (document.body && (document.body.innerText || document.body.textContent) || '').toLowerCase();
  var html = (document.documentElement && document.documentElement.innerHTML || '').toLowerCase();
  if (html.indexOf('bot verification') !== -1 || html.indexOf('lsrecaptcha') !== -1) return 'captcha';
  if (title.indexOf('403') !== -1 || title.indexOf('forbidden') !== -1 || title.indexOf('app haijatambuliwa') !== -1) return 'forbidden';
  if (body.indexOf('access to this resource on the server is denied') !== -1) return 'forbidden';
  if (body.indexOf('authorized app required') !== -1 || body.indexOf('app haijatambuliwa') !== -1) return 'forbidden';
  if (body.indexOf('403') !== -1 && body.indexOf('forbidden') !== -1) return 'forbidden';
  if (!document.querySelector('video,iframe,player,.player,#player,.video-js,source')) {
    if (body.length < 400 && (body.indexOf('denied') !== -1 || body.indexOf('forbidden') !== -1)) {
      return 'forbidden';
    }
  }
  return 'ok';
})();
''');
      switch (result?.toString()) {
        case 'forbidden':
          return _EmbedPage.forbidden;
        case 'captcha':
          return _EmbedPage.captcha;
        default:
          return _EmbedPage.ok;
      }
    } catch (_) {
      return _EmbedPage.ok;
    }
  }

  /// Make the LiteSpeed reCAPTCHA checkbox usable inside a landscape WebView.
  Future<void> _prepareCaptchaPage(InAppWebViewController controller) async {
    try {
      await controller.evaluateJavascript(source: r'''
(function () {
  if (window.__leotenaCaptchaReady) return;
  window.__leotenaCaptchaReady = true;

  // Host page calls execute() on a normal checkbox captcha — neutralize it.
  if (window.grecaptcha && grecaptcha.execute && !grecaptcha.__leotenaPatched) {
    var ex = grecaptcha.execute.bind(grecaptcha);
    grecaptcha.execute = function () {
      try { return ex.apply(grecaptcha, arguments); }
      catch (e) { return undefined; }
    };
    grecaptcha.__leotenaPatched = true;
  }

  var css = document.createElement('style');
  css.textContent = [
    'html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;overflow:auto!important;background:#f5f7fa!important}',
    '.panel{position:relative!important;z-index:2147483000!important;margin:3vh auto!important;max-width:min(440px,94vw)!important;background:#fff!important;box-shadow:0 8px 28px rgba(0,0,0,.18)!important}',
    '.title{color:#222!important}',
    '.recaptcha-center{margin-left:auto!important;margin-right:auto!important;display:flex!important;justify-content:center!important}',
    'iframe[src*="recaptcha"],div[class*="g-recaptcha"],#recaptchadiv{position:relative!important;z-index:2147483646!important;pointer-events:auto!important}',
    /* Google challenge popup iframe */
    'iframe[src*="bframe"],iframe[title*="recaptcha"],iframe[title*="challenge"]{z-index:2147483647!important;pointer-events:auto!important}'
  ].join('');
  document.documentElement.appendChild(css);

  window.leotenaPlayer = {
    play: function () {},
    pause: function () {},
    seek: function () {},
    setQuality: function () {},
    setLanguage: function () {},
    setZoom: function () {}
  };
})();
''');
    } catch (_) {}
  }

  /// Make remote HTML players fill the screen and wire play/quality/language.
  Future<void> _injectEmbedHelpers(InAppWebViewController controller) async {
    try {
      await controller.evaluateJavascript(source: r'''
(function () {
  if (window.__leotenaEmbedReady) return;
  var t = (document.title || '').toLowerCase();
  var h = (document.documentElement && document.documentElement.innerHTML || '').toLowerCase();
  if (t.indexOf('forbidden') !== -1 || t.indexOf('403') !== -1) return;
  if (h.indexOf('lsrecaptcha') !== -1 || h.indexOf('bot verification') !== -1) return;

  window.__leotenaEmbedReady = true;

  var css = document.createElement('style');
  css.id = '__leotenaContainCss';
  css.textContent = [
    'html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;overflow:hidden!important;background:#000!important}',
    'iframe,video,.video-js,player,.player,#player,#vjs_video_3,.shaka-video-container,canvas{position:fixed!important;inset:0!important;width:100%!important;height:100%!important;max-width:100%!important;max-height:100%!important;border:0!important;object-fit:contain!important;-webkit-object-fit:contain!important;background:#000!important;z-index:1!important;opacity:1!important;visibility:visible!important}',
    'video,.shaka-video,.video-js video{object-fit:contain!important;-webkit-object-fit:contain!important}',
    '@media (orientation:landscape){video,.shaka-video,.shaka-video-container video{object-fit:contain!important;-webkit-object-fit:contain!important}}',
    'video{pointer-events:none!important}',
    'header,nav,footer,.ads,.ad,.banner,.navbar,.top-bar,.topbar,.channel-title,.player-title,.back-btn,.back-button,[class*="back-button"],[class*="backBtn"]{display:none!important;visibility:hidden!important;opacity:0!important;pointer-events:none!important}'
  ].join('');
  document.documentElement.appendChild(css);
  function forceContain() {
    var mode = window.__leotenaZoomMode || 'contain';
    var fit = mode === 'fill' ? 'cover' : (mode === 'stretched' ? 'fill' : 'contain');
    var vids = document.querySelectorAll('video');
    for (var i = 0; i < vids.length; i++) {
      try {
        vids[i].style.setProperty('object-fit', fit, 'important');
        vids[i].style.setProperty('max-width', '100%', 'important');
        vids[i].style.setProperty('max-height', '100%', 'important');
      } catch (_) {}
    }
  }
  forceContain();
  setInterval(forceContain, 2000);

  function pickVideo() {
    return document.querySelector('video');
  }

  function languageCode(value) {
    return (value || 'und').toLowerCase().split('-')[0];
  }

  function getShaka() {
    if (window.__leotenaShaka && typeof window.__leotenaShaka.getVariantTracks === 'function') {
      return window.__leotenaShaka;
    }
    if (window.__leotenaShakas && window.__leotenaShakas.length) {
      for (var i = window.__leotenaShakas.length - 1; i >= 0; i--) {
        var p = window.__leotenaShakas[i];
        if (p && typeof p.getVariantTracks === 'function') return p;
      }
    }
    var names = ['__K2_P2P_ACTIVE_SHAKA__', 'player', 'shakaPlayer', 'Player', 'videoPlayer', 'splayer', 'tvPlayer'];
    for (var n = 0; n < names.length; n++) {
      var cand = window[names[n]];
      if (cand && typeof cand.getVariantTracks === 'function') return cand;
    }
    return null;
  }

  function trackHeight(track) {
    if (track && track.height) return track.height;
    var bw = track && track.bandwidth ? track.bandwidth : 0;
    if (bw <= 0) return 0;
    if (bw < 900000) return 360;
    if (bw < 1800000) return 480;
    if (bw < 3500000) return 720;
    return 1080;
  }

  function pickClosest(tracks, target) {
    if (!tracks || !tracks.length) return null;
    var best = null, bestDiff = 1e9;
    for (var i = 0; i < tracks.length; i++) {
      var d = Math.abs(trackHeight(tracks[i]) - target);
      if (d < bestDiff) { bestDiff = d; best = tracks[i]; }
    }
    return best;
  }

  function emitTracks(activeQuality, activeLanguage) {
    try {
      var player = getShaka();
      var qualities = ['360p','480p','720p','1080p','Auto'];
      var quality = activeQuality || '360p';
      var lang = activeLanguage || 'sw';
      if (player) {
        var tracks = player.getVariantTracks() || [];
        var heights = [];
        tracks.forEach(function (tr) {
          var ht = trackHeight(tr);
          if (ht && heights.indexOf(ht) === -1) heights.push(ht);
        });
        heights.sort(function (a,b) { return a - b; });
        if (heights.length) {
          qualities = heights.map(function (x) { return x + 'p'; }).concat(['Auto']);
        }
        var abr = false;
        try { abr = !!(player.getConfiguration().abr && player.getConfiguration().abr.enabled); } catch (_) {}
        var active = tracks.filter(function (tr) { return tr.active; })[0];
        if (abr) quality = 'Auto';
        else if (active) quality = trackHeight(active) + 'p';
      }
      if (window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('playerTracks', {
          qualities: qualities,
          languages: ['sw','en'],
          activeQuality: quality,
          activeLanguage: lang
        });
      }
    } catch (_) {}
  }

  function applyShakaQuality(value, isStartup) {
    var player = getShaka();
    if (!player) return false;
    try {
      if (value === 'Auto') {
        player.configure({ abr: { enabled: true, restrictions: { maxHeight: 1080 } } });
        emitTracks('Auto');
        return true;
      }
      var target = parseInt(value, 10) || 480;
      var tracks = player.getVariantTracks() || [];
      if (!tracks.length) return false;
      var chosen = pickClosest(tracks, target);
      if (!chosen) return false;
      if (isStartup && chosen.active) {
        emitTracks(trackHeight(chosen) + 'p');
        return true;
      }
      player.configure({ abr: { enabled: false, restrictions: { maxHeight: 2160 } } });
      var clearBuf = !isStartup;
      try { player.selectVariantTrack(chosen, clearBuf); }
      catch (_) { try { player.selectVariantTrack(chosen, false); } catch (__) {} }
      emitTracks(trackHeight(chosen) + 'p');
      return true;
    } catch (_) {
      return false;
    }
  }

  function applyHlsQuality(value) {
    try {
      if (!window.hls || !window.hls.levels || !window.hls.levels.length) return false;
      if (value === 'Auto') { window.hls.currentLevel = -1; emitTracks('Auto'); return true; }
      var target = parseInt(value, 10) || 480;
      var best = 0, bestDiff = 1e9;
      window.hls.levels.forEach(function (lvl, i) {
        var d = Math.abs((lvl.height || 0) - target);
        if (d < bestDiff) { bestDiff = d; best = i; }
      });
      window.hls.currentLevel = best;
      var h = window.hls.levels[best] && window.hls.levels[best].height;
      emitTracks((h || target) + 'p');
      return true;
    } catch (_) {
      return false;
    }
  }

  function applyLanguage(value) {
    var code = (value === 'en') ? 'en' : 'sw';
    var player = getShaka();
    if (player) {
      try { player.selectAudioLanguage(code); } catch (_) {}
      try {
        var tracks = player.getVariantTracks() || [];
        var langTracks = tracks.filter(function (tr) { return languageCode(tr.language) === code; });
        if (langTracks.length) {
          var active = tracks.filter(function (tr) { return tr.active; })[0];
          var target = active ? trackHeight(active) : 360;
          var chosen = pickClosest(langTracks, target);
          if (chosen && !chosen.active) {
            player.configure({ abr: { enabled: false } });
            try { player.selectVariantTrack(chosen, false); } catch (_) {}
          }
        }
      } catch (_) {}
      emitTracks(null, code);
      return;
    }
    try {
      var v = pickVideo();
      if (!v || !v.audioTracks) return;
      for (var i = 0; i < v.audioTracks.length; i++) {
        var at = v.audioTracks[i];
        var lang = (at.language || at.label || '').toLowerCase();
        at.enabled = lang.indexOf(code) === 0 || (code === 'sw' && (lang.indexOf('sw') === 0 || lang.indexOf('swa') === 0));
      }
      emitTracks(null, code);
    } catch (_) {}
  }

  window.leotenaPlayer = {
    play: function () {
      var v = pickVideo();
      if (v) { try { v.muted = false; v.play(); } catch (_) {} }
    },
    pause: function () {
      var v = pickVideo();
      if (v) { try { v.pause(); } catch (_) {} }
    },
    seek: function () {},
    setQuality: function (value) {
      if (applyShakaQuality(value)) return;
      if (applyHlsQuality(value)) return;
      // Retry shortly — embed Shaka may not be ready on first tap.
      setTimeout(function () {
        if (!applyShakaQuality(value)) applyHlsQuality(value);
      }, 400);
    },
    setLanguage: function (value) {
      applyLanguage(value);
    },
    setZoom: function (mode) {
      var m = (mode || 'contain').toLowerCase();
      if (m === 'cover' || m === 'zoom') m = 'fill';
      if (m === 'stretch') m = 'stretched';
      if (m === 'fit') m = 'normal';
      window.__leotenaZoomMode = m;
      forceContain();
    }
  };

  function emit(force) {
    var v = pickVideo();
    try {
      if (window.flutter_inappwebview) {
        window.flutter_inappwebview.callHandler('playerState', {
          playing: v ? (!v.paused && !v.ended) : true,
          buffering: v ? (v.readyState < 3) : false,
          position: v && isFinite(v.currentTime) ? v.currentTime : 0,
          duration: v && isFinite(v.duration) ? v.duration : 0
        });
      }
    } catch (_) {}
  }

  emitTracks('360p', 'sw');
  // Apply defaults once Shaka has loaded tracks (never interrupt mid-load).
  var waits = 0;
  var readyTimer = setInterval(function () {
    waits++;
    var sp = getShaka();
    var hasTracks = false;
    try { hasTracks = !!(sp && sp.getVariantTracks && sp.getVariantTracks().length > 0); } catch (_) {}
    if (hasTracks || waits > 40) {
      clearInterval(readyTimer);
      if (hasTracks) {
        applyShakaQuality('360p', true);
        applyLanguage('sw');
        emitTracks('360p', 'sw');
      }
    }
  }, 250);

  var v = pickVideo();
  if (v) {
    ['play','pause','playing','waiting','stalled','timeupdate','ended'].forEach(function (n) {
      v.addEventListener(n, function () { emit(n !== 'timeupdate'); });
    });
    try { v.muted = false; var p = v.play(); if (p && p.catch) p.catch(function(){}); } catch (_) {}
  }
  emit(true);
  setInterval(function () { emit(false); }, 2500);
})();
''');
    } catch (_) {}
  }

  String _shakaHtml(PlaybackSource source, String? proxyOrigin) {
    final sourceJson = jsonEncode(source.url.trim());
    final headersJson = jsonEncode(mergePlaybackHeaders(source.url.trim()));
    final clearKeys = <String, String>{};
    if (source.drm == ChannelDrm.clearkey) {
      final parts = source.clearKey.split(':');
      if (parts.length == 2 && parts[0].trim().isNotEmpty && parts[1].trim().isNotEmpty) {
        // Shaka expects hex KID/key without dashes.
        final kid = parts[0].trim().replaceAll('-', '').toLowerCase();
        final key = parts[1].trim().replaceAll('-', '').toLowerCase();
        clearKeys[kid] = key;
      }
    }
    final clearKeysJson = jsonEncode(clearKeys);
    final proxyJs = jsonEncode(proxyOrigin ?? '');
    final referrerMeta = proxyOrigin == null
        ? ''
        : '<meta name="referrer" content="no-referrer">';
    final streamOrigin = _pageOrigin(source.url);
    final preconnectTag = (proxyOrigin == null &&
            streamOrigin.startsWith('http') &&
            !streamOrigin.contains('localhost'))
        ? '<link rel="preconnect" href="$streamOrigin" crossorigin>'
        : '';

    return '''
<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
  $referrerMeta
  <link rel="preconnect" href="https://cdn.jsdelivr.net" crossorigin>
  $preconnectTag
  <style>
    html,body{margin:0;width:100%;height:100%;overflow:hidden;background:#000}
    video{position:fixed;inset:0;width:100vw;height:100vh;object-fit:contain;background:#000;pointer-events:none}
  </style>
  <script src="https://cdn.jsdelivr.net/npm/shaka-player@4.16.12/dist/shaka-player.compiled.js" onerror="var s=document.createElement('script');s.src='https://unpkg.com/shaka-player@4.16.12/dist/shaka-player.compiled.js';document.head.appendChild(s);"></script>
</head>
<body>
  <video id="video" autoplay playsinline webkit-playsinline muted poster=""></video>
  <script>
    const video = document.getElementById('video');
    const requestHeaders = $headersJson;
    const proxyOrigin = $proxyJs;
    function proxify(uri) {
      if (!proxyOrigin || !uri) return uri;
      if (uri.indexOf(proxyOrigin) === 0) return uri;
      if (uri.indexOf('http://') !== 0 && uri.indexOf('https://') !== 0) return uri;
      return proxyOrigin + 'p?u=' + encodeURIComponent(uri);
    }
    let player = null;
    let lastStateAt = 0;
    let started = false;
    let preferredLang = 'sw';
    let preferredQuality = '360p';

    function applyZoom(mode) {
      var m = (mode || 'contain').toLowerCase();
      if (m === 'cover' || m === 'zoom') m = 'fill';
      if (m === 'stretch') m = 'stretched';
      if (m === 'fit') m = 'normal';
      window.__leotenaZoomMode = m;
      var fit = m === 'fill' ? 'cover' : (m === 'stretched' ? 'fill' : 'contain');
      video.style.setProperty('object-fit', fit, 'important');
    }

    function call(name, payload) {
      try {
        if (window.flutter_inappwebview) {
          window.flutter_inappwebview.callHandler(name, payload);
        }
      } catch (_) {}
    }
    function errorText(error) {
      if (!error) return 'Video haikuweza kuchezwa.';
      if (error.detail) error = error.detail;
      return error.message || ('Shaka error ' + (error.code || 'unknown'));
    }
    function emitState(force) {
      const now = Date.now();
      if (!force && now - lastStateAt < 800) return;
      lastStateAt = now;
      call('playerState', {
        playing: !video.paused && !video.ended,
        buffering: video.readyState < 3,
        position: Number.isFinite(video.currentTime) ? video.currentTime : 0,
        duration: Number.isFinite(video.duration) ? video.duration : 0
      });
    }
    function languageCode(value) {
      return (value || 'und').toLowerCase().split('-')[0];
    }
    function trackHeight(track) {
      if (track && track.height) return track.height;
      const bw = track && track.bandwidth ? track.bandwidth : 0;
      if (bw <= 0) return 0;
      if (bw < 900000) return 360;
      if (bw < 1800000) return 480;
      if (bw < 3500000) return 720;
      return 1080;
    }
    function pickClosestTrack(tracks, targetHeight) {
      if (!tracks.length) return null;
      let exact = tracks.find(t => trackHeight(t) === targetHeight);
      if (exact) return exact;
      return tracks.slice().sort((a, b) =>
        Math.abs(trackHeight(a) - targetHeight) - Math.abs(trackHeight(b) - targetHeight)
      )[0];
    }
    function tracksForLang(lang) {
      const all = player.getVariantTracks();
      const code = languageCode(lang);
      const matched = all.filter(t => languageCode(t.language) === code);
      return matched.length ? matched : all;
    }
    function emitTracks() {
      if (!player) return;
      const tracks = player.getVariantTracks();
      const heights = [...new Set(tracks.map(t => trackHeight(t)).filter(Boolean))].sort((a,b) => a-b);
      const base = [360, 480, 720, 1080];
      const merged = [...new Set([...base, ...heights])].sort((a,b) => a-b);
      const qualities = [...merged.map(h => h + 'p'), 'Auto'];
      const active = tracks.find(t => t.active);
      const abr = player.getConfiguration().abr.enabled;
      const activeHeight = active ? trackHeight(active) + 'p' : preferredQuality;
      call('playerTracks', {
        qualities,
        languages: ['sw', 'en'],
        activeQuality: abr ? 'Auto' : activeHeight,
        activeLanguage: preferredLang
      });
    }
    async function unmutePlay() {
      try {
        video.muted = false;
        await video.play();
      } catch (_) {
        try { await video.play(); } catch (__) {}
      }
    }
    function applyQuality(value) {
      if (!player) return false;
      preferredQuality = value || '360p';
      if (preferredQuality === 'Auto') {
        player.configure({
          abr: { enabled: true, restrictions: { maxHeight: 1080 }, defaultBandwidthEstimate: 800000 }
        });
        return true;
      }
      const target = parseInt(preferredQuality, 10) || 360;
      // Lift any start-up height cap so 720p/1080p can be selected.
      player.configure({ abr: { enabled: false, restrictions: { maxHeight: 2160 } } });
      const pool = tracksForLang(preferredLang);
      const chosen = pickClosestTrack(pool, target);
      if (!chosen) return false;
      try {
        player.selectVariantTrack(chosen, /* clearBuffer */ false);
      } catch (_) {
        try { player.selectVariantTrack(chosen, false); } catch (__) { return false; }
      }
      preferredQuality = trackHeight(chosen) + 'p';
      return true;
    }
    function applyLanguage(value) {
      if (!player) return;
      preferredLang = (value === 'en') ? 'en' : 'sw';
      try { player.selectAudioLanguage(preferredLang); } catch (_) {}
      applyQuality(preferredQuality);
    }

    window.leotenaPlayer = {
      play: () => unmutePlay(),
      pause: () => video.pause(),
      seek: value => {
        if (Number.isFinite(value) && Number.isFinite(video.duration)) video.currentTime = value;
      },
      setQuality: value => {
        applyQuality(value);
        setTimeout(emitTracks, 150);
      },
      setLanguage: value => {
        applyLanguage(value);
        setTimeout(emitTracks, 180);
      },
      setZoom: value => applyZoom(value)
    };

    ['play','pause','playing','waiting','stalled','seeking','seeked','timeupdate','durationchange','ended']
      .forEach(name => video.addEventListener(name, () => emitState(name !== 'timeupdate')));

    async function loadNative() {
      video.removeAttribute('src');
      video.src = proxify($sourceJson);
      video.load();
      await unmutePlay();
      emitState(true);
      started = true;
      call('playerTracks', {
        qualities: ['360p','480p','720p','1080p','Auto'],
        languages: ['sw','en'],
        activeQuality: '360p',
        activeLanguage: 'sw'
      });
    }

    async function init() {
      if (started) return;
      try {
        if (typeof shaka === 'undefined') throw new Error('Shaka haikupakiwa');
        shaka.polyfill.installAll();
        if (!shaka.Player.isBrowserSupported()) throw new Error('Kifaa hiki hakitumii Shaka Player.');
        player = new shaka.Player();
        await player.attach(video);
        player.getNetworkingEngine().registerRequestFilter(function(type, request) {
          if (request.uris && request.uris.length) {
            request.uris = request.uris.map(proxify);
          }
          // When proxied, PlaybackProxy applies the full mobile/fallback header set upstream.
          // When direct in a browser/WebView, NEVER attach forbidden headers (User-Agent,
          // Referer, Origin, Sec-Fetch-*, Connection) or non-CORS-safelisted headers
          // (X-Requested-With, Accept-Language) — they trigger CORS OPTIONS preflight 403s
          // and double segment latency. Only pass explicit auth tokens when present.
          if (proxyOrigin) return;
          var headers = requestHeaders || {};
          Object.keys(headers).forEach(function(name) {
            if (headers[name] == null) return;
            var lower = String(name).toLowerCase();
            if (lower === 'authorization' || lower === 'nv-authorizations') {
              request.headers[name] = String(headers[name]);
            }
          });
        });
        player.addEventListener('error', event => {
          loadNative().catch(() => call('playerError', errorText(event)));
        });
        player.addEventListener('trackschanged', emitTracks);
        player.addEventListener('variantchanged', emitTracks);
        player.addEventListener('adaptation', emitTracks);
        player.addEventListener('buffering', event => call('playerState', {
          playing: !video.paused,
          buffering: !!event.buffering,
          position: video.currentTime || 0,
          duration: Number.isFinite(video.duration) ? video.duration : 0
        }));
        player.configure({
          abr: {
            enabled: false,
            defaultBandwidthEstimate: 900000,
            restrictions: { maxHeight: 360 }
          },
          preferredAudioLanguage: 'sw',
          preferredTextLanguage: 'sw',
          streaming: {
            rebufferingGoal: 0.8,
            bufferingGoal: 14,
            bufferBehind: 15,
            smallGapLimit: 0.5,
            jumpLargeGaps: true,
            stallEnabled: true,
            stallThreshold: 1.0,
            stallSkip: 0.1,
            ignoreTextStreamFailures: true,
            useNativeHlsOnSafari: true,
            retryParameters: { maxAttempts: 6, baseDelay: 150, backoffFactor: 1.4, timeout: 10000 }
          },
          manifest: {
            retryParameters: { maxAttempts: 6, baseDelay: 120, backoffFactor: 1.4, timeout: 10000 }
          },
          drm: { clearKeys: $clearKeysJson }
        });
        await player.load(proxify($sourceJson));
        started = true;
        applyLanguage('sw');
        // Allow picking higher ladders after the fast 360p startup.
        try { player.configure({ abr: { restrictions: { maxHeight: 1080 } } }); } catch (_) {}
        emitTracks();
        emitState(true);
        await unmutePlay();
      } catch (error) {
        try {
          if (player) { try { await player.destroy(); } catch (_) {} player = null; }
          await loadNative();
        } catch (_) {
          call('playerError', errorText(error));
        }
      }
    }
    document.addEventListener('flutterInAppWebViewPlatformReady', init, {once:true});
    setTimeout(() => { if (!started) init(); }, 120);
  </script>
</body>
</html>
''';
  }
}

enum _EmbedPage { ok, forbidden, captcha }

bool _looksLikeMediaUrl(String raw) {
  final url = raw.trim();
  if (url.isEmpty) return false;
  // Gateway / embed pages load as HTML; everything else goes through Shaka/Exo path.
  return !useWebViewForUrl(url);
}

String _pageOrigin(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return 'https://localhost/';
  }
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port/';
}

class _PlayerMessage extends StatelessWidget {
  final IconData icon;
  final String message;

  const _PlayerMessage({required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white54, size: 44),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}
