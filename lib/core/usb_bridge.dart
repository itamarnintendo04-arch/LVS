// Computer side of the USB link between the computer and the phone.
//
// Android: uses `adb forward` (USB debugging must be enabled on the phone).
// iPhone:  uses usbmuxd through `iproxy` (libimobiledevice); usbmuxd ships
//          with macOS and with Apple Devices / iTunes on Windows.
//
// Both tunnel a TCP port on the computer to port 47322 on the phone, where the
// LVS app listens (loopback only) while it is open.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'account.dart';
import 'network.dart';

enum PhoneOs { android, ios }

class UsbPhone {
  UsbPhone(this.os, this.serial, this.name, {this.state = 'device'});
  final PhoneOs os;
  final String serial;
  final String name;

  /// adb state (`device`, `unauthorized`, `offline`), `device` for iOS.
  final String state;
  bool get ready => state == 'device';
}

class UsbToolStatus {
  UsbToolStatus(this.adb, this.idevice);
  final String? adb;
  final String? idevice; // folder with idevice_id / iproxy
}

class UsbSyncException implements Exception {
  UsbSyncException(this.message);
  final String message;
  @override
  String toString() => message;
}

class UsbBridge {
  String? _adb;
  String? _ideviceId;
  String? _iproxy;
  String? _ideviceInfo;

  UsbToolStatus get tools => UsbToolStatus(_adb, _iproxy == null ? null : File(_iproxy!).parent.path);

  static String get _exe => Platform.isWindows ? '.exe' : '';

  Future<void> locateTools() async {
    _adb = await _find('adb', _adbCandidates());
    _ideviceId = await _find('idevice_id', _ideviceCandidates('idevice_id'));
    _iproxy = await _find('iproxy', _ideviceCandidates('iproxy'));
    _ideviceInfo = await _find('ideviceinfo', _ideviceCandidates('ideviceinfo'));
  }

  List<String> _adbCandidates() {
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
    final local = env['LOCALAPPDATA'] ?? '';
    final sdk = env['ANDROID_HOME'] ?? env['ANDROID_SDK_ROOT'];
    return [
      _beside('adb'),
      if (sdk != null) '$sdk/platform-tools/adb$_exe',
      if (Platform.isWindows) '$local\\Android\\Sdk\\platform-tools\\adb.exe',
      if (Platform.isWindows) 'C:\\platform-tools\\adb.exe',
      if (Platform.isMacOS) '$home/Library/Android/sdk/platform-tools/adb',
      if (Platform.isMacOS) '/opt/homebrew/bin/adb',
      if (Platform.isMacOS) '/usr/local/bin/adb',
      if (Platform.isLinux) '$home/Android/Sdk/platform-tools/adb',
      if (Platform.isLinux) '/usr/bin/adb',
    ];
  }

  List<String> _ideviceCandidates(String tool) => [
        _beside(tool),
        if (Platform.isMacOS) '/opt/homebrew/bin/$tool',
        if (Platform.isMacOS) '/usr/local/bin/$tool',
        if (Platform.isLinux) '/usr/bin/$tool',
        if (Platform.isWindows)
          '${Platform.environment['ProgramFiles'] ?? 'C:\\Program Files'}\\libimobiledevice\\$tool.exe',
        if (Platform.isWindows) 'C:\\libimobiledevice\\$tool.exe',
      ];

  /// Folder next to the LVS executable where users can unzip the tools.
  static String get toolsDir {
    final dir = File(Platform.resolvedExecutable).parent.path;
    return '$dir${Platform.pathSeparator}tools';
  }

  /// `<app>/tools/<name>` or one level deeper (e.g. tools/platform-tools/adb
  /// after unzipping the official download there).
  String _beside(String name) {
    final exe = '$name$_exe';
    final sep = Platform.pathSeparator;
    final direct = '$toolsDir$sep$exe';
    if (File(direct).existsSync()) return direct;
    try {
      for (final e in Directory(toolsDir).listSync()) {
        if (e is Directory) {
          final f = '${e.path}$sep$exe';
          if (File(f).existsSync()) return f;
        }
      }
    } catch (_) {}
    return direct;
  }

  Future<String?> _find(String name, List<String> candidates) async {
    for (final c in candidates) {
      if (c.isNotEmpty && await File(c).exists()) return c;
    }
    try {
      final r = await Process.run(Platform.isWindows ? 'where' : 'which', [name]);
      if (r.exitCode == 0) {
        final first = (r.stdout as String).split(RegExp(r'\r?\n')).first.trim();
        if (first.isNotEmpty) return first;
      }
    } catch (_) {}
    return null;
  }

