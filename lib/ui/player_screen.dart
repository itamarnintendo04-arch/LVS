import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Full-screen MKV player (libmpv via media_kit) for every platform:
/// computer, phone and TV.
///
/// * Audio button: switch between the audio tracks inside the file.
/// * Subtitles button: pick a subtitle track inside the file, or (not on TV)
///   load an external .srt/.ass/.vtt file.
/// * TV remote: center = play/pause, left/right = seek 10s, up/down = controls.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.title,
    required this.videoUri,
    this.allowExternalSubtitles = true,
  });

  final String title;
  final Uri videoUri;

  /// False on TV: only the subtitles that already exist can be chosen.
  final bool allowExternalSubtitles;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player = Player();
  late final VideoController _video = VideoController(_player);
  final _subs = <StreamSubscription<Object?>>[];

  bool _playing = false;
  bool _buffering = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _error;

  bool _controls = true;
  Timer? _hideTimer;
  final _rootFocus = FocusNode();
  final _playFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _subs.addAll([
      _player.stream.playing.listen((v) => _set(() => _playing = v)),
      _player.stream.buffering.listen((v) => _set(() => _buffering = v)),
      _player.stream.position.listen((v) => _set(() => _position = v)),
      _player.stream.duration.listen((v) => _set(() {
            _duration = v;
            if (v > Duration.zero) _error = null;
          })),
      _player.stream.error.listen((e) {
        if (e.isEmpty) return;
        // Once the video is running, errors (e.g. no audio device) are
        // warnings; only a file that never starts is fatal.
        if (_duration > Duration.zero) {
          _snack(e);
        } else {
          _set(() => _error = e);
        }
      }),
    ]);
    final uri = widget.videoUri;
    _player.open(Media(uri.isScheme('file') ? uri.toFilePath() : uri.toString()));
    _scheduleHide();
  }

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _rootFocus.dispose();
    _playFocus.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ------------------------------------------------------------ controls

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _playing) {
        setState(() => _controls = false);
        _rootFocus.requestFocus();
      }
    });
  }

  void _showControls() {
    if (!_controls) {
      setState(() => _controls = true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _playFocus.requestFocus());
    }
    _scheduleHide();
  }

  void _togglePlay() {
    _player.playOrPause();
    _showControls();
  }

  void _seek(int seconds) {
    var t = _position + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    if (_duration > Duration.zero && t > _duration) t = _duration;
    _player.seek(t);
    _showControls();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlay();
      return KeyEventResult.handled;
    }
    if (_controls) return KeyEventResult.ignored; // buttons handle the rest
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.space) {
      _togglePlay();
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      _seek(-10);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      _seek(10);
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      _showControls();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // -------------------------------------------------------------- tracks

  static bool _real(String id) => id != 'auto' && id != 'no';

  /// mpv reports "auto" until the user picks: then the default (or first)
  /// track is the one playing.
  static bool _isCurrent(String id, String currentId, bool? isDefault, int index) =>
      id == currentId || (currentId == 'auto' && (isDefault == true || index == 0));

  static const _languages = {
    'heb': 'עברית', 'he': 'עברית', 'iw': 'עברית',
    'eng': 'אנגלית', 'en': 'אנגלית',
    'ara': 'ערבית', 'ar': 'ערבית',
    'rus': 'רוסית', 'ru': 'רוסית',
    'fre': 'צרפתית', 'fra': 'צרפתית', 'fr': 'צרפתית',
    'spa': 'ספרדית', 'es': 'ספרדית',
    'ger': 'גרמנית', 'deu': 'גרמנית', 'de': 'גרמנית',
    'jpn': 'יפנית', 'ja': 'יפנית',
  };

  static String _codec(String c) => switch (c.toLowerCase()) {
        'subrip' => 'SRT',
        'ass' || 'ssa' => 'ASS',
        'hdmv_pgs_subtitle' => 'PGS',
        'dvd_subtitle' => 'VobSub',
        'webvtt' => 'WebVTT',
        'eac3' => 'E-AC3',
        _ => c.toUpperCase(),
      };

  static String _label(String? title, String? lang, List<String> extra, String fallback) {
    final l = lang == null ? null : (_languages[lang.toLowerCase()] ?? lang);
    final parts = <String>[
      if (title != null && title.isNotEmpty) title,
      if (l != null && l.isNotEmpty && l != 'und' && l != title) l,
      ...extra,
    ];
    return parts.isEmpty ? fallback : parts.join(' · ');
  }

  Future<void> _chooseAudio() async {
    _hideTimer?.cancel();
    final tracks = _player.state.tracks.audio.where((t) => _real(t.id)).toList();
    final current = _player.state.track.audio;
    if (tracks.isEmpty) {
      _snack('אין רצועות אודיו בקובץ');
      return _showControls();
    }
    final picked = await _pick<AudioTrack>(
      title: 'רצועת שמע',
      options: [
        for (final (i, t) in tracks.indexed)
          _Option(
            t,
            _label(t.title, t.language, [
              if (t.codec != null) _codec(t.codec!),
              if (t.channelscount != null) '${t.channelscount}ch',
            ], 'רצועה ${i + 1}'),
            _isCurrent(t.id, current.id, t.isDefault, i),
          ),
      ],
    );
    if (picked != null) await _player.setAudioTrack(picked);
    _showControls();
  }

  Future<void> _chooseSubtitle() async {
    _hideTimer?.cancel();
    final tracks = _player.state.tracks.subtitle.where((t) => _real(t.id)).toList();
    final current = _player.state.track.subtitle;
    const upload = SubtitleTrack('__upload__', null, null);
    final picked = await _pick<SubtitleTrack>(
      title: 'כתוביות',
      options: [
        _Option(SubtitleTrack.no(), 'ללא כתוביות', current.id == 'no'),
        for (final (i, t) in tracks.indexed)
          _Option(
            t,
            _label(t.title, t.language,
                [if (t.codec != null) _codec(t.codec!)], 'כתוביות ${i + 1}'),
            _isCurrent(t.id, current.id, t.isDefault, i) && !current.uri && !current.data,
          ),
        if (current.uri)
          _Option(current, 'קובץ חיצוני: ${current.title ?? ''}', true),
        if (widget.allowExternalSubtitles)
          const _Option(upload, 'העלה קובץ כתוביות…', false, icon: Icons.upload_file),
      ],
    );
    if (picked == null) return _showControls();
    if (picked.id == '__upload__') {
      await _uploadSubtitle();
    } else {
      await _player.setSubtitleTrack(picked);
    }
    _showControls();
  }

  Future<void> _uploadSubtitle() async {
    try {
      final f = await FilePicker.pickFile(
        dialogTitle: 'בחר קובץ כתוביות',
        type: FileType.any, // .srt/.ass are unknown MIME types on phones
      );
      final path = f?.path;
      if (path == null) return;
      final ext = path.split('.').last.toLowerCase();
      if (!const ['srt', 'ass', 'ssa', 'vtt', 'sub'].contains(ext)) {
        _snack('סוג קובץ לא נתמך. בחר קובץ srt / ass / vtt');
        return;
      }
      await _player.setSubtitleTrack(SubtitleTrack.uri(path, title: f!.name));
    } catch (e) {
      _snack('טעינת הכתוביות נכשלה: $e');
    }
  }

  Future<T?> _pick<T>({required String title, required List<_Option<T>> options}) {
    final anySelected = options.any((o) => o.selected);
    return showDialog<T>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        content: SizedBox(
          width: 420,
          child: ListView(shrinkWrap: true, children: [
            for (final (i, o) in options.indexed)
              ListTile(
                // TV remote: focus starts on the current choice.
                autofocus: o.selected || (!anySelected && i == 0),
                selected: o.selected,
                leading: Icon(o.icon ??
                    (o.selected ? Icons.radio_button_checked : Icons.radio_button_off)),
                title: Text(o.label),
                onTap: () => Navigator.pop(c, o.value),
              ),
          ]),
        ),
      ),
    );
  }

  void _snack(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  String _fmt(Duration d) {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  // ----------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: MouseRegion(
          onHover: (_) => _showControls(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _controls ? setState(() => _controls = false) : _showControls(),
            onDoubleTap: _togglePlay,
            child: Stack(fit: StackFit.expand, children: [
              Video(
                controller: _video,
                controls: NoVideoControls,
                subtitleViewConfiguration: SubtitleViewConfiguration(
                  style: const TextStyle(
                    fontSize: 34,
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                  ),
                  padding: EdgeInsets.only(bottom: _controls ? 140 : 40, left: 24, right: 24),
                ),
              ),
              if (_error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text('לא ניתן לנגן את הקובץ:\n$_error',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, fontSize: 18)),
                  ),
                )
              else if (_buffering)
                const Center(child: CircularProgressIndicator()),
              if (_controls) _buildControls(),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _buildControls() {
    final total = _duration.inMilliseconds;
    final pos = _position.inMilliseconds.clamp(0, total > 0 ? total : 0);
    return Directionality(
      // Media timelines run left-to-right even in Hebrew UIs.
      textDirection: TextDirection.ltr,
      child: Stack(fit: StackFit.expand, children: [
        // Shade only the top and bottom strips, keep the picture clear.
        const Positioned(
          top: 0, left: 0, right: 0, height: 110,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xB0000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
        const Positioned(
          bottom: 0, left: 0, right: 0, height: 200,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xD0000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
        Column(children: [
          SafeArea(
            child: Row(children: [
              IconButton(
                color: Colors.white,
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.pop(context),
              ),
              Expanded(
                child: Text(widget.title,
                    textDirection: TextDirection.rtl,
                    style: const TextStyle(color: Colors.white, fontSize: 20),
                    overflow: TextOverflow.ellipsis),
              ),
            ]),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Row(children: [
              Text(_fmt(_position), style: const TextStyle(color: Colors.white)),
              Expanded(
                child: ExcludeFocus(
                  // Seek with left/right instead of focusing the slider.
                  child: Slider(
                    value: pos.toDouble(),
                    max: total > 0 ? total.toDouble() : 1,
                    onChanged: total > 0
                        ? (v) => _player.seek(Duration(milliseconds: v.round()))
                        : null,
                  ),
                ),
              ),
              Text(_fmt(_duration), style: const TextStyle(color: Colors.white)),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: FocusTraversalGroup(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _btn(Icons.replay_10, 'אחורה 10 שניות', () => _seek(-10)),
                _btn(_playing ? Icons.pause : Icons.play_arrow, 'נגן / השהה', _togglePlay,
                    focus: _playFocus, big: true),
                _btn(Icons.forward_10, 'קדימה 10 שניות', () => _seek(10)),
                const SizedBox(width: 32),
                _labeled(Icons.audiotrack, 'שמע', _chooseAudio),
                _labeled(Icons.subtitles, 'כתוביות', _chooseSubtitle),
              ]),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _btn(IconData icon, String tip, VoidCallback onTap,
      {FocusNode? focus, bool big = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: IconButton.filledTonal(
        focusNode: focus,
        autofocus: big,
        tooltip: tip,
        iconSize: big ? 44 : 30,
        onPressed: () {
          onTap();
          _scheduleHide();
        },
        icon: Icon(icon),
      ),
    );
  }

  Widget _labeled(IconData icon, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: FilledButton.tonalIcon(
        onPressed: onTap,
        icon: Icon(icon),
        label: Text(label, textDirection: TextDirection.rtl),
      ),
    );
  }
}

class _Option<T> {
  const _Option(this.value, this.label, this.selected, {this.icon});
  final T value;
  final String label;
  final bool selected;
  final IconData? icon;
}
