import 'dart:io';

/// Shared trusted TLS context so every new HTTPS socket reuses the OS root
/// store instead of reloading CryptoAPI / Keychain certificates per connection.
final SecurityContext _trustedSecurityContext =
    SecurityContext(withTrustedRoots: true);

class _DnsCacheEntry {
  final List<InternetAddress> addresses;
  final DateTime expiresAt;
  const _DnsCacheEntry(this.addresses, this.expiresAt);
}

final Map<String, _DnsCacheEntry> _dnsCache = {};
const _dnsCacheTtl = Duration(seconds: 120);

/// HTTP client that ignores the system proxy and reaches the network directly.
///
/// Phone hotspots often install a Windows proxy, or advertise an IPv6 route
/// that never connects. Either one makes playback look like there is no
/// internet while IPv4 still works. IPv4 is tried first; IPv6 is used when
/// IPv4 is missing or refuses the connection.
HttpClient directHttpClient({
  int maxConnectionsPerHost = 16,
  Duration idleTimeout = const Duration(seconds: 60),
}) {
  final io = HttpClient(context: _trustedSecurityContext);
  io.findProxy = (_) => 'DIRECT';
  io.connectionFactory = directConnection;
  io.connectionTimeout = const Duration(seconds: 12);
  io.idleTimeout = idleTimeout;
  io.maxConnectionsPerHost = maxConnectionsPerHost;
  io.badCertificateCallback = (_, __, ___) => false;
  return io;
}

/// Pre-resolves [host] into the in-memory DNS cache (best effort).
Future<void> warmDirectDns(String host) async {
  final trimmed = host.trim();
  if (trimmed.isEmpty) return;
  try {
    await _candidates(trimmed);
  } catch (_) {}
}

Future<ConnectionTask<Socket>> directConnection(
  Uri uri,
  String? proxyHost,
  int? proxyPort,
) {
  Socket? opened;
  var cancelled = false;
  final future = connectDirect(uri).then((socket) {
    opened = socket;
    if (cancelled) {
      socket.destroy();
      throw const SocketException('Connection attempt cancelled');
    }
    return socket;
  });
  return Future.value(
    ConnectionTask.fromSocket(future, () {
      cancelled = true;
      opened?.destroy();
    }),
  );
}

Future<Socket> connectDirect(Uri uri) async {
  final host = uri.host;
  final port = uri.port == 0 ? (uri.scheme == 'https' ? 443 : 80) : uri.port;
  final addresses = await _candidates(host);
  if (addresses.isEmpty) {
    throw SocketException('Failed host lookup: $host');
  }

  Object? lastError;
  for (final address in addresses) {
    try {
      final plain = await Socket.connect(
        address,
        port,
        timeout: const Duration(seconds: 5),
      );
      try {
        plain.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}
      if (uri.scheme != 'https') return plain;
      try {
        return await SecureSocket.secure(
          plain,
          host: host,
          context: _trustedSecurityContext,
        );
      } catch (error) {
        plain.destroy();
        lastError = error;
      }
    } catch (error) {
      lastError = error;
    }
  }
  final error = lastError;
  if (error != null) throw error;
  throw SocketException('Failed to connect: $host');
}

Future<List<InternetAddress>> _candidates(String host) async {
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return [literal];

  final key = host.toLowerCase();
  final now = DateTime.now();
  final cached = _dnsCache[key];
  if (cached != null && cached.expiresAt.isAfter(now) && cached.addresses.isNotEmpty) {
    return cached.addresses;
  }

  // Run IPv4 and IPv6 lookups in parallel instead of sequentially.
  final results = await Future.wait<List<InternetAddress>>([
    _lookup(host, InternetAddressType.IPv4),
    _lookup(host, InternetAddressType.IPv6),
  ]);
  final ordered = <InternetAddress>[...results[0].take(2), ...results[1].take(2)];
  if (ordered.isNotEmpty) {
    _dnsCache[key] = _DnsCacheEntry(ordered, now.add(_dnsCacheTtl));
    return ordered;
  }

  try {
    final any = await InternetAddress.lookup(host).timeout(const Duration(seconds: 4));
    final list = any.take(2).toList();
    if (list.isNotEmpty) {
      _dnsCache[key] = _DnsCacheEntry(list, now.add(_dnsCacheTtl));
    }
    return list;
  } catch (_) {
    return const [];
  }
}

Future<List<InternetAddress>> _lookup(String host, InternetAddressType type) async {
  try {
    return await InternetAddress.lookup(host, type: type).timeout(const Duration(seconds: 3));
  } catch (_) {
    return const [];
  }
}
