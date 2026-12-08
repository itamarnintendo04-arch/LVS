// LAN protocol between LVS devices.
//
//  HTTP  :47321  share server (computer / phone) and pairing server (TV)
//  HTTP  :47322  USB sync server on the phone, loopback only (reached from the
//                computer through `adb forward` or `iproxy` over the cable)
//  UDP   :47320  discovery of devices of the same account on the network

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'account.dart';
import 'library.dart';

const _json = 'application/json; charset=utf-8';

bool _safeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var r = 0;
  for (var i = 0; i < a.length; i++) {
    r |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return r == 0;
}

Future<void> _sendJson(HttpResponse res, Object body, {int status = 200}) async {
  res.statusCode = status;
  res.headers.contentType = ContentType.parse(_json);
  res.write(jsonEncode(body));
  await res.close();
}

Future<Map<String, dynamic>> _readJson(HttpRequest req, {int max = 1 << 20}) async {
  final bytes = <int>[];
  await for (final c in req) {
    bytes.addAll(c);
    if (bytes.length > max) throw const FormatException('body too large');
  }
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

String _mimeFor(String path) {
  final ext = path.split('.').last.toLowerCase();
  return switch (ext) {
    'mkv' || 'mks' => 'video/x-matroska',
    'mka' => 'audio/x-matroska',
    'srt' => 'application/x-subrip; charset=utf-8',
    'ass' => 'text/x-ssa; charset=utf-8',
    _ => 'application/octet-stream',
  };
}

/// Streams a file with HTTP Range support (needed for seeking in players).
Future<void> serveFile(HttpRequest req, File file) async {
  final res = req.response;
  if (!await file.exists()) {
    res.statusCode = HttpStatus.notFound;
    await res.close();
    return;
  }
  final length = await file.length();
  res.headers
    ..set(HttpHeaders.acceptRangesHeader, 'bytes')
    ..set(HttpHeaders.contentTypeHeader, _mimeFor(file.path));
  var start = 0, end = length - 1;
  final range = req.headers.value(HttpHeaders.rangeHeader);
  if (range != null && range.startsWith('bytes=')) {
    final spec = range.substring(6).split(',').first.trim();
    final dash = spec.indexOf('-');
    final a = spec.substring(0, dash), b = spec.substring(dash + 1);
    if (a.isEmpty) {
      start = length - (int.tryParse(b) ?? 0);
    } else {
      start = int.tryParse(a) ?? 0;
      if (b.isNotEmpty) end = int.tryParse(b) ?? end;
    }
    if (start < 0) start = 0;
    if (end >= length) end = length - 1;
    if (start > end || start >= length) {
      res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$length');
      await res.close();
      return;
    }
    res.statusCode = HttpStatus.partialContent;
    res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$length');
  }
  res.contentLength = length == 0 ? 0 : end - start + 1;
  if (req.method == 'HEAD' || length == 0) {
    await res.close();
    return;
  }
  try {
    await res.addStream(file.openRead(start, end + 1));
  } catch (_) {
    // Client went away (player seeked) – normal.
  }
  await res.close();
}

/// Handles one TV pairing request; returns true if accepted.
typedef PairHandler = Future<bool> Function(String code, Account account);

/// HTTP server: library sharing (computer, phone) and pairing (TV).
class LvsServer {
  LvsServer({
    required this.deviceId,
    required this.deviceName,
    required this.kind,
    required this.accountGetter,
    this.library,
  });

  final String deviceId;
  String deviceName;
  final DeviceKind kind;
  final Account? Function() accountGetter;
  final Library? library;

  /// Set while the TV shows its pairing QR.
  PairHandler? pairHandler;

  HttpServer? _server;
  int get port => _server?.port ?? kHttpPort;
  bool get running => _server != null;

  Future<void> start({int port = kHttpPort}) async {
    if (_server != null) return;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
    } on SocketException {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0); // port busy
    }
    _server!.listen((req) => _handle(req).catchError((Object _) {
          try {
            req.response.statusCode = HttpStatus.internalServerError;
            req.response.close();
          } catch (_) {}
        }));
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  bool _authorized(HttpRequest req) {
    final acc = accountGetter();
    if (acc == null) return false;
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final token = auth.startsWith('Bearer ')
        ? auth.substring(7)
        : (req.uri.queryParameters['t'] ?? '');
    return _safeEquals(token, acc.secret);
  }

  Future<void> _handle(HttpRequest req) async {
    final seg = req.uri.pathSegments;
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');

    if (seg.length == 2 && seg[0] == 'api' && seg[1] == 'hello') {
      return await _sendJson(res, {
        'app': 'lvs',
        'v': 1,
        'id': deviceId,
        'name': deviceName,
        'kind': kind.name,
        'account': accountGetter()?.id,
        'pairing': pairHandler != null,
      });
    }

    if (seg.length == 2 && seg[0] == 'api' && seg[1] == 'pair' && req.method == 'POST') {
      final handler = pairHandler;
      if (handler == null) return await _sendJson(res, {'error': 'not pairing'}, status: 409);
      final body = await _readJson(req);
      final ok = await handler(
        (body['code'] as String?) ?? '',
        Account.fromJson((body['account'] as Map).cast<String, dynamic>()),
      );
      return await _sendJson(res, ok ? {'ok': true, 'id': deviceId, 'name': deviceName} : {'error': 'bad code'},
          status: ok ? 200 : 403);
    }

    if (!_authorized(req)) {
      return await _sendJson(res, {'error': 'unauthorized'}, status: HttpStatus.unauthorized);
    }
    final lib = library;

    if (seg.length == 2 && seg[0] == 'api' && seg[1] == 'library') {
      return await _sendJson(res, {
        'device': {'id': deviceId, 'name': deviceName, 'kind': kind.name},
        'items': lib?.items.map((i) => i.toJson(forNetwork: true)).toList() ?? [],
      });
    }

    // /media/<id>/source  and  /media/<id>/track/<n>/<index>
    if (lib != null && seg.length >= 3 && seg[0] == 'media') {
      final item = lib.byId(seg[1]);
      if (item != null && seg[2] == 'source' && seg.length == 3) {
        return serveFile(req, File(item.sourcePath));
      }
      if (item != null && seg[2] == 'track' && seg.length == 5) {
        final f = lib.extractedFile(item.id, int.tryParse(seg[3]) ?? -1,
            int.tryParse(seg[4]) ?? -1);
        if (f != null) return serveFile(req, f);
      }
    }
    return await _sendJson(res, {'error': 'not found'}, status: 404);
  }
}

