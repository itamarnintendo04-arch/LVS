import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import 'account.dart';
import 'mkv.dart';

/// One imported MKV and the tracks extracted from it.
class LibraryItem {
  LibraryItem({
    required this.id,
    required this.title,
    required this.sourcePath,
    required this.sourceSize,
    required this.durationMs,
    required this.createdAt,
    required this.tracks,
    required this.extracted,
  });

  final String id;
  final String title;

  /// Absolute path of the original MKV (inside the item folder on phones).
  final String sourcePath;
  final int sourceSize;
  final int? durationMs;
  final DateTime createdAt;
  final List<MkvTrack> tracks;

  /// Track number -> file names relative to the item folder.
  final Map<int, List<String>> extracted;

  bool get hasSource => File(sourcePath).existsSync();

  Map<String, dynamic> toJson({bool forNetwork = false}) => {
        'id': id,
        'title': title,
        if (!forNetwork) 'sourcePath': sourcePath,
        'sourceSize': sourceSize,
        'durationMs': durationMs,
        'createdAt': createdAt.toIso8601String(),
        'tracks': tracks.map((t) => t.toJson()).toList(),
        'extracted': extracted.map((k, v) => MapEntry('$k', v)),
        if (forNetwork) 'hasSource': hasSource,
      };

  factory LibraryItem.fromJson(Map<String, dynamic> j) => LibraryItem(
        id: j['id'] as String,
        title: j['title'] as String,
        sourcePath: (j['sourcePath'] as String?) ?? '',
        sourceSize: (j['sourceSize'] as int?) ?? 0,
        durationMs: j['durationMs'] as int?,
        createdAt: DateTime.tryParse((j['createdAt'] as String?) ?? '') ?? DateTime.now(),
        tracks: ((j['tracks'] as List?) ?? const [])
            .map((e) => MkvTrack.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        extracted: ((j['extracted'] as Map?) ?? const {}).map(
          (k, v) => MapEntry(int.parse(k as String), (v as List).cast<String>()),
        ),
      );
}

class CancelToken {
  bool _cancelled = false;
  final _listeners = <void Function()>[];
  bool get isCancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    for (final l in _listeners) {
      l();
    }
  }

  void onCancel(void Function() l) => _listeners.add(l);
}

/// Local library stored at `<Documents>/LVS/library/<id>/item.json`.
class Library {
  Library._(this.root);

  final Directory root;
  final List<LibraryItem> items = [];
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  static Future<Library> open() async {
    Directory docs;
    try {
      docs = await getApplicationDocumentsDirectory();
    } catch (_) {
      // e.g. Linux without an XDG Documents folder.
      docs = await getApplicationSupportDirectory();
    }
    final root = Directory('${docs.path}${Platform.pathSeparator}LVS'
        '${Platform.pathSeparator}library');
    await root.create(recursive: true);
    final lib = Library._(root);
    await lib.reload();
    return lib;
  }

  String itemDir(String id) => '${root.path}${Platform.pathSeparator}$id';

