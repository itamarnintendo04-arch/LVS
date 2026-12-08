import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show appFlavor;
import 'package:shared_preferences/shared_preferences.dart';

/// What this build of LVS runs on.
enum DeviceKind { desktop, phone, tv }

/// Set at build time: `--flavor tv` (or `--dart-define=LVS_MODE=tv`) builds
/// the Android TV app.
const String kBuildMode = String.fromEnvironment('LVS_MODE', defaultValue: '');

DeviceKind get currentDeviceKind {
  if (kBuildMode == 'tv' || appFlavor == 'tv') return DeviceKind.tv;
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    return DeviceKind.desktop;
  }
  return DeviceKind.phone;
}

String randomHex(int bytes) {
  final r = Random.secure();
  return List.generate(bytes, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'))
      .join();
}

/// A device that belongs to the account.
class DeviceInfo {
  DeviceInfo({
    required this.id,
    required this.name,
    required this.kind,
    this.addresses = const [],
    this.port = kHttpPort,
    DateTime? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now();

  final String id;
  final String name;
  final DeviceKind kind;
  final List<String> addresses;
  final int port;
  final DateTime lastSeen;

  bool get shares => kind != DeviceKind.tv;

  DeviceInfo copyWith({String? name, List<String>? addresses, int? port, DateTime? lastSeen}) =>
      DeviceInfo(
        id: id,
        name: name ?? this.name,
        kind: kind,
        addresses: addresses ?? this.addresses,
        port: port ?? this.port,
        lastSeen: lastSeen ?? this.lastSeen,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'addresses': addresses,
        'port': port,
        'lastSeen': lastSeen.toIso8601String(),
      };

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
        id: j['id'] as String,
        name: (j['name'] as String?) ?? '?',
        kind: DeviceKind.values.firstWhere((k) => k.name == j['kind'],
            orElse: () => DeviceKind.desktop),
        addresses: ((j['addresses'] as List?) ?? const []).cast<String>(),
        port: (j['port'] as int?) ?? kHttpPort,
        lastSeen: DateTime.tryParse((j['lastSeen'] as String?) ?? ''),
      );
}

/// The shared LVS account. It never leaves the local network: it is created
/// on the computer, copied to the phone over USB and to the TV by QR pairing.
class Account {
  Account({
    required this.id,
    required this.owner,
    required this.secret,
    required this.createdAt,
    List<DeviceInfo>? devices,
  }) : devices = devices ?? [];

  factory Account.create(String owner) => Account(
        id: randomHex(8),
        owner: owner,
        secret: randomHex(24),
        createdAt: DateTime.now(),
      );

  final String id;
  final String owner;

  /// Shared secret: every request between devices must carry it.
  final String secret;
  final DateTime createdAt;
  final List<DeviceInfo> devices;

  /// Adds or refreshes a device entry.
  void upsertDevice(DeviceInfo d) {
    devices.removeWhere((x) => x.id == d.id);
    devices.add(d);
  }

  /// Merges another copy of the same account (keeps newest device data).
  void mergeDevices(Iterable<DeviceInfo> others) {
    for (final d in others) {
      final i = devices.indexWhere((x) => x.id == d.id);
      if (i < 0) {
        devices.add(d);
      } else if (d.lastSeen.isAfter(devices[i].lastSeen)) {
        devices[i] = d;
      }
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'owner': owner,
        'secret': secret,
        'createdAt': createdAt.toIso8601String(),
        'devices': devices.map((d) => d.toJson()).toList(),
      };

  factory Account.fromJson(Map<String, dynamic> j) => Account(
        id: j['id'] as String,
        owner: (j['owner'] as String?) ?? '',
        secret: j['secret'] as String,
        createdAt: DateTime.tryParse((j['createdAt'] as String?) ?? '') ?? DateTime.now(),
        devices: ((j['devices'] as List?) ?? const [])
            .map((e) => DeviceInfo.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

const int kDiscoveryPort = 47320;
const int kHttpPort = 47321;
const int kUsbPort = 47322;

/// Persists the account and this device's identity.
class AccountStore {
  AccountStore._(this._prefs);

  static Future<AccountStore> open() async =>
      AccountStore._(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;

  String get deviceId {
    var id = _prefs.getString('deviceId');
    if (id == null) {
      id = randomHex(8);
      _prefs.setString('deviceId', id);
    }
    return id;
  }

  String get deviceName =>
      _prefs.getString('deviceName') ?? _defaultDeviceName();

  set deviceName(String v) => _prefs.setString('deviceName', v);

  Account? get account {
    final s = _prefs.getString('account');
    if (s == null) return null;
    try {
      return Account.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> saveAccount(Account? a) async {
    if (a == null) {
      await _prefs.remove('account');
    } else {
      await _prefs.setString('account', jsonEncode(a.toJson()));
    }
  }

  static String _defaultDeviceName() {
    switch (currentDeviceKind) {
      case DeviceKind.tv:
        return 'LVS TV';
      case DeviceKind.phone:
        return Platform.isIOS ? 'iPhone' : 'Android';
      case DeviceKind.desktop:
        try {
          return Platform.localHostname;
        } catch (_) {
          return 'Computer';
        }
    }
  }
}

/// IPv4 LAN addresses of this device (private ranges first).
Future<List<String>> localAddresses() async {
  try {
    final ifs = await NetworkInterface.list(
        type: InternetAddressType.IPv4, includeLoopback: false);
    final all = <String>[
      for (final i in ifs)
        for (final a in i.addresses)
          if (!a.isLoopback && !a.isLinkLocal) a.address,
    ];
    int rank(String ip) {
      if (ip.startsWith('192.168.')) return 0;
      if (ip.startsWith('10.')) return 1;
      if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) return 2;
      return 3;
    }

    all.sort((a, b) => rank(a).compareTo(rank(b)));
    return all;
  } catch (_) {
    return [];
  }
}
