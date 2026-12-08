// Matroska (MKV) probing and lossless track extraction.
//
// Every selected track is written in one pass over the source file:
//  * video tracks          -> single-track .mkv   (lossless remux)
//  * audio tracks          -> single-track .mka   (lossless remux)
//  * text subtitles        -> .srt (and .ass for ASS/SSA, keeping styles)
//  * bitmap subtitles etc. -> single-track .mks   (lossless remux)

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ebml.dart';

enum TrackKind { video, audio, subtitle, other }

class MkvTrack {
  MkvTrack({
    required this.number,
    required this.kind,
    required this.codecId,
    this.uid = 0,
    this.language = 'und',
    this.name = '',
    this.isDefault = true,
    this.isForced = false,
    this.defaultDurationNs,
    this.width,
    this.height,
    this.sampleRate,
    this.channels,
    this.codecPrivate,
    this.rawEntry,
    this.compressionAlgo,
    this.compressionSettings,
  });

  final int number;
  final int uid;
  final TrackKind kind;
  final String codecId;
  final String language;
  final String name;
  final bool isDefault;
  final bool isForced;
  final int? defaultDurationNs;
  final int? width;
  final int? height;
  final double? sampleRate;
  final int? channels;

  /// Not serialized: only needed while extracting.
  final Uint8List? codecPrivate;
  final Uint8List? rawEntry;
  final int? compressionAlgo;
  final Uint8List? compressionSettings;

  bool get isTextSubtitle =>
      kind == TrackKind.subtitle &&
      (codecId == 'S_TEXT/UTF8' ||
          codecId == 'S_TEXT/ASCII' ||
          codecId == 'S_TEXT/ASS' ||
          codecId == 'S_TEXT/SSA' ||
          codecId == 'S_ASS' ||
          codecId == 'S_SSA' ||
          codecId == 'S_TEXT/WEBVTT');

  bool get isAss =>
      codecId == 'S_TEXT/ASS' ||
      codecId == 'S_TEXT/SSA' ||
      codecId == 'S_ASS' ||
      codecId == 'S_SSA';

  /// Main output extension for this track.
  String get outputExtension {
    if (isTextSubtitle) return 'srt';
    switch (kind) {
      case TrackKind.video:
        return 'mkv';
      case TrackKind.audio:
        return 'mka';
      case TrackKind.subtitle:
      case TrackKind.other:
        return 'mks';
    }
  }

  /// Human friendly codec name.
  String get codecLabel {
    const map = {
      'V_MPEG4/ISO/AVC': 'H.264',
      'V_MPEGH/ISO/HEVC': 'H.265 / HEVC',
      'V_AV1': 'AV1',
      'V_VP9': 'VP9',
      'V_VP8': 'VP8',
      'V_MPEG2': 'MPEG-2',
      'A_AAC': 'AAC',
      'A_AC3': 'Dolby Digital (AC-3)',
      'A_EAC3': 'Dolby Digital Plus (E-AC-3)',
      'A_TRUEHD': 'Dolby TrueHD',
      'A_DTS': 'DTS',
      'A_FLAC': 'FLAC',
      'A_OPUS': 'Opus',
      'A_VORBIS': 'Vorbis',
      'A_MPEG/L3': 'MP3',
      'A_PCM/INT/LIT': 'PCM',
      'S_TEXT/UTF8': 'SRT',
      'S_TEXT/ASS': 'ASS',
      'S_TEXT/SSA': 'SSA',
      'S_TEXT/WEBVTT': 'WebVTT',
      'S_HDMV/PGS': 'PGS (bitmap)',
      'S_VOBSUB': 'VobSub (bitmap)',
    };
    if (map.containsKey(codecId)) return map[codecId]!;
    if (codecId.startsWith('A_AAC')) return 'AAC';
    if (codecId.startsWith('A_DTS')) return 'DTS';
    return codecId;
  }

  String get kindLabel => switch (kind) {
        TrackKind.video => 'וידאו',
        TrackKind.audio => 'אודיו',
        TrackKind.subtitle => 'כתוביות',
        TrackKind.other => 'אחר',
      };

