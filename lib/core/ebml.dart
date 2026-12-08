// Minimal EBML (Matroska) reader / writer, pure Dart, no native code.
//
// Works the same on Android, iOS, Android TV and desktop, so track
// extraction does not depend on ffmpeg or any platform library.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Size value meaning "unknown size" (all VINT data bits set).
const int kUnknownSize = -1;

/// Matroska element IDs used by LVS (IDs keep their length marker bits).
abstract final class MkvId {
  static const ebml = 0x1A45DFA3;
  static const ebmlVersion = 0x4286;
  static const ebmlReadVersion = 0x42F7;
  static const ebmlMaxIdLength = 0x42F2;
  static const ebmlMaxSizeLength = 0x42F3;
  static const docType = 0x4282;
  static const docTypeVersion = 0x4287;
  static const docTypeReadVersion = 0x4285;

  static const segment = 0x18538067;
  static const seekHead = 0x114D9B74;
  static const info = 0x1549A966;
  static const tracks = 0x1654AE6B;
  static const cluster = 0x1F43B675;
  static const cues = 0x1C53BB6B;
  static const chapters = 0x1043A770;
  static const tags = 0x1254C367;
  static const attachments = 0x1941A469;
  static const void_ = 0xEC;
  static const crc32 = 0xBF;

  // Info
  static const timestampScale = 0x2AD7B1;
  static const duration = 0x4489;
  static const title = 0x7BA9;
  static const muxingApp = 0x4D80;
  static const writingApp = 0x5741;

  // Tracks
  static const trackEntry = 0xAE;
  static const trackNumber = 0xD7;
  static const trackUid = 0x73C5;
  static const trackType = 0x83;
  static const codecId = 0x86;
  static const codecPrivate = 0x63A2;
  static const language = 0x22B59C;
  static const languageBcp47 = 0x22B59D;
  static const name = 0x536E;
  static const flagDefault = 0x88;
  static const flagForced = 0x55AA;
  static const defaultDuration = 0x23E383;
  static const video = 0xE0;
  static const pixelWidth = 0xB0;
  static const pixelHeight = 0xBA;
  static const audio = 0xE1;
  static const samplingFrequency = 0xB5;
  static const channels = 0x9F;

  // Cluster
  static const timestamp = 0xE7;
  static const simpleBlock = 0xA3;
  static const blockGroup = 0xA0;
  static const block = 0xA1;
  static const blockDuration = 0x9B;

  /// Level-1 elements: a new one of these ends an unknown-size cluster.
  static const topLevel = <int>{
    seekHead, info, tracks, cluster, cues, chapters, tags, attachments,
  };
}

class EbmlFormatException implements Exception {
  EbmlFormatException(this.message);
  final String message;
  @override
  String toString() => 'EbmlFormatException: $message';
}

/// Header of one element as read from a stream.
class EbmlHeader {
  EbmlHeader(this.id, this.size, this.headerStart, this.dataStart);
  final int id;

  /// Data size in bytes, or [kUnknownSize].
  final int size;
  final int headerStart;
  final int dataStart;

  bool get unknownSize => size == kUnknownSize;
  int get end => unknownSize ? -1 : dataStart + size;
  int get headerLength => dataStart - headerStart;
}

/// Buffered, seekable reader over a [RandomAccessFile].
class EbmlFileReader {
  EbmlFileReader(this._file, {int bufferSize = 1 << 20})
      : _buf = Uint8List(bufferSize),
        length = _file.lengthSync();

  final RandomAccessFile _file;
  final Uint8List _buf;
  final int length;
  int _bufStart = 0; // file offset of _buf[0]
  int _bufLen = 0;
  int _pos = 0;

  int get position => _pos;
  bool get eof => _pos >= length;

  void seek(int pos) => _pos = pos;
  void skip(int n) => _pos += n;

  void _fill() {
    _file.setPositionSync(_pos);
    _bufStart = _pos;
    _bufLen = _file.readIntoSync(_buf);
  }

  int readByte() {
    if (_pos < _bufStart || _pos >= _bufStart + _bufLen) {
      _fill();
      if (_bufLen == 0) throw EbmlFormatException('unexpected end of file');
    }
    return _buf[_pos++ - _bufStart];
  }

  Uint8List readBytes(int n) {
    if (n < 0 || _pos + n > length) {
      throw EbmlFormatException('read past end of file');
    }
    final out = Uint8List(n);
    var done = 0;
    while (done < n) {
      if (_pos < _bufStart || _pos >= _bufStart + _bufLen) {
        if (n - done >= _buf.length) {
          // Large read: bypass the buffer.
          _file.setPositionSync(_pos);
          final r = _file.readIntoSync(out, done, n);
          if (r <= 0) throw EbmlFormatException('unexpected end of file');
          done += r;
          _pos += r;
          continue;
        }
        _fill();
        if (_bufLen == 0) throw EbmlFormatException('unexpected end of file');
      }
      final off = _pos - _bufStart;
      final take = (_bufLen - off) < (n - done) ? (_bufLen - off) : (n - done);
      out.setRange(done, done + take, _buf, off);
      done += take;
      _pos += take;
    }
    return out;
  }

  /// Reads an element ID (marker bits kept).
  int readId() {
    final first = readByte();
    final len = _vintLength(first);
    if (len > 4) throw EbmlFormatException('invalid element id at ${_pos - 1}');
    var v = first;
    for (var i = 1; i < len; i++) {
      v = (v << 8) | readByte();
    }
    return v;
  }

