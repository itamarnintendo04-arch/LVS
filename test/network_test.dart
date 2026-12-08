import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lvs/core/account.dart';
import 'package:lvs/core/network.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('pairing QR round trip', () {
    final p = PairingCode(
        hosts: ['192.168.1.20', '10.0.0.5'], port: 47321, code: '123456',
        deviceId: 'abc', name: 'סלון TV');
    final back = PairingCode.tryParse(p.toUri())!;
    expect(back.hosts, p.hosts);
    expect(back.code, '123456');
    expect(back.name, 'סלון TV');
    expect(PairingCode.tryParse('https://example.com'), isNull);
  });

  test('account QR round trip', () {
    final a = Account.create('Itamar')
      ..upsertDevice(DeviceInfo(id: 'd1', name: 'PC', kind: DeviceKind.desktop));
    final b = parseAccountQr(accountQrPayload(a))!;
    expect(b.id, a.id);
    expect(b.secret, a.secret);
    expect(b.devices.single.name, 'PC');
  });

  test('TV pairing over HTTP, wrong code rejected, then library auth', () async {
    Account? tvAccount;
    final tv = LvsServer(
      deviceId: 'tv1', deviceName: 'TV', kind: DeviceKind.tv,
      accountGetter: () => tvAccount,
    );
    await tv.start(port: 0);
    addTearDown(tv.stop);
    tv.pairHandler = (code, account) async {
      if (code != '000111') return false;
      tvAccount = account;
      return true;
    };
    final account = Account.create('me');
    final bad = PairingCode(hosts: ['127.0.0.1'], port: tv.port, code: '999999',
        deviceId: 'tv1', name: 'TV');
    await expectLater(bad.send(account), throwsA(isA<HttpException>()));
    expect(tvAccount, isNull);

    final good = PairingCode(hosts: ['127.0.0.1'], port: tv.port, code: '000111',
        deviceId: 'tv1', name: 'TV');
    final info = await good.send(account);
    expect(info.id, 'tv1');
    expect(tvAccount!.secret, account.secret);

    final base = 'http://127.0.0.1:${tv.port}';
    await expectLater(LvsClient.getJson(Uri.parse('$base/api/library')),
        throwsA(isA<HttpException>()));
    final lib = await LvsClient.getJson(Uri.parse('$base/api/library'), token: account.secret);
    expect(lib['items'], isEmpty);
    final hello = await LvsClient.getJson(Uri.parse('$base/api/hello'));
    expect(hello['account'], account.id);
    expect(await LvsClient(account).reachableBase(DeviceInfo(
        id: 'tv1', name: 'TV', kind: DeviceKind.tv,
        addresses: ['127.0.0.1'], port: tv.port)), base);
  });

  test('USB sync server accepts loopback account after confirmation', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await AccountStore.open();
    Account? synced;
    final usb = UsbSyncServer(
      store: store,
      confirm: (from, account) async => from.name == 'My PC',
      onSynced: (a) => synced = a,
    );
    await usb.start();
    addTearDown(usb.stop);

    const base = 'http://127.0.0.1:$kUsbPort';
    final hello = await LvsClient.getJson(Uri.parse('$base/usb/hello'));
    expect(hello['app'], 'lvs');
    expect(hello['account'], isNull);

    final account = Account.create('owner');
    final pc = DeviceInfo(id: 'pc', name: 'My PC', kind: DeviceKind.desktop,
        addresses: ['192.168.1.2']);
    account.upsertDevice(pc);
    final res = await LvsClient.postJson(Uri.parse('$base/usb/sync'),
        {'account': account.toJson(), 'device': pc.toJson()});
    expect(res['ok'], isTrue);
    expect(synced!.id, account.id);
    expect(store.account!.secret, account.secret);
    expect(store.account!.devices.length, 2);

    final other = DeviceInfo(id: 'x', name: 'Evil', kind: DeviceKind.desktop);
    await expectLater(
        LvsClient.postJson(Uri.parse('$base/usb/sync'),
            {'account': Account.create('evil').toJson(), 'device': other.toJson()}),
        throwsA(isA<HttpException>()));
    expect(store.account!.id, account.id);
  });

  test('serveFile supports HTTP Range', () async {
    final dir = Directory.systemTemp.createTempSync('lvs_range');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/a.mkv')..writeAsBytesSync(List.generate(1000, (i) => i % 256));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((req) => serveFile(req, f));
    final client = HttpClient();
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/'));
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=10-19');
    final res = await req.close();
    final body = await res.fold<List<int>>([], (a, b) => a..addAll(b));
    expect(res.statusCode, 206);
    expect(res.headers.value(HttpHeaders.contentRangeHeader), 'bytes 10-19/1000');
    expect(body, List.generate(10, (i) => 10 + i));
    client.close();
  });

  test('discovery finds a responder of the same account', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await AccountStore.open();
    final acc = Account.create('x');
    await store.saveAccount(acc);
    final responder = DiscoveryResponder(store: store, httpPort: () => 4444);
    await responder.start();
    addTearDown(responder.stop);
    // Query from a "different device" that shares the account.
    final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(sock.close);
    sock.send(utf8.encode(jsonEncode({'lvs': 1, 'q': 'discover', 'account': acc.id, 'from': 'other'})),
        InternetAddress.loopbackIPv4, kDiscoveryPort);
    final reply = await sock.where((e) => e == RawSocketEvent.read)
        .map((_) => sock.receive())
        .where((d) => d != null)
        .first
        .timeout(const Duration(seconds: 3));
    final m = jsonDecode(utf8.decode(reply!.data)) as Map;
    expect(m['port'], 4444);
    expect(m['id'], store.deviceId);
  });
}