  Future<void> reload() async {
    items.clear();
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final f = File('${e.path}${Platform.pathSeparator}item.json');
      if (!await f.exists()) continue;
      try {
        items.add(LibraryItem.fromJson(
            jsonDecode(await f.readAsString()) as Map<String, dynamic>));
      } catch (_) {}
    }
    items.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _changes.add(null);
  }

  LibraryItem? byId(String id) {
    for (final i in items) {
      if (i.id == id) return i;
    }
    return null;
  }

  /// Imports [sourcePath], extracting [trackNumbers].
  ///
  /// On phones the MKV is copied into the library (the picker only gives a
  /// temporary copy) so that the TV can still stream it later.
  Future<LibraryItem> import({
    required String sourcePath,
    required MkvInfo info,
    required List<int> trackNumbers,
    required bool copySource,
    void Function(String stage, double fraction)? onProgress,
    CancelToken? cancel,
  }) async {
    final id = randomHex(6);
    final dir = Directory(itemDir(id));
    await dir.create(recursive: true);
    final fileName = sourcePath.split(RegExp(r'[\\/]')).last;
    final base = fileName.replaceAll(RegExp(r'\.mkv$', caseSensitive: false), '');
    try {
      var source = sourcePath;
      if (copySource) {
        source = '${dir.path}${Platform.pathSeparator}$fileName';
        var moved = false;
        if (_isPickerTempCopy(sourcePath)) {
          // The picker already made a private copy: move it instead of
          // copying a multi-GB file twice.
          try {
            await File(sourcePath).rename(source);
            moved = true;
          } catch (_) {}
        }
        if (!moved) {
          await _copyWithProgress(sourcePath, source,
              (f) => onProgress?.call('copy', f), cancel);
        }
      }
      final files = await _extractInIsolate(
        sourcePath: source,
        trackNumbers: trackNumbers,
        outDir: dir.path,
        baseName: _safeName(base),
        onProgress: (f) => onProgress?.call('extract', f),
        cancel: cancel,
      );
      final item = LibraryItem(
        id: id,
        title: info.title.isNotEmpty ? info.title : base,
        sourcePath: source,
        sourceSize: info.fileSize,
        durationMs: info.duration?.inMilliseconds,
        createdAt: DateTime.now(),
        tracks: info.tracks,
        extracted: files.map((k, v) =>
            MapEntry(k, v.map((p) => p.split(RegExp(r'[\\/]')).last).toList())),
      );
      await File('${dir.path}${Platform.pathSeparator}item.json')
          .writeAsString(jsonEncode(item.toJson()));
      items.insert(0, item);
      _changes.add(null);
      return item;
    } catch (_) {
      if (await dir.exists()) await dir.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> delete(String id) async {
    final dir = Directory(itemDir(id));
    if (await dir.exists()) await dir.delete(recursive: true);
    items.removeWhere((i) => i.id == id);
    _changes.add(null);
  }

  /// Resolves an extracted file of an item, guarding against path tricks.
  File? extractedFile(String id, int track, int index) {
    final item = byId(id);
    final names = item?.extracted[track];
    if (item == null || names == null || index < 0 || index >= names.length) {
      return null;
    }
    final name = names[index];
    if (name.contains('/') || name.contains('\\') || name.contains('..')) return null;
    return File('${itemDir(id)}${Platform.pathSeparator}$name');
  }
}

/// True for the temporary copies file pickers make on Android / iOS.
bool _isPickerTempCopy(String path) {
  if (Platform.isAndroid) return path.contains('/cache/');
  if (Platform.isIOS) {
    return path.contains('/tmp/') || path.contains('-Inbox/') || path.contains('/Caches/');
  }
  return false;
}

String _safeName(String s) {
  final r = s.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
  return r.isEmpty ? 'video' : r;
}

Future<void> _copyWithProgress(String from, String to,
    void Function(double) onProgress, CancelToken? cancel) async {
  final src = File(from);
  final total = await src.length();
  final sink = File(to).openWrite();
  var done = 0;
  try {
    await for (final chunk in src.openRead()) {
      if (cancel?.isCancelled ?? false) throw ExtractionCancelled();
      sink.add(chunk);
      done += chunk.length;
      onProgress(total == 0 ? 1 : done / total);
    }
  } finally {
    await sink.close();
  }
}

Future<Map<int, List<String>>> _extractInIsolate({
  required String sourcePath,
  required List<int> trackNumbers,
  required String outDir,
  required String baseName,
  required void Function(double) onProgress,
  CancelToken? cancel,
}) async {
  final port = ReceivePort();
  final iso = await Isolate.spawn(_extractEntry, [
    port.sendPort,
    sourcePath,
    trackNumbers,
    outDir,
    baseName,
  ]);
  final done = Completer<Map<int, List<String>>>();
  cancel?.onCancel(() {
    iso.kill(priority: Isolate.immediate);
    if (!done.isCompleted) done.completeError(ExtractionCancelled());
  });
  port.listen((msg) {
    if (msg is double) {
      onProgress(msg);
    } else if (msg is Map) {
      if (!done.isCompleted) {
        done.complete(msg.map((k, v) => MapEntry(k as int, (v as List).cast<String>())));
      }
    } else if (msg is String) {
      if (!done.isCompleted) done.completeError(Exception(msg));
    }
  });
  try {
    return await done.future;
  } finally {
    port.close();
  }
}

void _extractEntry(List<Object?> args) {
  final send = args[0] as SendPort;
  try {
    final res = extractTracks(
      sourcePath: args[1] as String,
      trackNumbers: (args[2] as List).cast<int>(),
      outDir: args[3] as String,
      baseName: args[4] as String,
      onProgress: send.send,
    );
    send.send(res);
  } catch (e) {
    send.send(e.toString());
  }
}