  String get description {
    final parts = <String>[codecLabel];
    if (language.isNotEmpty && language != 'und') parts.add(language);
    if (width != null && height != null) parts.add('${width}x$height');
    if (channels != null) parts.add('${channels}ch');
    if (sampleRate != null) parts.add('${(sampleRate! / 1000).toStringAsFixed(1)}kHz');
    if (name.isNotEmpty) parts.add('"$name"');
    if (isForced) parts.add('forced');
    return parts.map((p) => '\u2068$p\u2069').join(' · ');
  }

  Map<String, dynamic> toJson() => {
        'number': number,
        'uid': uid,
        'kind': kind.name,
        'codecId': codecId,
        'language': language,
        'name': name,
        'default': isDefault,
        'forced': isForced,
        if (defaultDurationNs != null) 'defaultDurationNs': defaultDurationNs,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (sampleRate != null) 'sampleRate': sampleRate,
        if (channels != null) 'channels': channels,
      };

  factory MkvTrack.fromJson(Map<String, dynamic> j) => MkvTrack(
        number: j['number'] as int,
        uid: (j['uid'] as int?) ?? 0,
        kind: TrackKind.values.firstWhere((k) => k.name == j['kind'],
            orElse: () => TrackKind.other),
        codecId: j['codecId'] as String,
        language: (j['language'] as String?) ?? 'und',
        name: (j['name'] as String?) ?? '',
        isDefault: (j['default'] as bool?) ?? true,
        isForced: (j['forced'] as bool?) ?? false,
        defaultDurationNs: j['defaultDurationNs'] as int?,
        width: j['width'] as int?,
        height: j['height'] as int?,
        sampleRate: (j['sampleRate'] as num?)?.toDouble(),
        channels: j['channels'] as int?,
      );
}

class MkvInfo {
  MkvInfo({
    required this.docType,
    required this.timestampScale,
    required this.durationTicks,
    required this.title,
    required this.tracks,
    required this.segmentDataStart,
    required this.segmentEnd,
    required this.fileSize,
  });

  final String docType;
  final int timestampScale;
  final double? durationTicks;
  final String title;
  final List<MkvTrack> tracks;
  final int segmentDataStart;
  final int segmentEnd; // file length when the segment size is unknown
  final int fileSize;

  Duration? get duration => durationTicks == null
      ? null
      : Duration(microseconds: (durationTicks! * timestampScale / 1000).round());
}

/// Reads the header part of an MKV/WebM file and returns its tracks.
MkvInfo probeMkv(String path) {
  final raf = File(path).openSync();
  try {
    return _probe(EbmlFileReader(raf, bufferSize: 64 * 1024));
  } finally {
    raf.closeSync();
  }
}

MkvInfo _probe(EbmlFileReader r) {
  if (r.length < 4) throw EbmlFormatException('הקובץ קטן מדי');
  final ebml = r.readHeader();
  if (ebml.id != MkvId.ebml) {
    throw EbmlFormatException('זה לא קובץ MKV (חסרה כותרת EBML)');
  }
  var docType = 'matroska';
  while (r.position < ebml.end) {
    final h = r.readHeader();
    if (h.id == MkvId.docType) {
      docType = r.readString(h.size);
    } else {
      r.seek(h.end);
    }
  }
  if (docType != 'matroska' && docType != 'webm') {
    throw EbmlFormatException('סוג מסמך לא נתמך: $docType');
  }

  // Find the Segment.
  EbmlHeader? seg;
  while (!r.eof) {
    final h = r.readHeader();
    if (h.id == MkvId.segment) {
      seg = h;
      break;
    }
    if (h.unknownSize) break;
    r.seek(h.end);
  }
  if (seg == null) throw EbmlFormatException('לא נמצא Segment');
  final segEnd = seg.unknownSize || seg.end > r.length ? r.length : seg.end;

  var scale = 1000000;
  double? duration;
  var title = '';
  List<MkvTrack>? tracks;

  while (r.position < segEnd && (tracks == null || duration == null)) {
    final h = r.readHeader();
    if (h.id == MkvId.info) {
      final payload = r.readBytes(h.size);
      for (final (id, data) in iterateChildren(payload)) {
        if (id == MkvId.timestampScale) scale = bytesToUint(data);
        if (id == MkvId.duration) duration = bytesToFloat(data);
        if (id == MkvId.title) title = bytesToString(data);
      }
    } else if (h.id == MkvId.tracks) {
      tracks = _parseTracks(r.readBytes(h.size));
    } else if (h.unknownSize) {
      // An unknown-size element (usually a live cluster) cannot be skipped.
      break;
    } else {
      if (h.id == MkvId.cluster && tracks != null) break;
      r.seek(h.end);
    }
  }
  if (tracks == null) throw EbmlFormatException('לא נמצאו רצועות בקובץ');

  return MkvInfo(
    docType: docType,
    timestampScale: scale,
    durationTicks: duration,
    title: title,
    tracks: tracks,
    segmentDataStart: seg.dataStart,
    segmentEnd: segEnd,
    fileSize: r.length,
  );
}

