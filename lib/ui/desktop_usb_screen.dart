import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/usb_bridge.dart';
import 'common.dart';

/// Computer: copies the account to a phone connected with a USB cable.
class DesktopUsbScreen extends StatefulWidget {
  const DesktopUsbScreen({super.key, required this.services});
  final Services services;

  @override
  State<DesktopUsbScreen> createState() => _DesktopUsbScreenState();
}

class _DesktopUsbScreenState extends State<DesktopUsbScreen> {
  final _bridge = UsbBridge();
  List<UsbPhone> _phones = [];
  bool _scanning = false;
  bool _toolsChecked = false;
  String? _syncing; // serial being synced
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _bridge.locateTools();
    if (!mounted) return;
    setState(() => _toolsChecked = true);
    await _scan();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _scan(silent: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _recheckTools() async {
    await _bridge.locateTools();
    if (!mounted) return;
    setState(() {});
    await _scan();
    if (mounted) {
      final t = _bridge.tools;
      showSnack(context, t.adb != null || t.idevice != null ? 'הרכיבים נמצאו' : 'עדיין לא נמצאו רכיבים');
    }
  }

  Future<void> _scan({bool silent = false}) async {
    if (_scanning || _syncing != null) return;
    if (!silent) setState(() => _scanning = true);
    _scanning = true;
    final phones = await _bridge.listDevices();
    if (!mounted) return;
    setState(() {
      _phones = phones;
      _scanning = false;
    });
  }

  Future<void> _sync(UsbPhone phone) async {
    final s = widget.services;
    final account = s.account.value!;
    setState(() => _syncing = phone.serial);
    try {
      final me = await s.me();
      account.upsertDevice(me);
      final phoneInfo = await _bridge.sync(phone, account, me);
      account.upsertDevice(phoneInfo);
      await s.setAccount(account);
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            icon: const Icon(Icons.check_circle, color: Colors.green, size: 48),
            title: const Text('הטלפון סונכרן'),
            content: Text('החשבון הועבר ל-"${phoneInfo.name}".\n\n'
                'עכשיו פתח את LVS בטלוויזיה, ובטלפון היכנס ל"חיבור טלוויזיה" '
                'וסרוק את הברקוד שמופיע על המסך.'),
            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('סגור'))],
          ),
        );
      }
    } catch (e) {
      if (mounted) showSnack(context, '$e');
    } finally {
      if (mounted) setState(() => _syncing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tools = _bridge.tools;
    return Scaffold(
      appBar: AppBar(
        title: const Text('חיבור טלפון ב-USB'),
        actions: [
          IconButton(
            tooltip: 'חפש שוב',
            onPressed: _scanning ? null : _recheckTools,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: !_toolsChecked
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              const Text(
                '1. פתח את אפליקציית LVS בטלפון.\n'
                '2. חבר את הטלפון למחשב בכבל USB.\n'
                '3. לחץ "סנכרן" ליד הטלפון ואשר בטלפון.\n\n'
                'החשבון (והכתובת של המחשב ברשת) יועברו לטלפון, '
                'ואז אפשר לחבר את הטלוויזיה בסריקת ברקוד.',
                style: TextStyle(fontSize: 15, height: 1.5),
              ),
              const SectionTitle('טלפונים מחוברים'),
              if (_phones.isEmpty)
                Card(
                  child: ListTile(
                    leading: _scanning
                        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.usb_off),
                    title: const Text('לא נמצא טלפון מחובר'),
                    subtitle: const Text('הרשימה מתעדכנת אוטומטית'),
                  ),
                ),
              for (final p in _phones)
                Card(
                  child: ListTile(
                    leading: Icon(p.os == PhoneOs.ios ? Icons.phone_iphone : Icons.phone_android, size: 36),
                    title: Text(p.name),
                    subtitle: Text(p.ready
                        ? (p.os == PhoneOs.ios ? 'iPhone · ${p.serial}' : 'Android · ${p.serial}')
                        : p.state == 'unauthorized'
                            ? 'אשר "ניפוי באגים ב-USB" במסך הטלפון'
                            : 'מצב: ${p.state}'),
                    trailing: FilledButton.icon(
                      onPressed: _syncing == null && p.ready ? () => _sync(p) : null,
                      icon: _syncing == p.serial
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.sync),
                      label: Text(_syncing == p.serial ? 'ממתין לאישור בטלפון…' : 'סנכרן'),
                    ),
                  ),
                ),
              const SectionTitle('רכיבי USB במחשב'),
              _ToolTile(
                ok: tools.adb != null,
                title: 'Android – ADB',
                okText: tools.adb ?? '',
                help: 'לחץ "התקן" – ההורדה תיפתח בדפדפן. חלץ את קובץ ה-ZIP לתיקיית tools '
                    'של LVS ולחץ "בדוק שוב". בטלפון: הגדרות ← אפשרויות מפתח ← "ניפוי באגים ב-USB".',
                installs: [
                  _Install('התקן ADB', _adbUrl),
                ],
                onRecheck: _recheckTools,
              ),
              _ToolTile(
                ok: tools.idevice != null,
                title: 'iPhone – libimobiledevice (iproxy)',
                okText: tools.idevice ?? '',
                help: Platform.isWindows
                    ? '1. התקן את Apple Devices.\n'
                        '2. הורד את libimobiledevice ל-Windows (קובץ ZIP), חלץ לתיקיית tools '
                        'של LVS ולחץ "בדוק שוב".'
                    : Platform.isMacOS
                        ? 'בטרמינל: brew install libimobiledevice  ואז "בדוק שוב".'
                        : 'בטרמינל: sudo apt install libimobiledevice-utils usbmuxd  ואז "בדוק שוב".',
                installs: [
                  if (Platform.isWindows) ...const [
                    _Install('התקן Apple Devices', 'https://apps.microsoft.com/detail/9np83lwlpz9k'),
                    _Install('הורד libimobiledevice',
                        'https://github.com/libimobiledevice-win32/imobiledevice-net/releases/latest'),
                  ] else if (Platform.isMacOS)
                    const _Install('הוראות התקנה', 'https://formulae.brew.sh/formula/libimobiledevice')
                  else
                    const _Install('הוראות התקנה', 'https://libimobiledevice.org'),
                ],
                onRecheck: _recheckTools,
              ),
              if (tools.adb == null || tools.idevice == null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 72, top: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () async {
                        await Directory(UsbBridge.toolsDir).create(recursive: true);
                        await revealInFileManager(UsbBridge.toolsDir);
                      },
                      icon: const Icon(Icons.folder_open),
                      label: const Text('פתח את תיקיית tools'),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Text(
                'אין אפשרות לחבר בכבל? במסך "חשבון" אפשר להציג ברקוד חשבון '
                'ולסרוק אותו מהטלפון.',
                style: TextStyle(color: Theme.of(context).colorScheme.outline),
              ),
            ]),
    );
  }
}

