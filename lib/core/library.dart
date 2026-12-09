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
    this.remoteHasSource,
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

  /// Only for items listed by another device: whether it still has the MKV.
  final bool? remoteHasSource;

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
        remoteHasSource: j['hasSource'] as bool?,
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
    return openAt(root);
  }

  /// Opens a library stored in [root] (also used by tests).
  static Future<Library> openAt(Directory root) async {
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
      if (e.path.endsWith('.part')) continue; // unfinished download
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

  /// Copies an item from another device into this library: the MKV and all
  /// extracted tracks. [urlFor] gives the download URL of a remote file
  /// (`null` index = the original MKV).
  Future<LibraryItem> download({
    required LibraryItem remote,
    required String Function(int? track, int index) urlFor,
    void Function(int done, int total)? onProgress,
    CancelToken? cancel,
  }) async {
    if (byId(remote.id) != null) return byId(remote.id)!;
    final dir = Directory(itemDir(remote.id));
    final tmp = Directory('${dir.path}.part');
    if (await tmp.exists()) await tmp.delete(recursive: true);
    await tmp.create(recursive: true);
    final sep = Platform.pathSeparator;
    final mkvName = '${_safeName(remote.title)}.mkv';

    // (url, file name) pairs
    final files = <(String, String)>[
      if (remote.remoteHasSource ?? true) (urlFor(null, 0), mkvName),
      for (final e in remote.extracted.entries)
        for (final (i, name) in e.value.indexed)
          if (!name.contains('/') && !name.contains('\\') && !name.contains('..'))
            (urlFor(e.key, i), name),
    ];

    final http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    cancel?.onCancel(() => http.close(force: true));
    try {
      // Total size for the progress bar (HEAD is cheap).
      var total = 0;
      for (final (url, _) in files) {
        try {
          final r = await (await http.headUrl(Uri.parse(url))).close();
          await r.drain<void>();
          if (r.contentLength > 0) total += r.contentLength;
        } catch (_) {}
      }
      var done = 0;
      for (final (url, name) in files) {
        if (cancel?.isCancelled ?? false) throw ExtractionCancelled();
        final req = await http.getUrl(Uri.parse(url));
        final res = await req.close();
        if (res.statusCode != 200) {
          await res.drain<void>();
          throw HttpException('HTTP ${res.statusCode} ($name)');
        }
        final sink = File('${tmp.path}$sep$name').openWrite();
        try {
          await for (final chunk in res) {
            sink.add(chunk);
            done += chunk.length;
            onProgress?.call(done, total);
          }
        } finally {
          await sink.close();
        }
      }
      if (cancel?.isCancelled ?? false) throw ExtractionCancelled();
      final hasMkv = File('${tmp.path}$sep$mkvName').existsSync();
      final item = LibraryItem(
        id: remote.id,
        title: remote.title,
        sourcePath: hasMkv ? '${dir.path}$sep$mkvName' : '',
        sourceSize: remote.sourceSize,
        durationMs: remote.durationMs,
        createdAt: DateTime.now(),
        tracks: remote.tracks,
        extracted: remote.extracted,
      );
      await File('${tmp.path}${sep}item.json').writeAsString(jsonEncode(item.toJson()));
      if (await dir.exists()) await dir.delete(recursive: true);
      await tmp.rename(dir.path);
      items.insert(0, item);
      _changes.add(null);
      return item;
    } catch (e) {
      if (await tmp.exists()) await tmp.delete(recursive: true);
      if (cancel?.isCancelled ?? false) throw ExtractionCancelled();
      rethrow;
    } finally {
      http.close(force: true);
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