List<MkvTrack> _parseTracks(Uint8List payload) {
  final out = <MkvTrack>[];
  for (final (id, entry) in iterateChildren(payload)) {
    if (id != MkvId.trackEntry) continue;
    var number = 0, uid = 0, type = 0;
    var codec = '', lang = 'eng', langBcp = '', name = '';
    var isDefault = true, isForced = false;
    int? defDur, width, height, channels, compAlgo;
    double? rate;
    Uint8List? priv, compSettings;
    var hasEncoding = false;
    for (final (cid, d) in iterateChildren(entry)) {
      switch (cid) {
        case MkvId.trackNumber:
          number = bytesToUint(d);
        case MkvId.trackUid:
          uid = bytesToUint(d);
        case MkvId.trackType:
          type = bytesToUint(d);
        case MkvId.codecId:
          codec = bytesToString(d);
        case MkvId.codecPrivate:
          priv = Uint8List.fromList(d);
        case MkvId.language:
          lang = bytesToString(d);
        case MkvId.languageBcp47:
          langBcp = bytesToString(d);
        case MkvId.name:
          name = bytesToString(d);
        case MkvId.flagDefault:
          isDefault = bytesToUint(d) != 0;
        case MkvId.flagForced:
          isForced = bytesToUint(d) != 0;
        case MkvId.defaultDuration:
          defDur = bytesToUint(d);
        case MkvId.video:
          for (final (vid, vd) in iterateChildren(d)) {
            if (vid == MkvId.pixelWidth) width = bytesToUint(vd);
            if (vid == MkvId.pixelHeight) height = bytesToUint(vd);
          }
        case MkvId.audio:
          for (final (aid, ad) in iterateChildren(d)) {
            if (aid == MkvId.samplingFrequency) rate = bytesToFloat(ad);
            if (aid == MkvId.channels) channels = bytesToUint(ad);
          }
        case _contentEncodings:
          hasEncoding = true;
          (compAlgo, compSettings) = _parseCompression(d);
      }
    }
    if (number == 0) continue;
    final kind = switch (type) {
      1 => TrackKind.video,
      2 => TrackKind.audio,
      17 => TrackKind.subtitle,
      _ => TrackKind.other,
    };
    final raw = EbmlBuilder()..element(MkvId.trackEntry, entry);
    out.add(MkvTrack(
      number: number,
      uid: uid,
      kind: kind,
      codecId: codec,
      language: langBcp.isNotEmpty ? langBcp : lang,
      name: name,
      isDefault: isDefault,
      isForced: isForced,
      defaultDurationNs: defDur,
      width: width,
      height: height,
      sampleRate: rate,
      channels: channels,
      codecPrivate: priv,
      rawEntry: raw.takeBytes(),
      compressionAlgo: hasEncoding ? compAlgo : null,
      compressionSettings: compSettings,
    ));
  }
  return out;
}

const _contentEncodings = 0x6D80;
const _contentEncoding = 0x6240;
const _contentCompression = 0x5034;
const _contentCompAlgo = 0x4254;
const _contentCompSettings = 0x4255;

(int?, Uint8List?) _parseCompression(Uint8List encodings) {
  for (final (id, enc) in iterateChildren(encodings)) {
    if (id != _contentEncoding) continue;
    for (final (cid, comp) in iterateChildren(enc)) {
      if (cid != _contentCompression) continue;
      var algo = 0; // default: zlib
      Uint8List? settings;
      for (final (k, v) in iterateChildren(comp)) {
        if (k == _contentCompAlgo) algo = bytesToUint(v);
        if (k == _contentCompSettings) settings = Uint8List.fromList(v);
      }
      return (algo, settings);
    }
  }
  return (null, null);
}