/// Asks the user whether to accept an account coming over USB.
typedef UsbConfirm = Future<bool> Function(DeviceInfo from, Account account);

/// Phone side of the USB link. Only accepts loopback connections, i.e. those
/// tunnelled from the computer through `adb forward` / `iproxy`.
class UsbSyncServer {
  UsbSyncServer({required this.store, required this.confirm, required this.onSynced});

  final AccountStore store;
  final UsbConfirm confirm;
  final void Function(Account) onSynced;
  HttpServer? _server;
  bool _busy = false;

  Future<void> start() async {
    if (_server != null) return;
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, kUsbPort, shared: true);
    } on SocketException {
      return; // already running (e.g. second engine) – ignore
    }
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final remote = req.connectionInfo?.remoteAddress;
    if (remote == null || !remote.isLoopback) {
      res.statusCode = HttpStatus.forbidden;
      return res.close();
    }
    final seg = req.uri.pathSegments;
    try {
      if (seg.length == 2 && seg[0] == 'usb' && seg[1] == 'hello') {
        return await _sendJson(res, {
          'app': 'lvs',
          'v': 1,
          'id': store.deviceId,
          'name': store.deviceName,
          'kind': currentDeviceKind.name,
          'account': store.account?.id,
        });
      }
      if (seg.length == 2 && seg[0] == 'usb' && seg[1] == 'sync' && req.method == 'POST') {
        if (_busy) return await _sendJson(res, {'error': 'busy'}, status: 409);
        _busy = true;
        try {
          final body = await _readJson(req);
          final account = Account.fromJson((body['account'] as Map).cast<String, dynamic>());
          final from = DeviceInfo.fromJson((body['device'] as Map).cast<String, dynamic>());
          final ok = await confirm(from, account);
          if (!ok) return await _sendJson(res, {'error': 'declined'}, status: 403);
          final me = DeviceInfo(
            id: store.deviceId,
            name: store.deviceName,
            kind: currentDeviceKind,
            addresses: await localAddresses(),
          );
          account.upsertDevice(me);
          await store.saveAccount(account);
          await _sendJson(res, {'ok': true, 'device': me.toJson()});
          onSynced(account); // after the reply is on its way
          return;
        } finally {
          _busy = false;
        }
      }
      return await _sendJson(res, {'error': 'not found'}, status: 404);
    } catch (e) {
      return await _sendJson(res, {'error': '$e'}, status: 400);
    }
  }
}