  Future<List<UsbPhone>> listDevices() async {
    final out = <UsbPhone>[];
    if (_adb != null) {
      try {
        final r = await Process.run(_adb!, ['devices', '-l'])
            .timeout(const Duration(seconds: 10));
        for (final line in (r.stdout as String).split(RegExp(r'\r?\n')).skip(1)) {
          final parts = line.trim().split(RegExp(r'\s+'));
          if (parts.length < 2) continue;
          final model = parts
              .firstWhere((p) => p.startsWith('model:'), orElse: () => 'model:Android')
              .substring(6)
              .replaceAll('_', ' ');
          out.add(UsbPhone(PhoneOs.android, parts[0], model, state: parts[1]));
        }
      } catch (_) {}
    }
    if (_ideviceId != null) {
      try {
        final r = await Process.run(_ideviceId!, ['-l'])
            .timeout(const Duration(seconds: 10));
        for (final udid in (r.stdout as String).split(RegExp(r'\r?\n'))) {
          final u = udid.trim().split(' ').first;
          if (u.isEmpty) continue;
          var name = 'iPhone';
          if (_ideviceInfo != null) {
            try {
              final n = await Process.run(_ideviceInfo!, ['-u', u, '-k', 'DeviceName'])
                  .timeout(const Duration(seconds: 5));
              final s = (n.stdout as String).trim();
              if (n.exitCode == 0 && s.isNotEmpty) name = s;
            } catch (_) {}
          }
          out.add(UsbPhone(PhoneOs.ios, u, name));
        }
      } catch (_) {}
    }
    return out;
  }

  /// Copies [account] to [phone] over USB. Returns the phone's device entry.
  Future<DeviceInfo> sync(UsbPhone phone, Account account, DeviceInfo me) async {
    if (!phone.ready) {
      throw UsbSyncException(phone.state == 'unauthorized'
          ? 'אשר "ניפוי באגים ב-USB" בטלפון ונסה שוב'
          : 'הטלפון לא מוכן (${phone.state})');
    }
    final tunnel = await _openTunnel(phone);
    try {
      final base = 'http://127.0.0.1:${tunnel.port}';
      Map<String, dynamic> hello;
      try {
        hello = await LvsClient.getJson(Uri.parse('$base/usb/hello'),
            timeout: const Duration(seconds: 5));
      } catch (_) {
        throw UsbSyncException('פתח את אפליקציית LVS בטלפון ונסה שוב');
      }
      if (hello['app'] != 'lvs') throw UsbSyncException('תגובה לא צפויה מהטלפון');
      final res = await LvsClient.postJson(
        Uri.parse('$base/usb/sync'),
        {'account': account.toJson(), 'device': me.toJson()},
        timeout: const Duration(seconds: 90), // user confirms on the phone
      );
      return DeviceInfo.fromJson((res['device'] as Map).cast<String, dynamic>());
    } on HttpException catch (e) {
      throw UsbSyncException(e.message == 'declined' ? 'הסנכרון נדחה בטלפון' : e.message);
    } on TimeoutException {
      throw UsbSyncException('לא התקבל אישור מהטלפון בזמן');
    } finally {
      await tunnel.close();
    }
  }

  Future<_Tunnel> _openTunnel(UsbPhone phone) async {
    if (phone.os == PhoneOs.android) {
      final r = await Process.run(_adb!, ['-s', phone.serial, 'forward', 'tcp:0', 'tcp:$kUsbPort']);
      final port = int.tryParse((r.stdout as String).trim());
      if (r.exitCode != 0 || port == null) {
        throw UsbSyncException('adb forward נכשל: ${(r.stderr as String).trim()}');
      }
      return _Tunnel(port, () async {
        await Process.run(_adb!, ['-s', phone.serial, 'forward', '--remove', 'tcp:$port']);
      });
    }
    if (_iproxy == null) throw UsbSyncException('iproxy לא נמצא');
    final port = await _freePort();
    // libimobiledevice >= 1.3 syntax, then the legacy one.
    for (final args in [
      ['$port:$kUsbPort', '-u', phone.serial],
      ['$port', '$kUsbPort', phone.serial],
    ]) {
      final p = await Process.start(_iproxy!, args);
      final exited = await p.exitCode
          .then((_) => true)
          .timeout(const Duration(milliseconds: 800), onTimeout: () => false);
      if (!exited) {
        return _Tunnel(port, () async => p.kill());
      }
    }
    throw UsbSyncException('iproxy נכשל. ודא ש-Apple Devices/iTunes מותקן והאייפון "סומך" במחשב');
  }

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }
}

class _Tunnel {
  _Tunnel(this.port, this.close);
  final int port;
  final Future<void> Function() close;
}

/// Pretty JSON helper for debugging dumps.
String prettyJson(Object o) => const JsonEncoder.withIndent('  ').convert(o);