// ------------------------------------------------------------- extraction

class ExtractedFile {
  ExtractedFile(this.trackNumber, this.path);
  final int trackNumber;
  final String path;
}

class ExtractionCancelled implements Exception {}

typedef ProgressCallback = void Function(double fraction);

/// Extracts [trackNumbers] of [sourcePath] into [outDir].
///
/// Returns, per track, the produced files (main file first).
Map<int, List<String>> extractTracks({
  required String sourcePath,
  required List<int> trackNumbers,
  required String outDir,
  required String baseName,
  ProgressCallback? onProgress,
  bool Function()? isCancelled,
}) {
  final raf = File(sourcePath).openSync();
  final sinks = <int, _TrackSink>{};
  try {
    final r = EbmlFileReader(raf);
    final info = _probe(r);
    Directory(outDir).createSync(recursive: true);

    for (final t in info.tracks) {
      if (!trackNumbers.contains(t.number)) continue;
      final lang = t.language == 'und' ? '' : '.${_safe(t.language)}';
      final stem = '$outDir${Platform.pathSeparator}$baseName.track${t.number}$lang';
      sinks[t.number] = t.isTextSubtitle
          ? _TextSubtitleSink(t, info, stem)
          : _MkvSink(t, info, '$stem.${t.outputExtension}');
    }
    if (sinks.isEmpty) return {};

    r.seek(info.segmentDataStart);
    var lastReport = -1.0;
    while (r.position < info.segmentEnd) {
      final h = r.readHeader();
      if (h.id == MkvId.cluster) {
        _readCluster(r, h, info, sinks);
        if (isCancelled?.call() ?? false) throw ExtractionCancelled();
        final f = r.position / info.fileSize;
        if (onProgress != null && f - lastReport >= 0.005) {
          lastReport = f;
          onProgress(f);
        }
      } else if (h.unknownSize) {
        break; // nothing we can skip safely
      } else {
        r.seek(h.end);
      }
    }
    final result = <int, List<String>>{};
    for (final e in sinks.entries) {
      result[e.key] = e.value.finish();
    }
    onProgress?.call(1);
    return result;
  } catch (_) {
    for (final s in sinks.values) {
      s.abort();
    }
    rethrow;
  } finally {
    raf.closeSync();
  }
}

String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

void _readCluster(EbmlFileReader r, EbmlHeader cluster, MkvInfo info,
    Map<int, _TrackSink> sinks) {
  final end = cluster.unknownSize ? info.segmentEnd : cluster.end;
  var clusterTs = 0;
  for (final s in sinks.values) {
    s.startCluster();
  }
  while (r.position < end) {
    final h = r.readHeader();
    if (cluster.unknownSize && MkvId.topLevel.contains(h.id)) {
      r.seek(h.headerStart); // next level-1 element ends this cluster
      break;
    }
    if (h.unknownSize) {
      throw EbmlFormatException('אלמנט בגודל לא ידוע בתוך Cluster');
    }
    switch (h.id) {
      case MkvId.timestamp:
        clusterTs = r.readUint(h.size);
        for (final s in sinks.values) {
          s.clusterTimestamp = clusterTs;
        }
      case MkvId.simpleBlock:
        final track = r.readSize(); // track number VINT
        final sink = sinks[track];
        if (sink != null) {
          r.seek(h.dataStart);
          final data = r.readBytes(h.size);
          sink.addBlock(MkvId.simpleBlock, data, data, clusterTs, null);
        }
        r.seek(h.end);
      case MkvId.blockGroup:
        final data = r.readBytes(h.size);
        Uint8List? block;
        int? dur;
        for (final (id, d) in iterateChildren(data)) {
          if (id == MkvId.block) block = d;
          if (id == MkvId.blockDuration) dur = bytesToUint(d);
        }
        if (block != null) {
          final (track, _) = readVintFromBytes(block, 0);
          sinks[track]
              ?.addBlock(MkvId.blockGroup, data, block, clusterTs, dur);
        }
      default:
        r.seek(h.end);
    }
  }
  for (final s in sinks.values) {
    s.endCluster();
  }
}

