import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../core/account.dart';
import '../core/library.dart';
import '../core/mkv.dart';
import 'common.dart';
import 'player_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key, required this.services});
  final Services services;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  bool _picking = false;

  Library get _lib => widget.services.library!;

  Future<void> _add() async {
    final desktop = widget.services.kind == DeviceKind.desktop;
    setState(() => _picking = true);
    PlatformFile? picked;
    try {
      picked = await FilePicker.pickFile(
        dialogTitle: 'בחר קובץ MKV',
        // Mobile pickers do not always know the .mkv MIME type.
        type: desktop ? FileType.custom : FileType.any,
        allowedExtensions: desktop ? const ['mkv', 'mka', 'mks', 'webm'] : null,
      );
    } catch (e) {
      if (mounted) showSnack(context, 'שגיאה בבחירת קובץ: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    final path = picked?.path;
    if (path == null || !mounted) return;

    MkvInfo info;
    try {
      info = probeMkv(path);
    } catch (e) {
      if (mounted) showSnack(context, 'לא ניתן לקרוא את הקובץ: $e');
      return;
    }
    if (!mounted) return;
    final choice = await showDialog<_ImportChoice>(
      context: context,
      builder: (_) => TrackPickerDialog(info: info, fileName: picked!.name, desktop: desktop),
    );
    if (choice == null || !mounted) return;
    final item = await showDialog<LibraryItem>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ImportProgressDialog(
        library: _lib,
        path: path,
        info: info,
        choice: choice,
      ),
    );
    if (item != null && mounted) {
      showSnack(context, 'חולצו ${item.extracted.length} רצועות מ-"${item.title}"');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('הספרייה שלי')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _picking ? null : _add,
        icon: _picking
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.add),
        label: const Text('העלה MKV'),
      ),
      body: StreamBuilder(
        stream: _lib.changes,
        builder: (context, _) {
          if (_lib.items.isEmpty) {
            return const EmptyState(
              icon: Icons.video_file,
              text: 'עדיין אין קבצים.\nהעלה קובץ MKV כדי לחלץ ממנו רצועות אודיו, כתוביות ווידאו.',
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.only(bottom: 96),
            itemCount: _lib.items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final item = _lib.items[i];
              final counts = <TrackKind, int>{};
              for (final t in item.tracks) {
                counts[t.kind] = (counts[t.kind] ?? 0) + 1;
              }
              return ListTile(
                leading: const Icon(Icons.movie_outlined, size: 36),
                title: Text(item.title),
                subtitle: Text(bidiJoin([
                  formatBytes(item.sourceSize),
                  if (item.durationMs != null) formatDuration(item.durationMs),
                  '${item.extracted.length}/${item.tracks.length} רצועות חולצו',
                ])),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => LocalItemScreen(services: widget.services, item: item)),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _ImportChoice {
  _ImportChoice(this.tracks, this.copySource);
  final List<int> tracks;
  final bool copySource;
}

class TrackPickerDialog extends StatefulWidget {
  const TrackPickerDialog(
      {super.key, required this.info, required this.fileName, required this.desktop});
  final MkvInfo info;
  final String fileName;
  final bool desktop;

  @override
  State<TrackPickerDialog> createState() => _TrackPickerDialogState();
}

class _TrackPickerDialogState extends State<TrackPickerDialog> {
  late final Set<int> _selected = {
    // Video is usually the biggest part and stays in the original file.
    for (final t in widget.info.tracks)
      if (t.kind != TrackKind.video) t.number,
  };
  bool _copySource = true;

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    return AlertDialog(
      title: Text(widget.fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 520,
        child: ListView(shrinkWrap: true, children: [
          Text('${formatBytes(info.fileSize)}'
              '${info.duration != null ? ' · ${formatDuration(info.duration!.inMilliseconds)}' : ''}'
              ' · ${info.tracks.length} רצועות'),
          const SizedBox(height: 8),
          for (final t in info.tracks)
            CheckboxListTile(
              value: _selected.contains(t.number),
              onChanged: (v) => setState(() =>
                  v == true ? _selected.add(t.number) : _selected.remove(t.number)),
              secondary: Icon(trackIcon(t.kind)),
              title: Text('${t.kindLabel} #${t.number} → .${t.outputExtension}'),
              subtitle: Text(t.description),
              dense: true,
            ),
          if (!widget.desktop)
            SwitchListTile(
              value: _copySource,
              onChanged: (v) => setState(() => _copySource = v),
              title: const Text('שמור את הסרט המקורי'),
              subtitle: const Text('נדרש כדי לצפות בו בטלוויזיה מהטלפון'),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('ביטול')),
        FilledButton.icon(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(
                  context,
                  _ImportChoice(_selected.toList()..sort(),
                      widget.desktop ? false : _copySource)),
          icon: const Icon(Icons.call_split),
          label: Text('חלץ ${_selected.length} רצועות'),
        ),
      ],
    );
  }
}

class _ImportProgressDialog extends StatefulWidget {
  const _ImportProgressDialog(
      {required this.library, required this.path, required this.info, required this.choice});
  final Library library;
  final String path;
  final MkvInfo info;
  final _ImportChoice choice;

  @override
  State<_ImportProgressDialog> createState() => _ImportProgressDialogState();
}

class _ImportProgressDialogState extends State<_ImportProgressDialog> {
  final _cancel = CancelToken();
  String _stage = 'extract';
  double _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final item = await widget.library.import(
        sourcePath: widget.path,
        info: widget.info,
        trackNumbers: widget.choice.tracks,
        copySource: widget.choice.copySource,
        cancel: _cancel,
        onProgress: (stage, f) {
          if (mounted) {
            setState(() {
              _stage = stage;
              _progress = f;
            });
          }
        },
      );
      if (mounted) Navigator.pop(context, item);
    } on ExtractionCancelled {
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_error != null
          ? 'החילוץ נכשל'
          : _stage == 'copy'
              ? 'מעתיק את הקובץ…'
              : 'מחלץ רצועות…'),
      content: SizedBox(
        width: 400,
        child: _error != null
            ? Text(_error!)
            : Column(mainAxisSize: MainAxisSize.min, children: [
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 12),
                Text('${(_progress * 100).toStringAsFixed(0)}%'),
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

/// Details of an item in the local library.
class LocalItemScreen extends StatelessWidget {
  const LocalItemScreen({super.key, required this.services, required this.item});
  final Services services;
  final LibraryItem item;

  Library get _lib => services.library!;
  bool get _desktop => services.kind == DeviceKind.desktop;

  String _path(String name) => '${_lib.itemDir(item.id)}${Platform.pathSeparator}$name';

  void _play(BuildContext context) {
    final subs = <SubtitleOption>[
      for (final t in item.tracks)
        if (t.isTextSubtitle && item.extracted[t.number] != null)
          SubtitleOption(
            t.description,
            () => File(_path(item.extracted[t.number]!.first)).readAsString(),
          ),
    ];
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          videoUri: Uri.file(item.sourcePath),
          subtitles: subs,
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('למחוק?'),
        content: Text(_desktop
            ? 'הרצועות שחולצו יימחקו. הקובץ המקורי במחשב לא יימחק.'
            : 'הסרט והרצועות שחולצו יימחקו מהטלפון.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('ביטול')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('מחק')),
        ],
      ),
    );
    if (ok == true) {
      await _lib.delete(item.id);
      if (context.mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(item.title),
        actions: [
          if (_desktop)
            IconButton(
              tooltip: 'פתח תיקייה',
              icon: const Icon(Icons.folder_open),
              onPressed: () => revealInFileManager(_lib.itemDir(item.id)),
            ),
          IconButton(
            tooltip: 'מחק',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _delete(context),
          ),
        ],
      ),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(bidiJoin([
            formatBytes(item.sourceSize),
            if (item.durationMs != null) formatDuration(item.durationMs),
          ])),
          subtitle: Text(ltr(item.sourcePath), maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: item.hasSource && canPlayMkv
              ? FilledButton.icon(
                  onPressed: () => _play(context),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('נגן'),
                )
              : null,
        ),
        const SectionTitle('רצועות'),
        for (final t in item.tracks) ...[
          ListTile(
            leading: Icon(trackIcon(t.kind)),
            title: Text('${t.kindLabel} #${t.number}'),
            subtitle: Text(t.description),
            trailing: item.extracted[t.number] == null
                ? const Text('לא חולץ')
                : const Icon(Icons.check_circle, color: Colors.green),
          ),
          for (final name in item.extracted[t.number] ?? const <String>[])
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 56),
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.insert_drive_file_outlined),
                title: Text(ltr(name)),
                subtitle: Text(_fileSize(_path(name))),
                trailing: _desktop
                    ? null
                    : IconButton(
                        tooltip: 'שתף / שמור',
                        icon: const Icon(Icons.ios_share),
                        onPressed: () => SharePlus.instance
                            .share(ShareParams(files: [XFile(_path(name))])),
                      ),
              ),
            ),
        ],
      ]),
    );
  }

  static String _fileSize(String path) {
    try {
      return formatBytes(File(path).lengthSync());
    } catch (_) {
      return '';
    }
  }
}