class _Install {
  const _Install(this.label, this.url);
  final String label;
  final String url;
}

String get _adbUrl {
  const base = 'https://dl.google.com/android/repository/platform-tools-latest';
  if (Platform.isWindows) return '$base-windows.zip';
  if (Platform.isMacOS) return '$base-darwin.zip';
  return '$base-linux.zip';
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.ok,
    required this.title,
    required this.okText,
    required this.help,
    required this.installs,
    required this.onRecheck,
  });
  final bool ok;
  final String title, okText, help;
  final List<_Install> installs;
  final VoidCallback onRecheck;

  Future<void> _open(BuildContext context, String url) async {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) showSnack(context, 'לא ניתן לפתוח את הדפדפן: $url');
  }

  @override
  Widget build(BuildContext context) => ListTile(
        leading: Icon(ok ? Icons.check_circle : Icons.error_outline,
            color: ok ? Colors.green : Colors.orange),
        title: Text(title),
        subtitle: ok
            ? Text(ltr(okText))
            : Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(help),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final i in installs)
                      FilledButton.icon(
                        onPressed: () => _open(context, i.url),
                        icon: const Icon(Icons.download),
                        label: Text(i.label),
                      ),
                    OutlinedButton.icon(
                      onPressed: onRecheck,
                      icon: const Icon(Icons.refresh),
                      label: const Text('בדוק שוב'),
                    ),
                  ]),
                ]),
              ),
      );
}

/// First run on the computer: create the account.
class CreateAccountScreen extends StatefulWidget {
  const CreateAccountScreen({super.key, required this.services});
  final Services services;

  @override
  State<CreateAccountScreen> createState() => _CreateAccountScreenState();
}

class _CreateAccountScreenState extends State<CreateAccountScreen> {
  final _name = TextEditingController();

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final s = widget.services;
    final a = Account.create(name);
    a.upsertDevice(await s.me());
    await s.setAccount(a);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.live_tv, size: 72),
              const SizedBox(height: 12),
              const Text('LVS', style: TextStyle(fontSize: 36, fontWeight: FontWeight.bold)),
              const Text('Local Video Sharing'),
              const SizedBox(height: 32),
              const Text('צור חשבון מקומי. החשבון נשמר רק אצלך ומועבר לטלפון בכבל USB '
                  'ולטלוויזיה בסריקת ברקוד – בלי ענן.'),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'השם שלך',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => _create(),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: _create, child: const Text('צור חשבון')),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