abstract class _TrackSink {
  int clusterTimestamp = 0;
  void startCluster() {}
  void endCluster() {}

  /// [element] is the full SimpleBlock/BlockGroup payload, [block] the
  /// (Simple)Block payload inside it.
  void addBlock(int elementId, Uint8List element, Uint8List block,
      int clusterTs, int? durationTicks);
  List<String> finish();
  void abort();
}

/// Writes a single-track Matroska file, copying blocks verbatim.
class _MkvSink extends _TrackSink {
  _MkvSink(MkvTrack track, MkvInfo info, this.path)
      : _out = File(path).openSync(mode: FileMode.write) {
    final head = EbmlBuilder()
      ..master(MkvId.ebml, (b) => b
        ..uint(MkvId.ebmlVersion, 1)
        ..uint(MkvId.ebmlReadVersion, 1)
        ..uint(MkvId.ebmlMaxIdLength, 4)
        ..uint(MkvId.ebmlMaxSizeLength, 8)
        ..string(MkvId.docType, info.docType)
        ..uint(MkvId.docTypeVersion, 4)
        ..uint(MkvId.docTypeReadVersion, 2));
    head.raw(encodeId(MkvId.segment));
    _segmentSizePos = head.length;
    head.raw(encodeSize(0, forceLength: 8));
    _segmentStart = head.length;
    head.master(MkvId.info, (b) {
      b.uint(MkvId.timestampScale, info.timestampScale);
      if (info.durationTicks != null) {
        b.float64(MkvId.duration, info.durationTicks!);
      }
      if (info.title.isNotEmpty) b.string(MkvId.title, info.title);
      b.string(MkvId.muxingApp, 'LVS');
      b.string(MkvId.writingApp, 'LVS (Local Video Sharing)');
    });
    head.element(MkvId.tracks, track.rawEntry!);
    _written = head.length;
    _out.writeFromSync(head.takeBytes());
  }

  final String path;
  final RandomAccessFile _out;
  late final int _segmentSizePos;
  late final int _segmentStart;
  int _written = 0;
  EbmlBuilder? _cluster;

  @override
  void startCluster() => _cluster = null;

  @override
  void addBlock(int elementId, Uint8List element, Uint8List block,
      int clusterTs, int? durationTicks) {
    _cluster ??= EbmlBuilder()..uint(MkvId.timestamp, clusterTimestamp);
    _cluster!.element(elementId, element);
  }

  @override
  void endCluster() {
    final c = _cluster;
    if (c == null) return;
    final b = EbmlBuilder()..element(MkvId.cluster, c.takeBytes());
    final bytes = b.takeBytes();
    _out.writeFromSync(bytes);
    _written += bytes.length;
    _cluster = null;
  }

  @override
  List<String> finish() {
    endCluster();
    _out.setPositionSync(_segmentSizePos);
    _out.writeFromSync(encodeSize(_written - _segmentStart, forceLength: 8));
    _out.closeSync();
    return [path];
  }

  @override
  void abort() {
    try {
      _out.closeSync();
      File(path).deleteSync();
    } catch (_) {}
  }
}

class _Cue {
  _Cue(this.startNs, this.endNs, this.text, this.readOrder);
  final int startNs;
  int? endNs;
  final String text;
  final int readOrder;
}

/// Collects text subtitle blocks and writes .srt (and .ass when relevant).
class _TextSubtitleSink extends _TrackSink {
  _TextSubtitleSink(this.track, this.info, this.stem);

  final MkvTrack track;
  final MkvInfo info;
  final String stem;
  final List<_Cue> _cues = [];

  @override
  void addBlock(int elementId, Uint8List element, Uint8List block,
      int clusterTs, int? durationTicks) {
    final (_, tl) = readVintFromBytes(block, 0);
    if (block.length < tl + 3) return;
    final rel = ByteData.sublistView(block, tl, tl + 2).getInt16(0);
    var payload = Uint8List.sublistView(block, tl + 3);
    payload = _decompress(payload);
    final scale = info.timestampScale;
    final start = (clusterTs + rel) * scale;
    int? end;
    if (durationTicks != null) {
      end = start + durationTicks * scale;
    } else if (track.defaultDurationNs != null) {
      end = start + track.defaultDurationNs!;
    }
    var text = utf8.decode(payload, allowMalformed: true);
    var order = _cues.length;
    if (track.isAss) {
      // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
      final comma = text.indexOf(',');
      if (comma > 0) {
        order = int.tryParse(text.substring(0, comma).trim()) ?? order;
        text = text.substring(comma + 1);
      }
    }
    _cues.add(_Cue(start, end, text, order));
  }

