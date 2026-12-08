import 'package:material_ui/material_ui.dart';

import 'core/account.dart';
import 'core/library.dart';
import 'core/network.dart';

final navigatorKey = GlobalKey<NavigatorState>();

/// Everything the UI needs, created once at startup.
class Services {
  Services._(this.store, this.library, this.kind);

  final AccountStore store;
  final Library? library; // null on TV
  final DeviceKind kind;
  late final LvsServer server;
  UsbSyncServer? usbServer;
  DiscoveryResponder? discovery;

  final ValueNotifier<Account?> account = ValueNotifier(null);

  static Future<Services> init() async {
    final kind = currentDeviceKind;
    final store = await AccountStore.open();
    final library = kind == DeviceKind.tv ? null : await Library.open();
    final s = Services._(store, library, kind);
    s.account.value = store.account;
    s.server = LvsServer(
      deviceId: store.deviceId,
      deviceName: store.deviceName,
      kind: kind,
      accountGetter: () => s.account.value,
      library: library,
    );
    await s.server.start();
    if (kind != DeviceKind.tv) {
      s.discovery = DiscoveryResponder(store: store, httpPort: () => s.server.port);
      await s.discovery!.start();
    }
    if (kind == DeviceKind.phone) {
      s.usbServer = UsbSyncServer(
        store: store,
        confirm: _confirmUsb,
        onSynced: (a) => s.account.value = a,
      );
      await s.usbServer!.start();
    }
    return s;
  }

  Future<void> setAccount(Account? a) async {
    await store.saveAccount(a);
    account.value = a;
  }

  /// Info about this device, with its current LAN addresses.
  Future<DeviceInfo> me() async => DeviceInfo(
        id: store.deviceId,
        name: store.deviceName,
        kind: kind,
        addresses: await localAddresses(),
        port: server.port,
      );

  /// Restarts network listeners (e.g. after returning to the foreground).
  Future<void> resume() async {
    await server.start();
    await discovery?.start();
    await usbServer?.start();
  }

  static Future<bool> _confirmUsb(DeviceInfo from, Account account) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return false;
    final ok = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('סנכרון חשבון ב-USB'),
        content: Text('המחשב "${from.name}" מבקש להעביר לטלפון את החשבון '
            'של ${account.owner}.\n\nלאשר?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('דחה')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('אשר')),
        ],
      ),
    );
    return ok ?? false;
  }
}
