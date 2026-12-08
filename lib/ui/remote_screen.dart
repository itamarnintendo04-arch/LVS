import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/library.dart';
import '../core/mkv.dart';
import '../core/network.dart';
import 'common.dart';
import 'player_screen.dart';

/// Libraries shared by the other devices of the account.
class RemoteScreen extends StatelessWidget {
  const RemoteScreen({super.key, required this.services});
  final Services services;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: services.account,
      builder: (context, account, _) => Scaffold(
        appBar: AppBar(title: const Text('ספריות במכשירים אחרים')),
        body: account == null
            ? const EmptyState(
                icon: Icons.link_off,
                text: 'אין חשבון בטלפון.\nחבר את הטלפון למחשב בכבל USB ופתח במחשב '
                    '"טלפון ב-USB" כדי להעביר את החשבון.',
              )
            : RemoteBrowser(services: services, account: account),
      ),
    );
  }
}

class _DeviceResult {
  _DeviceResult(this.device, {this.library, this.error});
  final DeviceInfo device;
  final RemoteLibrary? library;
  final String? error;
}

class RemoteBrowser extends StatefulWidget {
  const RemoteBrowser({super.key, required this.services, required this.account, this.tv = false});
  final Services services;
  final Account account;
  final bool tv;

  @override
  State<RemoteBrowser> createState() => RemoteBrowserState();
}

class RemoteBrowserState extends State<RemoteBrowser> {
  bool _loading = false;
  List<_DeviceResult> _results = [];

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void didUpdateWidget(RemoteBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.account.id != widget.account.id) refresh();
  }

  Future<void> refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    final s = widget.services;
    final acc = widget.account;
    final myId = s.store.deviceId;

    // Known devices + whatever answers the LAN broadcast.
    final devices = <String, DeviceInfo>{
      for (final d in acc.devices)
        if (d.shares && d.id != myId) d.id: d,
    };
    final found = await discoverDevices(s.store);
    var changed = false;
    for (final f in found) {
      if (f.id == myId || !f.shares) continue;
      final known = devices[f.id];
      devices[f.id] = known == null
          ? f
          : known.copyWith(
              addresses: {...f.addresses, ...known.addresses}.toList(),
              port: f.port,
              lastSeen: DateTime.now());
      changed = true;
    }
    if (changed) {
      acc.mergeDevices(devices.values);
      await s.setAccount(acc);
    }

    final client = LvsClient(acc);
    final results = await Future.wait(devices.values.map((d) async {
      final base = await client.reachableBase(d);
      if (base == null) return _DeviceResult(d, error: 'לא זמין ברשת כרגע');
      try {
        return _DeviceResult(d, library: await client.library(d, base));
      } catch (e) {
        return _DeviceResult(d, error: '$e');
      }
    }));
    results.sort((a, b) => (a.library == null ? 1 : 0).compareTo(b.library == null ? 1 : 0));
    if (mounted) {
      setState(() {
        _results = results;
        _loading = false;
      });
    }
  }

  void _open(RemoteLibrary lib, LibraryItem item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => RemoteItemScreen(
          client: LvsClient(widget.account),
          library: lib,
          item: item,
          tv: widget.tv,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _results.isEmpty) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('מחפש מכשירים ברשת…'),
        ]),
      );
    }
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(children: [
          FilledButton.tonalIcon(
            autofocus: widget.tv && _results.every((r) => r.library?.items.isEmpty ?? true),
            onPressed: _loading ? null : refresh,
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            label: const Text('רענן'),
          ),
        ]),
      ),
    ];
    if (_results.isEmpty) {
      children.add(const EmptyState(
        icon: Icons.wifi_find,
        text: 'לא נמצאו מכשירים שמשתפים ספרייה.\n'
            'ודא שאפליקציית LVS פתוחה במחשב או בטלפון ושכולם באותה רשת Wi-Fi.',
      ));
    }
    var focusGiven = false;
    for (final r in _results) {
      children.add(ListTile(
        leading: Icon(deviceIcon(r.device.kind)),
        title: Text(r.device.name, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(r.error ?? '${r.library!.items.length} סרטים'),
      ));
      final items = r.library?.items ?? const <LibraryItem>[];
      if (items.isEmpty) continue;
      children.add(Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Wrap(spacing: 12, runSpacing: 12, children: [
          for (final (i, item) in items.indexed)
            _ItemCard(
              item: item,
              big: widget.tv,
              autofocus: widget.tv && !focusGiven && i == 0,
              onTap: () => _open(r.library!, item),
            ),
        ]),
      ));
      focusGiven = true;
    }
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(padding: const EdgeInsets.only(bottom: 32), children: children),
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({required this.item, required this.onTap, this.big = false, this.autofocus = false});
  final LibraryItem item;
  final VoidCallback onTap;
  final bool big;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final audio = item.tracks.where((t) => t.kind == TrackKind.audio).length;
    final subs = item.tracks.where((t) => t.isTextSubtitle).length;
    return SizedBox(
      width: big ? 300 : 220,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          autofocus: autofocus,
          onTap: onTap,
          focusColor: scheme.primary.withValues(alpha: 0.35),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                height: big ? 120 : 90,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.movie, size: big ? 56 : 40, color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 8),
              Text(item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: big ? 20 : 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(bidiJoin([
                if (item.durationMs != null) formatDuration(item.durationMs),
                '$audio אודיו',
                '$subs כתוביות',
              ]),
                  style: TextStyle(color: scheme.outline, fontSize: big ? 15 : 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

class RemoteItemScreen extends StatelessWidget {
  const RemoteItemScreen({
    super.key,
    required this.client,
    required this.library,
    required this.item,
    this.tv = false,
  });

  final LvsClient client;
  final RemoteLibrary library;
  final LibraryItem item;
  final bool tv;

  void _play(BuildContext context) {
    final subs = <SubtitleOption>[
      for (final t in item.tracks)
        if (t.isTextSubtitle && item.extracted[t.number] != null)
          SubtitleOption(
            t.description,
            () => client.fetchText(client.trackUrl(library.baseUrl, item, t.number)),
          ),
    ];
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          videoUri: Uri.parse(client.sourceUrl(library.baseUrl, item)),
          subtitles: subs,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(item.title)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('ב-${library.device.name}', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 16),
        if (canPlayMkv)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              autofocus: true,
              onPressed: () => _play(context),
              icon: const Icon(Icons.play_arrow, size: 32),
              label: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text('נגן', style: TextStyle(fontSize: tv ? 22 : 16)),
              ),
            ),
          ),
        const SectionTitle('רצועות'),
        for (final t in item.tracks)
          ListTile(
            leading: Icon(trackIcon(t.kind)),
            title: Text('${t.kindLabel} #${t.number}'),
            subtitle: Text(t.description),
            trailing: item.extracted[t.number] != null
                ? const Icon(Icons.check_circle, color: Colors.green)
                : null,
          ),
      ]),
    );
  }
}
