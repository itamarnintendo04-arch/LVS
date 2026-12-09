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
          localLibrary: widget.tv ? null : widget.services.library,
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

class RemoteItemScreen extends StatefulWidget {
  const RemoteItemScreen({
    super.key,
    required this.client,
    required this.library,
    required this.item,
    this.tv = false,
    this.localLibrary,
  });

  final LvsClient client;
  final RemoteLibrary library;
  final LibraryItem item;
  final bool tv;

  /// This device's library (null on TV): enables "download to this device".
  final Library? localLibrary;

  @override
  State<RemoteItemScreen> createState() => _RemoteItemScreenState();
}

class _RemoteItemScreenState extends State<RemoteItemScreen> {
  LvsClient get client => widget.client;
  RemoteLibrary get library => widget.library;
  LibraryItem get item => widget.item;
  bool get tv => widget.tv;

  bool get _downloaded => widget.localLibrary?.byId(item.id) != null;

  void _play(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          videoUri: Uri.parse(client.sourceUrl(library.baseUrl, item)),
          allowExternalSubtitles: !tv,
        ),
      ),
    );
  }

  Future<void> _download() async {
    final lib = widget.localLibrary!;
    final result = await showDialog<LibraryItem>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadDialog(
        title: item.title,
        run: (onProgress, cancel) => lib.download(
          remote: item,
          urlFor: (track, index) => track == null
              ? client.sourceUrl(library.baseUrl, item)
              : client.trackUrl(library.baseUrl, item, track, index),
          onProgress: onProgress,
          cancel: cancel,
        ),
      ),
    );
    if (!mounted) return;
    setState(() {});
    if (result != null) showSnack(context, '"${item.title}" נשמר במכשיר הזה (בספרייה)');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(item.title)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('ב-${library.device.name}', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 16),
        Wrap(spacing: 12, runSpacing: 12, children: [
          FilledButton.icon(
            autofocus: true,
            onPressed: (item.remoteHasSource ?? true) ? () => _play(context) : null,
            icon: const Icon(Icons.play_arrow, size: 32),
            label: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Text('נגן', style: TextStyle(fontSize: tv ? 22 : 16)),
            ),
          ),
          if (widget.localLibrary != null)
            _downloaded
                ? const Chip(
                    avatar: Icon(Icons.check_circle, color: Colors.green),
                    label: Text('נמצא במכשיר הזה'),
                  )
                : OutlinedButton.icon(
                    onPressed: _download,
                    icon: const Icon(Icons.download),
                    label: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      child: Text('הורד למכשיר הזה'
                          '${item.sourceSize > 0 ? ' (${formatBytes(item.sourceSize)})' : ''}'),
                    ),
                  ),
        ]),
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

typedef _DownloadRun = Future<LibraryItem> Function(
    void Function(int done, int total) onProgress, CancelToken cancel);

class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.title, required this.run});
  final String title;
  final _DownloadRun run;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  final _cancel = CancelToken();
  int _done = 0, _total = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final item = await widget.run((d, t) {
        if (mounted) {
          setState(() {
            _done = d;
            _total = t;
          });
        }
      }, _cancel);
      if (mounted) Navigator.pop(context, item);
    } on ExtractionCancelled {
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _total > 0 ? (_done / _total).clamp(0.0, 1.0) : null;
    return AlertDialog(
      title: Text(_error != null ? 'ההורדה נכשלה' : 'מוריד את "${widget.title}"…'),
      content: SizedBox(
        width: 400,
        child: _error != null
            ? Text(_error!)
            : Column(mainAxisSize: MainAxisSize.min, children: [
                LinearProgressIndicator(value: f),
                const SizedBox(height: 12),
                Text(bidiJoin([
                  if (f != null) '${(f * 100).toStringAsFixed(0)}%',
                  formatBytes(_done) + (_total > 0 ? ' / ${formatBytes(_total)}' : ''),
                ])),
              ]),
      ),
      actions: [
        if (_error != null)
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('סגור'))
        else
          TextButton(onPressed: _cancel.cancel, child: const Text('ביטול')),
      ],
    );
  }
}
