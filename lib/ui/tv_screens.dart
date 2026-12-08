import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/network.dart';
import 'remote_screen.dart';

/// Android TV: pairing screen until an account arrives, then the libraries.
class TvRoot extends StatelessWidget {
  const TvRoot({super.key, required this.services});
  final Services services;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: services.account,
      builder: (context, account, _) => account == null
          ? TvPairScreen(services: services)
          : TvHome(services: services, account: account),
    );
  }
}

class TvPairScreen extends StatefulWidget {
  const TvPairScreen({super.key, required this.services, this.repair = false});
  final Services services;

  /// Opened from the home screen to replace the current account.
  final bool repair;

  @override
  State<TvPairScreen> createState() => _TvPairScreenState();
}

class _TvPairScreenState extends State<TvPairScreen> {
  String _code = '';
  int _failures = 0;
  List<String> _addresses = [];
  Timer? _ipTimer;

  @override
  void initState() {
    super.initState();
    _newCode();
    widget.services.server.pairHandler = _onPair;
    _refreshIps();
    _ipTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refreshIps());
  }

  @override
  void dispose() {
    _ipTimer?.cancel();
    if (widget.services.server.pairHandler == _onPair) {
      widget.services.server.pairHandler = null;
    }
    super.dispose();
  }

  void _newCode() {
    final r = Random.secure();
    _code = List.generate(6, (_) => r.nextInt(10)).join();
    _failures = 0;
  }

  Future<void> _refreshIps() async {
    final ips = await localAddresses();
    if (mounted && ips.join() != _addresses.join()) setState(() => _addresses = ips);
  }

  Future<bool> _onPair(String code, Account account) async {
    if (code != _code) {
      if (++_failures >= 5 && mounted) setState(_newCode);
      return false;
    }
    final s = widget.services;
    account.upsertDevice(await s.me());
    await s.setAccount(account);
    s.server.pairHandler = null;
    if (widget.repair && mounted) Navigator.pop(context);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final payload = PairingCode(
      hosts: _addresses,
      port: s.server.port,
      code: _code,
      deviceId: s.store.deviceId,
      name: s.store.deviceName,
    ).toUri();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('LVS', style: TextStyle(fontSize: 56, fontWeight: FontWeight.bold)),
                  const Text('Local Video Sharing', style: TextStyle(fontSize: 22)),
                  const SizedBox(height: 32),
                  const Text('חיבור הטלוויזיה', style: TextStyle(fontSize: 30)),
                  const SizedBox(height: 16),
                  const Text(
                    '1. ודא שהטלפון סונכרן עם המחשב בכבל USB.\n'
                    '2. פתח את LVS בטלפון ← "חיבור טלוויזיה".\n'
                    '3. סרוק את הברקוד שעל המסך.',
                    style: TextStyle(fontSize: 22, height: 1.6),
                  ),
                  const SizedBox(height: 24),
                  Text('קוד: $_code',
                      style: TextStyle(fontSize: 26, letterSpacing: 4, color: scheme.primary)),
                  const SizedBox(height: 8),
                  Text(
                    _addresses.isEmpty
                        ? 'הטלוויזיה לא מחוברת לרשת!'
                        : '${s.store.deviceName} · ${_addresses.first}',
                    style: TextStyle(fontSize: 18, color: scheme.outline),
                  ),
                  if (widget.repair) ...[
                    const SizedBox(height: 24),
                    OutlinedButton(
                      autofocus: true,
                      onPressed: () => Navigator.pop(context),
                      child: const Text('ביטול'),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 64),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
              ),
              child: _addresses.isEmpty
                  ? const SizedBox(
                      width: 320,
                      height: 320,
                      child: Center(child: Icon(Icons.wifi_off, size: 96, color: Colors.black54)),
                    )
                  : QrImageView(data: payload, size: 320),
            ),
          ]),
        ),
      ),
    );
  }
}

class TvHome extends StatelessWidget {
  const TvHome({super.key, required this.services, required this.account});
  final Services services;
  final Account account;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          // TV overscan safe area
          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Text('LVS', style: TextStyle(fontSize: 36, fontWeight: FontWeight.bold)),
              const SizedBox(width: 16),
              Text('החשבון של ${account.owner}', style: const TextStyle(fontSize: 20)),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TvPairScreen(services: services, repair: true),
                  ),
                ),
                icon: const Icon(Icons.qr_code),
                label: const Text('חיבור מחדש'),
              ),
            ]),
            const SizedBox(height: 8),
            Expanded(
              child: RemoteBrowser(services: services, account: account, tv: true),
            ),
          ]),
        ),
      ),
    );
  }
}
