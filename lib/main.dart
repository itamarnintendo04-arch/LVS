import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'app_state.dart';
import 'core/account.dart';
import 'ui/account_screen.dart';
import 'ui/desktop_usb_screen.dart';
import 'ui/library_screen.dart';
import 'ui/pair_tv_screen.dart';
import 'ui/remote_screen.dart';
import 'ui/tv_screens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized(); // libmpv player (MKV everywhere)
  final services = await Services.init();
  runApp(LvsApp(services: services));
}

class LvsApp extends StatefulWidget {
  const LvsApp({super.key, required this.services});
  final Services services;

  @override
  State<LvsApp> createState() => _LvsAppState();
}

class _LvsAppState extends State<LvsApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Mobile OSes may close sockets in the background.
    if (state == AppLifecycleState.resumed) widget.services.resume();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final tv = s.kind == DeviceKind.tv;
    return MaterialApp(
      title: 'LVS',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF3D7BFF), brightness: Brightness.dark),
        useMaterial3: true,
        visualDensity: tv ? VisualDensity.comfortable : null,
      ),
      // Android TV remotes send "select"/"center"; make them press buttons.
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.gameButtonA): const ActivateIntent(),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): const ActivateIntent(),
      },
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: switch (s.kind) {
        DeviceKind.tv => TvRoot(services: s),
        DeviceKind.desktop => DesktopHome(services: s),
        DeviceKind.phone => PhoneHome(services: s),
      },
    );
  }
}

class DesktopHome extends StatefulWidget {
  const DesktopHome({super.key, required this.services});
  final Services services;

  @override
  State<DesktopHome> createState() => _DesktopHomeState();
}

class _DesktopHomeState extends State<DesktopHome> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return ValueListenableBuilder(
      valueListenable: s.account,
      builder: (context, account, _) {
        if (account == null) return CreateAccountScreen(services: s);
        final pages = [
          LibraryScreen(services: s),
          RemoteScreen(services: s),
          DesktopUsbScreen(services: s),
          AccountScreen(services: s),
        ];
        return Scaffold(
          body: Row(children: [
            NavigationRail(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              labelType: NavigationRailLabelType.all,
              leading: const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('LVS', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              ),
              destinations: const [
                NavigationRailDestination(icon: Icon(Icons.video_library), label: Text('ספרייה')),
                NavigationRailDestination(icon: Icon(Icons.devices), label: Text('מכשירים')),
                NavigationRailDestination(icon: Icon(Icons.usb), label: Text('טלפון ב-USB')),
                NavigationRailDestination(icon: Icon(Icons.person), label: Text('חשבון')),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: pages[_tab]),
          ]),
        );
      },
    );
  }
}

class PhoneHome extends StatefulWidget {
  const PhoneHome({super.key, required this.services});
  final Services services;

  @override
  State<PhoneHome> createState() => _PhoneHomeState();
}

class _PhoneHomeState extends State<PhoneHome> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final pages = [
      LibraryScreen(services: s),
      RemoteScreen(services: s),
      PairTvScreen(services: s),
      AccountScreen(services: s),
    ];
    return Scaffold(
      body: SafeArea(child: pages[_tab]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.video_library), label: 'ספרייה'),
          NavigationDestination(icon: Icon(Icons.devices), label: 'מכשירים'),
          NavigationDestination(icon: Icon(Icons.tv), label: 'חיבור טלוויזיה'),
          NavigationDestination(icon: Icon(Icons.person), label: 'חשבון'),
        ],
      ),
    );
  }
}
