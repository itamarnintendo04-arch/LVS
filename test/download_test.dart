import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lvs/core/account.dart';
import 'package:lvs/core/library.dart';
import 'package:lvs/core/mkv.dart';
import 'package:lvs/core/network.dart';

void main() {
  test('download a movie from another device into the local library', () async {
    final tmp = Directory.systemTemp.createTempSync('lvs_dl');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final account = Account.create('me');

    // Device A: imports the sample (keeps a copy of the MKV) and shares it.
    final libA = await Library.openAt(Directory('${tmp.path}/a'));
    const src = 'test/fixtures/sample.mkv';
    final info = probeMkv(src);
    final itemA = await libA.import(
      sourcePath: src,
      info: info,
      trackNumbers: info.tracks.where((t) => t.kind != TrackKind.video).map((t) => t.number).toList(),
      copySource: true,
    );
    final server = LvsServer(
      deviceId: 'a', deviceName: 'A', kind: DeviceKind.desktop,
      accountGetter: () => account, library: libA,
    );
    await server.start(port: 0);
    addTearDown(server.stop);

    // Device B: lists A's library and downloads the item.
    final client = LvsClient(account);
    final base = 'http://127.0.0.1:${server.port}';
    final remote = await client.library(
        DeviceInfo(id: 'a', name: 'A', kind: DeviceKind.desktop), base);
    final r = remote.items.single;
    expect(r.remoteHasSource, isTrue);

    final libB = await Library.openAt(Directory('${tmp.path}/b'));
    var lastDone = 0, lastTotal = 0;
    final got = await libB.download(
      remote: r,
      urlFor: (t, i) => t == null ? client.sourceUrl(base, r) : client.trackUrl(base, r, t, i),
      onProgress: (d, t) {
        lastDone = d;
        lastTotal = t;
      },
    );
    expect(lastDone, lastTotal);
    expect(lastTotal, greaterThan(File(src).lengthSync()));
    expect(got.id, itemA.id);
    expect(File(got.sourcePath).readAsBytesSync(), File(src).readAsBytesSync());
    for (final e in got.extracted.entries) {
      for (var i = 0; i < e.value.length; i++) {
        expect(libB.extractedFile(got.id, e.key, i)!.readAsBytesSync(),
            libA.extractedFile(itemA.id, e.key, i)!.readAsBytesSync());
      }
    }

    // Survives a restart, no leftovers.
    final reopened = await Library.openAt(Directory('${tmp.path}/b'));
    expect(reopened.items.single.title, itemA.title);
    expect(Directory('${tmp.path}/b').listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('cancelled download leaves nothing behind', () async {
    final tmp = Directory.systemTemp.createTempSync('lvs_dl2');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final lib = await Library.openAt(Directory('${tmp.path}/b'));
    final cancel = CancelToken()..cancel();
    final remote = LibraryItem(
      id: 'x1', title: 'X', sourcePath: '', sourceSize: 0, durationMs: null,
      createdAt: DateTime.now(), tracks: const [], extracted: const {}, remoteHasSource: true,
    );
    await expectLater(
      lib.download(remote: remote, urlFor: (_, _) => 'http://127.0.0.1:9/none', cancel: cancel),
      throwsA(isA<ExtractionCancelled>()),
    );
    expect(lib.items, isEmpty);
    expect(Directory('${tmp.path}/b').listSync(), isEmpty);
  });
}
