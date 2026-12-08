import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lvs/core/mkv.dart';

void main() {
  const sample = 'test/fixtures/sample.mkv';

  test('probe lists all tracks', () {
    final info = probeMkv(sample);
    expect(info.title, 'Test Movie');
    expect(info.tracks.map((t) => t.kind).toList(), [
      TrackKind.video,
      TrackKind.audio,
      TrackKind.audio,
      TrackKind.subtitle,
      TrackKind.subtitle,
    ]);
    expect(info.tracks[1].codecId, 'A_AAC');
    expect(info.tracks[1].language, 'heb');
    expect(info.tracks[2].codecId, 'A_AC3');
    expect(info.tracks[2].name, 'English 5.1');
    expect(info.tracks[3].isTextSubtitle, isTrue);
    expect(info.tracks[4].isAss, isTrue);
    expect(info.duration!.inMilliseconds, closeTo(4000, 100));
  });

  test('rejects non-mkv files', () {
    expect(() => probeMkv('pubspec.yaml'), throwsA(anything));
  });

  test('extracts every track', () {
    final out = Directory.systemTemp.createTempSync('lvs_test');
    addTearDown(() => out.deleteSync(recursive: true));
    final info = probeMkv(sample);
    final progress = <double>[];
    final res = extractTracks(
      sourcePath: sample,
      trackNumbers: info.tracks.map((t) => t.number).toList(),
      outDir: out.path,
      baseName: 'sample',
      onProgress: progress.add,
    );
    expect(res.length, 5);
    expect(progress.last, 1.0);

    // Remuxed tracks are valid single-track Matroska files.
    for (final t in info.tracks.where((t) => !t.isTextSubtitle)) {
      final path = res[t.number]!.first;
      final sub = probeMkv(path);
      expect(sub.tracks.single.codecId, t.codecId);
      expect(File(path).lengthSync(), greaterThan(100));
    }

    final srt = File(res[info.tracks[3].number]!.first).readAsStringSync();
    expect(srt, contains('00:00:00,500 --> 00:00:01,500'));
    expect(srt, contains('שלום עולם'));

    final assFiles = res[info.tracks[4].number]!;
    expect(assFiles.length, 2);
    final assSrt = File(assFiles[0]).readAsStringSync();
    expect(assSrt, contains('Hello\nWorld, comma'));
    final ass = File(assFiles[1]).readAsStringSync();
    expect(ass, contains('[V4+ Styles]'));
    expect(ass, contains(r'Dialogue: 0,0:00:00.50,0:00:01.80,Default,,0,0,0,,{\b1}Hello{\b0}\NWorld, comma'));
  });
}