// ---------------------------------------------------------------- discovery

/// Answers UDP discovery broadcasts for our account (sharing devices).
class DiscoveryResponder {
  DiscoveryResponder({required this.store, required this.httpPort});
  final AccountStore store;
  final int Function() httpPort;
  RawDatagramSocket? _sock;

  Future<void> start() async {
    if (_sock != null) return;
    try {
      _sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, kDiscoveryPort,
          reuseAddress: true);
    } catch (_) {
      return;
    }
    _sock!.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final dg = _sock?.receive();
      if (dg == null) return;
      try {
        final m = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
        final acc = store.account;
        if (m['lvs'] != 1 || m['q'] != 'discover' || acc == null || m['account'] != acc.id) {
          return;
        }
        if (m['from'] == store.deviceId) return;
        final reply = utf8.encode(jsonEncode({
          'lvs': 1,
          'a': 'here',
          'id': store.deviceId,
          'name': store.deviceName,
          'kind': currentDeviceKind.name,
          'port': httpPort(),
        }));
        _sock?.send(reply, dg.address, dg.port);
      } catch (_) {}
    });
  }

  void stop() {
    _sock?.close();
    _sock = null;
  }
}

/// Broadcasts a discovery query and collects answers for [timeout].
Future<List<DeviceInfo>> discoverDevices(AccountStore store,
    {Duration timeout = const Duration(seconds: 2)}) async {
  final acc = store.account;
  if (acc == null) return [];
  final found = <String, DeviceInfo>{};
  RawDatagramSocket? sock;
  try {
    sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    sock.broadcastEnabled = true;
    sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final dg = sock?.receive();
      if (dg == null) return;
      try {
        final m = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
        if (m['lvs'] != 1 || m['a'] != 'here') return;
        final id = m['id'] as String;
        final prev = found[id];
        found[id] = DeviceInfo(
          id: id,
          name: m['name'] as String,
          kind: DeviceKind.values.firstWhere((k) => k.name == m['kind'],
              orElse: () => DeviceKind.desktop),
          addresses: {...?prev?.addresses, dg.address.address}.toList(),
          port: m['port'] as int,
        );
      } catch (_) {}
    });
    final q = utf8.encode(jsonEncode(
        {'lvs': 1, 'q': 'discover', 'account': acc.id, 'from': store.deviceId}));
    final targets = <InternetAddress>{InternetAddress('255.255.255.255')};
    // Also directed broadcast per interface (/24 guess) – helps on some routers.
    for (final ip in await localAddresses()) {
      final p = ip.split('.');
      if (p.length == 4) targets.add(InternetAddress('${p[0]}.${p[1]}.${p[2]}.255'));
    }
    for (var i = 0; i < 3; i++) {
      for (final t in targets) {
        try {
          sock.send(q, t, kDiscoveryPort);
        } catch (_) {}
      }
      await Future<void>.delayed(timeout ~/ 3);
    }
  } catch (_) {
    // Broadcast not permitted (e.g. iOS without multicast entitlement).
  } finally {
    sock?.close();
  }
  return found.values.toList();
}

// ------------------------------------------------------------------ client

class RemoteLibrary {
  RemoteLibrary(this.device, this.baseUrl, this.items);
  final DeviceInfo device;
  final String baseUrl;
  final List<LibraryItem> items;
}

