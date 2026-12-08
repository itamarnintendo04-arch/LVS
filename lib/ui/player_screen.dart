import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

class SubtitleOption {
  SubtitleOption(this.label, this.load);
  final String label;

  /// Returns the SRT text (extracted by LVS).
  final Future<String> Function() load;
}

/// Full-screen player that works with touch and with a TV remote (D-pad):
/// center = play/pause, left/right = seek 10s, up/down = show controls.
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.title,
    required this.videoUri,
    this.subtitles = const [],
  });

  final String title;
  final Uri videoUri;
  final List<SubtitleOption> subtitles;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final VideoPlayerController _c;
  String? _error;
  bool _controls = true;
  Timer? _hideTimer;
  int _subtitle = -1;
  final _rootFocus = FocusNode();
  final _playFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _c = widget.videoUri.isScheme('file')
        ? VideoPlayerController.file(File(widget.videoUri.toFilePath()))
        : VideoPlayerController.networkUrl(widget.videoUri);
    _c.addListener(_onTick);
    _c.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
      _c.play();
      _scheduleHide();
      // Pick a default subtitle? Keep off unless the user chooses one.
    }).catchError((Object e) {
      if (mounted) setState(() => _error = '$e');
    });
  }

  void _onTick() {
    if (!mounted) return;
    if (_c.value.hasError && _error == null) {
      setState(() => _error = _c.value.errorDescription);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _c.removeListener(_onTick);
    _c.dispose();
    _rootFocus.dispose();
    _playFocus.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _c.value.isPlaying) {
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
    _c.value.isPlaying ? _c.pause() : _c.play();
    _showControls();
  }

  void _seek(int seconds) {
    final target = _c.value.position + Duration(seconds: seconds);
    _c.seekTo(target < Duration.zero ? Duration.zero : target);
    _showControls();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (_controls) return KeyEventResult.ignored; // buttons handle keys
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlay();
    } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      _seek(-10); // left is "back" even in RTL UI: matches the timeline
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      _seek(10);
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.arrowDown) {
      _showControls();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _chooseAudio() async {
    _hideTimer?.cancel();
    if (!_c.isAudioTrackSupportAvailable()) {
      _snack('בחירת רצועת אודיו לא נתמכת במכשיר זה');
      return;
    }
    final tracks = await _c.getAudioTracks();
    if (!mounted) return;
    if (tracks.isEmpty) {
      _snack('לא נמצאו רצועות אודיו');
      return;
    }
    final id = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('רצועת אודיו'),
        children: [
          for (final (i, t) in tracks.indexed)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, t.id),
              child: Row(children: [
                Icon(t.isSelected ? Icons.radio_button_checked : Icons.radio_button_off),
                const SizedBox(width: 12),
                Expanded(
                  child: Text([
                    t.label ?? 'רצועה ${i + 1}',
                    if (t.language != null) t.language!,
                    if (t.codec != null) t.codec!,
                    if (t.channelCount != null) '${t.channelCount}ch',
                  ].join(' · ')),
                ),
              ]),
            ),
        ],
      ),
    );
    if (id != null) await _c.selectAudioTrack(id);
    _showControls();
  }

  Future<void> _chooseSubtitle() async {
    _hideTimer?.cancel();
    final idx = await showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('כתוביות'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, -1),
            child: Row(children: [
              Icon(_subtitle == -1 ? Icons.radio_button_checked : Icons.radio_button_off),
              const SizedBox(width: 12),
              const Text('ללא'),
            ]),
          ),
          for (final (i, s) in widget.subtitles.indexed)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, i),
              child: Row(children: [
                Icon(_subtitle == i ? Icons.radio_button_checked : Icons.radio_button_off),
                const SizedBox(width: 12),
                Expanded(child: Text(s.label)),
              ]),
            ),
        ],
      ),
    );
    if (idx == null) return _showControls();
    setState(() => _subtitle = idx);
    if (idx < 0) {
      await _c.setClosedCaptionFile(null);
    } else {
      try {
        final text = await widget.subtitles[idx].load();
        await _c.setClosedCaptionFile(Future.value(SubRipCaptionFile(text)));
      } catch (e) {
        _snack('טעינת הכתוביות נכשלה: $e');
      }
    }
    _showControls();
  }

  void _snack(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  String _fmt(Duration d) {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final v = _c.value;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        focusNode: _rootFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _controls ? setState(() => _controls = false) : _showControls(),
          child: Stack(fit: StackFit.expand, children: [
            Center(
              child: _error != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('לא ניתן לנגן את הקובץ:\n$_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white)),
                    )
                  : v.isInitialized
                      ? AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_c))
                      : const CircularProgressIndicator(),
            ),
            // Subtitles
            Positioned(
              left: 24,
              right: 24,
              bottom: _controls ? 120 : 40,
              child: ClosedCaption(
                text: v.caption.text,
                textStyle: const TextStyle(fontSize: 26, color: Colors.white),
              ),
            ),
            if (_controls) _buildControls(v),
          ]),
        ),
      ),
    );
  }

  Widget _buildControls(VideoPlayerValue v) {
    return Directionality(
      // Media timelines run left-to-right even in Hebrew UIs.
      textDirection: TextDirection.ltr,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xAA000000), Colors.transparent, Colors.transparent, Color(0xCC000000)],
          ),
        ),
        child: Column(children: [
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
          if (v.isInitialized)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(children: [
                Text(_fmt(v.position), style: const TextStyle(color: Colors.white)),
                const SizedBox(width: 12),
                Expanded(
                  child: VideoProgressIndicator(_c,
                      allowScrubbing: true,
                      padding: const EdgeInsets.symmetric(vertical: 12)),
                ),
                const SizedBox(width: 12),
                Text(_fmt(v.duration), style: const TextStyle(color: Colors.white)),
              ]),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: FocusTraversalGroup(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _btn(Icons.replay_10, 'אחורה 10 שניות', () => _seek(-10)),
                _btn(v.isPlaying ? Icons.pause : Icons.play_arrow, 'נגן/השהה', _togglePlay,
                    focus: _playFocus, big: true),
                _btn(Icons.forward_10, 'קדימה 10 שניות', () => _seek(10)),
                const SizedBox(width: 32),
                _btn(Icons.audiotrack, 'רצועת אודיו', _chooseAudio),
                if (widget.subtitles.isNotEmpty)
                  _btn(Icons.subtitles, 'כתוביות', _chooseSubtitle),
              ]),
            ),
          ),
        ]),
      ),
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
}
