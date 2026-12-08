import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/network.dart';
import 'common.dart';

/// Opens the camera and returns the first QR value read.
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key, required this.title});
  final String title;

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Stack(children: [
        MobileScanner(
          onDetect: (capture) {
            if (_done) return;
            for (final b in capture.barcodes) {
              final v = b.rawValue;
              if (v != null && v.startsWith('lvs://')) {
                _done = true;
                Navigator.pop(context, v);
                return;
              }
            }
          },
        ),
        Center(
          child: Container(
            width: 260,
            height: 260,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 3),
              borderRadius: BorderRadius.circular(16),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Phone: connect a TV by scanning the QR shown in the TV app.
class PairTvScreen extends StatefulWidget {
  const PairTvScreen({super.key, required this.services});
  final Services services;

  @override
  State<PairTvScreen> createState() => _PairTvScreenState();
}

class _PairTvScreenState extends State<PairTvScreen> {
  bool _busy = false;

  Future<void> _scanTv() async {
    final s = widget.services;
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const QrScanPage(title: 'סרוק את הברקוד בטלוויזיה')),
    );
    if (value == null || !mounted) return;
    final code = PairingCode.tryParse(value);
    if (code == null) {
      showSnack(context, 'זה לא ברקוד חיבור של LVS בטלוויזיה');
      return;
    }
    setState(() => _busy = true);
    try {
      final account = s.account.value!;
      // Refresh our own entry so the TV knows where to find this phone.
      account.upsertDevice(await s.me());
      final tv = await code.send(account);
      account.upsertDevice(tv);
      await s.setAccount(account);
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            icon: const Icon(Icons.check_circle, color: Colors.green, size: 48),
            title: const Text('הטלוויזיה מחוברת!'),
            content: Text('"${tv.name}" מחוברת עכשיו לחשבון שלך ותציג את הספריות '
                'מהמחשב ומהטלפון.'),
            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('מעולה'))],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        showSnack(context, 'החיבור נכשל: $e\nודא שהטלפון והטלוויזיה באותה רשת Wi-Fi.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scanAccount() async {
    final value = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const QrScanPage(title: 'סרוק ברקוד חשבון מהמחשב')),
    );
    if (value == null || !mounted) return;
    final account = parseAccountQr(value);
    if (account == null) {
      showSnack(context, 'זה לא ברקוד חשבון של LVS');
      return;
    }
    final s = widget.services;
    account.upsertDevice(await s.me());
    await s.setAccount(account);
    if (mounted) showSnack(context, 'החשבון של ${account.owner} נשמר בטלפון');
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return ValueListenableBuilder(
      valueListenable: s.account,
      builder: (context, account, _) => Scaffold(
        appBar: AppBar(title: const Text('חיבור טלוויזיה')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          if (account == null) ...[
            const Icon(Icons.usb, size: 72),
            const SizedBox(height: 16),
            const Text('שלב 1: סנכרון עם המחשב',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'חבר את הטלפון למחשב בכבל USB, פתח במחשב את LVS ← "טלפון ב-USB" '
              'ולחץ "סנכרן". השאר את האפליקציה פתוחה בטלפון ואשר את הבקשה.\n\n'
              'באנדרואיד: יש להפעיל "ניפוי באגים ב-USB" בהגדרות המפתח.\n'
              'באייפון: אשר "סמוך על המחשב הזה" כשתתבקש.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: _scanAccount,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('אין כבל? סרוק ברקוד חשבון מהמחשב'),
            ),
          ] else ...[
            const Icon(Icons.tv, size: 72),
            const SizedBox(height: 16),
            const Text('שלב 2: חיבור הטלוויזיה',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'התקן ופתח את LVS בטלוויזיה (Android TV). יופיע ברקוד על המסך – '
              'סרוק אותו כאן. הטלפון והטלוויזיה צריכים להיות באותה רשת Wi-Fi.',
              style: TextStyle(height: 1.5),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _busy ? null : _scanTv,
              icon: _busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.qr_code_scanner),
              label: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_busy ? 'מתחבר…' : 'סרוק ברקוד בטלוויזיה'),
              ),
            ),
            const SectionTitle('טלוויזיות מחוברות'),
            for (final d in account.devices.where((d) => d.kind == DeviceKind.tv))
              ListTile(leading: const Icon(Icons.tv), title: Text(d.name)),
            if (!account.devices.any((d) => d.kind == DeviceKind.tv))
              const Text('עדיין אין.'),
          ],
        ]),
      ),
    );
  }
}
