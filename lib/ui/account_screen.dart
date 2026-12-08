import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/network.dart';
import 'common.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.services});
  final Services services;

  Future<void> _rename(BuildContext context) async {
    final c = TextEditingController(text: services.store.deviceName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('שם המכשיר'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('ביטול')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('שמור')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    services.store.deviceName = name;
    services.server.deviceName = name;
    final acc = services.account.value;
    if (acc != null) {
      acc.upsertDevice(await services.me());
      await services.setAccount(acc);
    }
  }

  void _showAccountQr(BuildContext context, Account a) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('ברקוד חשבון'),
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('סרוק מהטלפון: חיבור טלוויזיה ← "אין כבל? סרוק ברקוד חשבון".\n'
                'הברקוד מכיל את מפתח החשבון – אל תשתף אותו.'),
            const SizedBox(height: 16),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: accountQrPayload(a), size: 280),
            ),
          ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('סגור'))],
      ),
    );
  }

  Future<void> _leave(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('להסיר את החשבון מהמכשיר?'),
        content: const Text('הספרייה המקומית נשארת. כדי לחבר שוב יהיה צריך לסנכרן מחדש.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('ביטול')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('הסר')),
        ],
      ),
    );
    if (ok == true) await services.setAccount(null);
  }

  Future<void> _forget(BuildContext context, Account a, DeviceInfo d) async {
    a.devices.removeWhere((x) => x.id == d.id);
    await services.setAccount(a);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: services.account,
      builder: (context, account, _) => Scaffold(
        appBar: AppBar(title: const Text('חשבון')),
        body: ListView(children: [
          ListTile(
            leading: Icon(deviceIcon(services.kind)),
            title: Text(services.store.deviceName),
            subtitle: Text('המכשיר הזה · ${deviceKindLabel(services.kind)}'),
            trailing: IconButton(icon: const Icon(Icons.edit), onPressed: () => _rename(context)),
          ),
          FutureBuilder(
            future: localAddresses(),
            builder: (context, snap) => ListTile(
              leading: const Icon(Icons.lan),
              title: const Text('כתובת ברשת'),
              subtitle: Text(snap.data == null || snap.data!.isEmpty
                  ? 'לא מחובר לרשת'
                  : snap.data!.map((ip) => '$ip:${services.server.port}').join('\n')),
            ),
          ),
          const Divider(),
          if (account == null)
            const ListTile(
              leading: Icon(Icons.person_off),
              title: Text('אין חשבון במכשיר'),
              subtitle: Text('חבר את הטלפון למחשב ב-USB כדי לקבל את החשבון'),
            )
          else ...[
            ListTile(
              leading: const Icon(Icons.person),
              title: Text(account.owner),
              subtitle: Text('מזהה חשבון: ${account.id}'),
            ),
            const SectionTitle('מכשירים בחשבון'),
            for (final d in account.devices)
              ListTile(
                leading: Icon(deviceIcon(d.kind)),
                title: Text(d.name + (d.id == services.store.deviceId ? ' (המכשיר הזה)' : '')),
                subtitle: Text([
                  deviceKindLabel(d.kind),
                  if (d.addresses.isNotEmpty) d.addresses.join(', '),
                ].join(' · ')),
                trailing: d.id == services.store.deviceId
                    ? null
                    : IconButton(
                        tooltip: 'הסר מהרשימה',
                        icon: const Icon(Icons.close),
                        onPressed: () => _forget(context, account, d),
                      ),
              ),
            const SizedBox(height: 16),
            if (services.kind == DeviceKind.desktop)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: OutlinedButton.icon(
                  onPressed: () => _showAccountQr(context, account),
                  icon: const Icon(Icons.qr_code),
                  label: const Text('הצג ברקוד חשבון (חלופה ל-USB)'),
                ),
              ),
            if (services.kind != DeviceKind.desktop)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: OutlinedButton.icon(
                  onPressed: () => _leave(context),
                  icon: const Icon(Icons.logout),
                  label: const Text('הסר חשבון מהמכשיר'),
                ),
              ),
          ],
          const SizedBox(height: 32),
        ]),
      ),
    );
  }
}
