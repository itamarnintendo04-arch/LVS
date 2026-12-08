import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/account.dart';
import '../core/mkv.dart';

/// MKV playback uses ExoPlayer, i.e. Android phones and Android TV.
bool get canPlayMkv => Platform.isAndroid;

/// Joins mixed Hebrew/Latin/number fragments without bidi reordering.
String bidiJoin(Iterable<String> parts, [String sep = ' · ']) =>
    parts.where((p) => p.isNotEmpty).map((p) => '\u2068$p\u2069').join(sep);

String formatBytes(int b) {
  return '\u2066${_bytes(b)}\u2069'; // keep "17 KB" left-to-right
}

String _bytes(int b) {
  if (b < 1024) return '$b B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

/// Wraps a path / technical string so it renders left-to-right.
String ltr(String s) => '\u2066$s\u2069';

String formatDuration(int? ms) {
  if (ms == null) return '';
  final d = Duration(milliseconds: ms);
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

IconData trackIcon(TrackKind k) => switch (k) {
      TrackKind.video => Icons.movie,
      TrackKind.audio => Icons.audiotrack,
      TrackKind.subtitle => Icons.subtitles,
      TrackKind.other => Icons.insert_drive_file,
    };

IconData deviceIcon(DeviceKind k) => switch (k) {
      DeviceKind.desktop => Icons.computer,
      DeviceKind.phone => Icons.smartphone,
      DeviceKind.tv => Icons.tv,
    };

String deviceKindLabel(DeviceKind k) => switch (k) {
      DeviceKind.desktop => 'מחשב',
      DeviceKind.phone => 'טלפון',
      DeviceKind.tv => 'טלוויזיה',
    };

void showSnack(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Opens a folder in the OS file manager (desktop only).
Future<void> revealInFileManager(String path) async {
  if (Platform.isWindows) {
    await Process.run('explorer', [path]);
  } else if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else if (Platform.isLinux) {
    await Process.run('xdg-open', [path]);
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 64, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ]),
        ),
      );
}