  /// Reads a data size VINT (marker removed); returns [kUnknownSize] if all ones.
  int readSize() {
    final first = readByte();
    final len = _vintLength(first);
    var v = first & (0xFF >> len);
    var allOnes = v == (0xFF >> len);
    for (var i = 1; i < len; i++) {
      final b = readByte();
      if (b != 0xFF) allOnes = false;
      v = (v << 8) | b;
    }
    return allOnes ? kUnknownSize : v;
  }

  EbmlHeader readHeader() {
    final start = _pos;
    final id = readId();
    final size = readSize();
    return EbmlHeader(id, size, start, _pos);
  }

  int readUint(int size) {
    var v = 0;
    for (var i = 0; i < size; i++) {
      v = (v << 8) | readByte();
    }
    return v;
  }

  double readFloat(int size) {
    final b = readBytes(size);
    final bd = ByteData.sublistView(b);
    if (size == 4) return bd.getFloat32(0);
    if (size == 8) return bd.getFloat64(0);
    if (size == 0) return 0;
    throw EbmlFormatException('invalid float size $size');
  }

  String readString(int size) {
    final b = readBytes(size);
    var end = b.indexOf(0);
    if (end < 0) end = b.length;
    return utf8.decode(b.sublist(0, end), allowMalformed: true);
  }
}

int _vintLength(int first) {
  if (first == 0) throw EbmlFormatException('invalid VINT (0x00)');
  var mask = 0x80;
  var len = 1;
  while ((first & mask) == 0) {
    mask >>= 1;
    len++;
  }
  return len;
}

/// Reads a size-style VINT from [data] at [offset]; returns (value, length).
(int, int) readVintFromBytes(Uint8List data, int offset) {
  final first = data[offset];
  final len = _vintLength(first);
  var v = first & (0xFF >> len);
  for (var i = 1; i < len; i++) {
    v = (v << 8) | data[offset + i];
  }
  return (v, len);
}

/// Parses child elements of an in-memory master element payload.
Iterable<(int id, Uint8List data)> iterateChildren(Uint8List payload) sync* {
  var p = 0;
  while (p < payload.length) {
    final first = payload[p];
    final idLen = _vintLength(first);
    var id = 0;
    for (var i = 0; i < idLen; i++) {
      id = (id << 8) | payload[p + i];
    }
    p += idLen;
    final (size, sizeLen) = readVintFromBytes(payload, p);
    p += sizeLen;
    final end = (p + size) > payload.length ? payload.length : p + size;
    yield (id, Uint8List.sublistView(payload, p, end));
    p = end;
  }
}

int bytesToUint(Uint8List b) {
  var v = 0;
  for (final x in b) {
    v = (v << 8) | x;
  }
  return v;
}

double bytesToFloat(Uint8List b) {
  final bd = ByteData.sublistView(b);
  if (b.length == 4) return bd.getFloat32(0);
  if (b.length == 8) return bd.getFloat64(0);
  return 0;
}

String bytesToString(Uint8List b) {
  var end = b.indexOf(0);
  if (end < 0) end = b.length;
  return utf8.decode(b.sublist(0, end), allowMalformed: true);
}

// ---------------------------------------------------------------- writing

Uint8List encodeId(int id) {
  if (id <= 0xFF) return Uint8List.fromList([id]);
  if (id <= 0xFFFF) return Uint8List.fromList([id >> 8, id & 0xFF]);
  if (id <= 0xFFFFFF) {
    return Uint8List.fromList([id >> 16, (id >> 8) & 0xFF, id & 0xFF]);
  }
  return Uint8List.fromList(
      [id >> 24, (id >> 16) & 0xFF, (id >> 8) & 0xFF, id & 0xFF]);
}

/// Encodes a data size; [forceLength] writes a fixed-width VINT (1..8).
Uint8List encodeSize(int size, {int? forceLength}) {
  var len = forceLength ?? 1;
  if (forceLength == null) {
    // Max value for length n is 2^(7n) - 2 (all ones is reserved).
    while (len < 8 && size > (1 << (7 * len)) - 2) {
      len++;
    }
  }
  final out = Uint8List(len);
  var v = size;
  for (var i = len - 1; i >= 0; i--) {
    out[i] = v & 0xFF;
    v >>= 8;
  }
  out[0] |= 0x80 >> (len - 1);
  return out;
}

/// Builds EBML element bytes in memory.
class EbmlBuilder {
  final BytesBuilder _b = BytesBuilder(copy: false);

  int get length => _b.length;
  Uint8List takeBytes() => _b.takeBytes();
  Uint8List toBytes() => _b.toBytes();

  void raw(List<int> bytes) => _b.add(bytes);

  void element(int id, List<int> data) {
    _b.add(encodeId(id));
    _b.add(encodeSize(data.length));
    _b.add(data);
  }

  void uint(int id, int value) {
    final bytes = <int>[];
    var v = value;
    do {
      bytes.insert(0, v & 0xFF);
      v >>= 8;
    } while (v > 0);
    element(id, bytes);
  }

  void float64(int id, double value) {
    final bd = ByteData(8)..setFloat64(0, value);
    element(id, bd.buffer.asUint8List());
  }

  void string(int id, String value) => element(id, utf8.encode(value));

  void master(int id, void Function(EbmlBuilder b) build) {
    final child = EbmlBuilder();
    build(child);
    element(id, child.takeBytes());
  }
}