class LvsClient {
  LvsClient(this.account);
  final Account account;

  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 3);

  static Future<Map<String, dynamic>> getJson(Uri uri,
      {String? token, Duration timeout = const Duration(seconds: 6)}) async {
    final req = await _http.getUrl(uri).timeout(timeout);
    if (token != null) req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    final res = await req.close().timeout(timeout);
    final body = await res.transform(utf8.decoder).join().timeout(timeout);
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}: $body', uri: uri);
    return jsonDecode(body) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> postJson(Uri uri, Object body,
      {Duration timeout = const Duration(seconds: 6)}) async {
    final req = await _http.postUrl(uri).timeout(timeout);
    req.headers.contentType = ContentType.parse(_json);
    req.write(jsonEncode(body));
    final res = await req.close().timeout(timeout);
    final text = await res.transform(utf8.decoder).join().timeout(timeout);
    Map<String, dynamic> m;
    try {
      m = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      m = {'error': text};
    }
    if (res.statusCode != 200) {
      throw HttpException((m['error'] ?? 'HTTP ${res.statusCode}').toString(), uri: uri);
    }
    return m;
  }

  static String _host(String ip) => ip.contains(':') ? '[$ip]' : ip;

  /// Finds the first address of [d] that answers as the same device.
  Future<String?> reachableBase(DeviceInfo d) async {
    final futures = d.addresses.map((ip) async {
      final base = 'http://${_host(ip)}:${d.port}';
      try {
        final h = await getJson(Uri.parse('$base/api/hello'),
            timeout: const Duration(seconds: 3));
        if (h['id'] == d.id && h['account'] == account.id) return base;
      } catch (_) {}
      return null;
    }).toList();
    if (futures.isEmpty) return null;
    final results = await Future.wait(futures);
    for (final r in results) {
      if (r != null) return r;
    }
    return null;
  }

  Future<RemoteLibrary> library(DeviceInfo d, String base) async {
    final j = await getJson(Uri.parse('$base/api/library'), token: account.secret);
    final items = ((j['items'] as List?) ?? const [])
        .map((e) => LibraryItem.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
    return RemoteLibrary(d, base, items);
  }

  String sourceUrl(String base, LibraryItem item) =>
      '$base/media/${item.id}/source?t=${account.secret}';

  String trackUrl(String base, LibraryItem item, int track, [int index = 0]) =>
      '$base/media/${item.id}/track/$track/$index?t=${account.secret}';

  Future<String> fetchText(String url) async {
    final req = await _http.getUrl(Uri.parse(url));
    final res = await req.close();
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
    return res.transform(utf8.decoder).join();
  }
}

/// Data encoded in the TV pairing QR code.
class PairingCode {
  PairingCode({required this.hosts, required this.port, required this.code,
      required this.deviceId, required this.name});

  final List<String> hosts;
  final int port;
  final String code;
  final String deviceId;
  final String name;

  String toUri() => Uri(scheme: 'lvs', host: 'pair', queryParameters: {
        'v': '1',
        'h': hosts.join(','),
        'p': '$port',
        'c': code,
        'id': deviceId,
        'n': name,
      }).toString();

  static PairingCode? tryParse(String text) {
    final u = Uri.tryParse(text.trim());
    if (u == null || u.scheme != 'lvs' || u.host != 'pair') return null;
    final q = u.queryParameters;
    final hosts = (q['h'] ?? '').split(',').where((s) => s.isNotEmpty).toList();
    final port = int.tryParse(q['p'] ?? '');
    if (hosts.isEmpty || port == null || (q['c'] ?? '').isEmpty) return null;
    return PairingCode(hosts: hosts, port: port, code: q['c']!,
        deviceId: q['id'] ?? '', name: q['n'] ?? 'TV');
  }

  /// Sends [account] to the TV; returns the TV's device info.
  Future<DeviceInfo> send(Account account) async {
    Object? lastError;
    for (final h in hosts) {
      try {
        final r = await LvsClient.postJson(
          Uri.parse('http://${LvsClient._host(h)}:$port/api/pair'),
          {'code': code, 'account': account.toJson()},
          timeout: const Duration(seconds: 5),
        );
        return DeviceInfo(
          id: (r['id'] as String?) ?? deviceId,
          name: (r['name'] as String?) ?? name,
          kind: DeviceKind.tv,
          addresses: [h],
          port: port,
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? Exception('TV not reachable');
  }
}

/// Account data shown as a QR on the computer (fallback when USB is not
/// possible). Contains the secret, so it is only shown on demand.
String accountQrPayload(Account a) =>
    'lvs://account?d=${base64Url.encode(utf8.encode(jsonEncode(a.toJson())))}';

Account? parseAccountQr(String text) {
  final u = Uri.tryParse(text.trim());
  if (u == null || u.scheme != 'lvs' || u.host != 'account') return null;
  try {
    return Account.fromJson(jsonDecode(utf8.decode(base64Url.decode(
        base64Url.normalize(u.queryParameters['d'] ?? '')))) as Map<String, dynamic>);
  } catch (_) {
    return null;
  }
}