  Uint8List _decompress(Uint8List data) {
    switch (track.compressionAlgo) {
      case 0:
        try {
          return Uint8List.fromList(zlib.decode(data));
        } catch (_) {
          return data;
        }
      case 3:
        final s = track.compressionSettings;
        if (s == null) return data;
        return Uint8List.fromList([...s, ...data]);
      default:
        return data;
    }
  }

  @override
  List<String> finish() {
    _cues.sort((a, b) => a.startNs != b.startNs
        ? a.startNs.compareTo(b.startNs)
        : a.readOrder.compareTo(b.readOrder));
    for (var i = 0; i < _cues.length; i++) {
      final c = _cues[i];
      if (c.endNs != null) continue;
      final next = i + 1 < _cues.length ? _cues[i + 1].startNs : null;
      var end = c.startNs + 4000000000;
      if (next != null && next > c.startNs && next < end) end = next;
      c.endNs = end;
    }

    final files = <String>[];
    final srt = StringBuffer();
    var n = 0;
    for (final c in _cues) {
      final plain = track.isAss ? assToPlain(_assTextField(c.text)) : c.text;
      if (plain.trim().isEmpty) continue;
      n++;
      srt
        ..writeln(n)
        ..writeln('${_srtTime(c.startNs)} --> ${_srtTime(c.endNs!)}')
        ..writeln(plain.trim())
        ..writeln();
    }
    final srtPath = '$stem.srt';
    File(srtPath).writeAsStringSync(srt.toString());
    files.add(srtPath);

    if (track.isAss) {
      var header = track.codecPrivate == null
          ? ''
          : utf8.decode(track.codecPrivate!, allowMalformed: true);
      if (!header.contains('[Events]')) {
        header = '${header.trimRight()}\n\n[Events]\n'
            'Format: Layer, Start, End, Style, Name, MarginL, MarginR, '
            'MarginV, Effect, Text\n';
      }
      final ass = StringBuffer(header.trimRight())..writeln();
      final byOrder = [..._cues]..sort((a, b) => a.readOrder.compareTo(b.readOrder));
      for (final c in byOrder) {
        // c.text = Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
        final comma = c.text.indexOf(',');
        final layer = comma >= 0 ? c.text.substring(0, comma) : '0';
        final rest = comma >= 0 ? c.text.substring(comma + 1) : c.text;
        ass.writeln('Dialogue: $layer,${_assTime(c.startNs)},'
            '${_assTime(c.endNs!)},$rest');
      }
      final assPath = '$stem.ass';
      File(assPath).writeAsStringSync(ass.toString());
      files.add(assPath);
    }
    return files;
  }

  @override
  void abort() {}
}

/// Returns the Text field of an ASS block (after the first 7 commas).
String _assTextField(String fields) {
  var idx = 0;
  for (var i = 0; i < 7; i++) {
    final c = fields.indexOf(',', idx);
    if (c < 0) return fields;
    idx = c + 1;
  }
  return fields.substring(idx);
}

/// Strips ASS override tags and converts line breaks.
String assToPlain(String text) => text
    .replaceAll(RegExp(r'\{[^}]*\}'), '')
    .replaceAll(r'\N', '\n')
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\h', ' ');

String _two(int v) => v.toString().padLeft(2, '0');

String _srtTime(int ns) {
  final ms = ns ~/ 1000000;
  final h = ms ~/ 3600000, m = (ms ~/ 60000) % 60, s = (ms ~/ 1000) % 60;
  return '${_two(h)}:${_two(m)}:${_two(s)},${(ms % 1000).toString().padLeft(3, '0')}';
}

String _assTime(int ns) {
  final cs = ns ~/ 10000000;
  final h = cs ~/ 360000, m = (cs ~/ 6000) % 60, s = (cs ~/ 100) % 60;
  return '$h:${_two(m)}:${_two(s)}.${_two(cs % 100)}';
}
