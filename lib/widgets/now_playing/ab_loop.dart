import 'package:dskplay/extensions/l10n.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dskplay/main.dart' show audioHandler;
import 'package:dskplay/screens/ringtone_trim_page.dart'
    show WavePainter, decodeWaveform, waveMipStep, waveRate;
import 'package:dskplay/services/ringtone_service.dart'
    show editSongAudio, resolveAudioSource;
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

// Bucle A-B: el tramo [A, B] se corta a un wav y suena en un segundo
// reproductor con LoopMode.one (sin el hueco de un seek sobre mp3/webm). El
// reproductor principal queda en pausa mientras dura. Solo existe mientras la
// ventana esta abierta.
final abLoop = ValueNotifier<(Duration, Duration)?>(null);
AudioPlayer? _lp;
StreamSubscription<Duration>? _lpPosSub;
StreamSubscription<dynamic>? _itemSub, _mainSub;
final _abPos = ValueNotifier<Duration>(Duration.zero); // posicion absoluta
int _gen = 0, _n = 0;
bool _mainWasPlaying = false;

Future<void> startAbLoop(String src, Duration a, Duration b) async {
  final gen = ++_gen;
  final main = audioHandler.audioPlayer;
  if (abLoop.value == null) {
    _mainWasPlaying = main.playing;
    final id = audioHandler.mediaItem.value?.id;
    // Si cambia de cancion (notificacion), el bucle se quita solo.
    _itemSub = audioHandler.mediaItem.listen((m) {
      if (m?.id != id) stopAbLoop(resume: false);
    });
  }
  abLoop.value = (a, b);
  if (main.playing) await audioHandler.pause();
  // Si el principal suena por su cuenta (p. ej. desde la notificacion), el
  // bucle se aparta para no sonar los dos a la vez.
  _mainSub ??= main.playingStream.listen((p) {
    if (p && abLoop.value != null) stopAbLoop(resume: false);
  });
  final tmp = await getTemporaryDirectory();
  // Alterna dos ficheros: el nuevo nunca pisa el que esta sonando.
  final out = '${tmp.path}/ab_clip_${_n++ % 2}.wav';
  final session = await FFmpegKit.executeWithArguments([
    '-y', '-ss', '${a.inMilliseconds / 1000}',
    '-t', '${(b - a).inMilliseconds / 1000}',
    '-i', src, '-vn', '-c:a', 'pcm_s16le', '-f', 'wav', out,
  ]);
  if (gen != _gen) return; // llego otra orden mientras se cortaba
  if (!ReturnCode.isSuccess(await session.getReturnCode())) {
    await stopAbLoop();
    return;
  }
  final lp = _lp ??= AudioPlayer();
  _lpPosSub ??= lp
      .createPositionStream(
        minPeriod: const Duration(milliseconds: 30),
        maxPeriod: const Duration(milliseconds: 100),
      )
      .listen((p) => _abPos.value = (abLoop.value?.$1 ?? Duration.zero) + p);
  await lp.setFilePath(out);
  await lp.setLoopMode(LoopMode.one);
  if (gen != _gen) return;
  unawaited(lp.play());
}

/// Quita el bucle. Con [resume] el reproductor principal sigue desde donde
/// iba el bucle y suena si el bucle sonaba.
Future<void> stopAbLoop({bool resume = true}) async {
  _gen++;
  final cur = abLoop.value;
  final lp = _lp;
  final playing = lp?.playing ?? _mainWasPlaying;
  final pos = (cur?.$1 ?? Duration.zero) + (lp?.position ?? Duration.zero);
  _lp = null;
  abLoop.value = null;
  _itemSub?.cancel();
  _lpPosSub?.cancel();
  _mainSub?.cancel();
  _itemSub = _lpPosSub = _mainSub = null;
  await lp?.dispose();
  final tmp = await getTemporaryDirectory();
  for (var i = 0; i < 2; i++) {
    File('${tmp.path}/ab_clip_$i.wav').delete().ignore();
  }
  if (resume && cur != null) {
    await audioHandler.audioPlayer.seek(pos);
    if (playing) await audioHandler.play();
  }
}

/// Boton "A-B" de la fila inferior: abre la ventana con la onda.
Widget buildAbLoopButton(
  BuildContext context,
  ColorScheme colorScheme,
  double size,
  dynamic song,
) {
  return ValueListenableBuilder<(Duration, Duration)?>(
    valueListenable: abLoop,
    builder: (ctx, value, __) {
      final isActive = value != null;
      return IconButton(
        icon: Text(
          'A-B',
          style: TextStyle(
            fontSize: size * 0.5,
            fontWeight: FontWeight.bold,
            color: isActive ? colorScheme.primary : colorScheme.onSurfaceVariant,
          ),
        ),
        iconSize: size,
        tooltip: appL10n.uiAbLoop,
        style: IconButton.styleFrom(
          backgroundColor: isActive
              ? colorScheme.primary.withValues(alpha: 0.15)
              : Colors.transparent,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: () {
          // La ventana se levanta por encima de la barra inferior para que
          // esta siga a la vista; pulsar fuera (tambien en A-B) la cierra.
          final box = ctx.findRenderObject() as RenderBox;
          final top = box.localToGlobal(Offset.zero).dy;
          final inset = MediaQuery.sizeOf(ctx).height - top + 16;
          _openAbLoop(context, song, inset);
        },
      );
    },
  );
}

Future<void> _openAbLoop(BuildContext context, dynamic song, double inset) async {
  final nav = Navigator.of(context, rootNavigator: true);
  // mediaItemToMap descarta audioPath: sin el, un fichero local se intentaba
  // bajar de YouTube.
  final audioPath = audioHandler.mediaItem.value?.extras?['audioPath'];
  final full = {
    ...song as Map,
    if (audioPath != null) 'audioPath': audioPath,
  };
  final src = await resolveAudioSource(context, nav, full);
  if (!context.mounted) return;
  if (src.path == null) {
    showToast(context, appL10n.uiAbAudioFailed);
    return;
  }
  // Decodificar tarda unos segundos: spinner para que no parezca roto.
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    ),
  );
  final samples = await decodeWaveform(src.path!);
  nav.pop();
  if (!context.mounted) return;
  if (samples == null) {
    if (src.temp) File(src.path!).delete().ignore();
    showToast(context, appL10n.uiAbAnalyzeFailed);
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (_) => _AbLoopSheet(
      samples: samples,
      src: src.path!,
      song: full,
      outer: context,
      inset: inset,
    ),
  );
  // El fichero temporal hace falta mientras la ventana esta abierta.
  if (src.temp) File(src.path!).delete().ignore();
}

class _AbLoopSheet extends StatefulWidget {
  const _AbLoopSheet({
    required this.samples,
    required this.src,
    required this.song,
    required this.outer,
    required this.inset,
  });
  final Int16List samples;
  final String src;
  final dynamic song;
  final BuildContext outer;
  final double inset;

  @override
  State<_AbLoopSheet> createState() => _AbLoopSheetState();
}

class _AbLoopSheetState extends State<_AbLoopSheet> {
  static const _grabPx = 40.0;
  late final Int16List _mip;
  late final int _top;
  late final Duration _total;
  final _pos = ValueNotifier<Duration>(Duration.zero);
  StreamSubscription<Duration>? _sub;

  double _a = 0, _b = 1; // seleccion, 0..1
  double _vs = 0, _ve = 1; // ventana visible
  double _w = 1;
  // Gesto: 0 = arrastrar tirador, 1 = desplazar / zoom
  int _active = -1;
  double _baseVs = 0, _baseVe = 1, _baseFocalX = 0;

  bool get _looping => abLoop.value != null;

  @override
  void initState() {
    super.initState();
    final s = widget.samples;
    _mip = Int16List((s.length / waveMipStep).ceil());
    var top = 1;
    for (var i = 0; i < _mip.length; i++) {
      var m = 0;
      for (var j = i * waveMipStep;
          j < math.min((i + 1) * waveMipStep, s.length);
          j++) {
        m = math.max(m, s[j].abs());
      }
      _mip[i] = math.min(m, 32767);
      top = math.max(top, m);
    }
    _top = top;
    _total = Duration(milliseconds: s.length * 1000 ~/ waveRate);
    _sub = audioHandler.audioPlayer
        .createPositionStream(
          minPeriod: const Duration(milliseconds: 30),
          maxPeriod: const Duration(milliseconds: 100),
        )
        .listen((p) {
          if (!_looping) _pos.value = p;
        });
    final cur = abLoop.value;
    if (cur != null) {
      _a = _frac(cur.$1);
      _b = _frac(cur.$2);
      _pos.value = _abPos.value;
    }
    _abPos.addListener(_onAbPos);
    abLoop.addListener(_rebuild);
  }

  void _onAbPos() => _pos.value = _abPos.value;
  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _abPos.removeListener(_onAbPos);
    abLoop.removeListener(_rebuild);
    _sub?.cancel();
    _pos.dispose();
    super.dispose();
  }

  double _frac(Duration d) =>
      (d.inMilliseconds / math.max(1, _total.inMilliseconds)).clamp(0.0, 1.0);
  Duration _at(double f) =>
      Duration(milliseconds: (f * _total.inMilliseconds).round());
  double get _minGap => 500 / math.max(1, _total.inMilliseconds);
  double get _minLen => math.min(1.0, 2000 / math.max(1, _total.inMilliseconds));
  double _px(double f) => (f - _vs) / (_ve - _vs) * _w;

  String _fmt(Duration d) {
    final s = d.inMilliseconds / 1000;
    return '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';
  }

  void _setView(double vs, double ve) {
    final len = (ve - vs).clamp(_minLen, 1.0);
    final s = vs.clamp(0.0, 1.0 - len);
    _vs = s;
    _ve = s + len;
  }

  void _setA(double f) => _a = f.clamp(0.0, _b - _minGap);
  void _setB(double f) => _b = f.clamp(_a + _minGap, 1.0);

  void _onScaleStart(ScaleStartDetails d) {
    _baseVs = _vs;
    _baseVe = _ve;
    _baseFocalX = d.localFocalPoint.dx;
    final dx = d.localFocalPoint.dx;
    final da = (dx - _px(_a)).abs(), db = (dx - _px(_b)).abs();
    _active = d.pointerCount == 1 && math.min(da, db) <= _grabPx
        ? (da <= db ? 0 : 1)
        : -1;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    setState(() {
      final dx = d.localFocalPoint.dx;
      if (_active >= 0) {
        final f = _vs + dx / _w * (_ve - _vs);
        _active == 0 ? _setA(f) : _setB(f);
        return;
      }
      final baseLen = _baseVe - _baseVs;
      final len = (baseLen / d.scale).clamp(_minLen, 1.0);
      final focal = _baseVs + _baseFocalX / _w * baseLen;
      final vs = focal - dx / _w * len;
      _setView(vs, vs + len);
    });
  }

  /// Al soltar un tirador el bucle se rehace con el nuevo tramo y vuelve a A.
  void _onScaleEnd(ScaleEndDetails d) {
    if (_active >= 0) _applyLoop();
    _active = -1;
  }

  void _applyLoop() => startAbLoop(widget.src, _at(_a), _at(_b));

  void _seekTo(double dx) {
    final t = _at((_vs + dx / _w * (_ve - _vs)).clamp(0.0, 1.0));
    final cur = abLoop.value;
    if (cur == null) {
      audioHandler.audioPlayer.seek(t);
    } else if (t >= cur.$1 && t < cur.$2) {
      _lp?.seek(t - cur.$1);
    }
  }

  AudioPlayer get _player => _looping && _lp != null ? _lp! : audioHandler.audioPlayer;

  void _play() {
    if (_looping && _lp == null) return; // el tramo aun se esta cortando
    _player.play();
  }

  void _edit() {
    final song = widget.song, outer = widget.outer;
    final a = _at(_a), b = _at(_b);
    unawaited(_lp?.pause()); // el editor tiene su propio play: que no suenen dos
    Navigator.pop(context);
    if (outer.mounted) editSongAudio(outer, song, start: a, end: b);
  }

  void _markHere(bool isA) {
    final cur = abLoop.value;
    final f = _frac(
      cur != null ? _abPos.value : audioHandler.audioPlayer.position,
    );
    setState(() => isA ? _setA(f) : _setB(f));
    _applyLoop();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _looping;
    // Hoja transparente: el hueco de abajo deja ver (y pulsar) la barra.
    return Padding(
      padding: EdgeInsets.only(bottom: widget.inset),
      child: Material(
        color: Theme.of(context).bottomSheetTheme.modalBackgroundColor ??
            cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          bottom: false,
          child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    appL10n.uiAbLoop,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  if (active)
                    TextButton.icon(
                      icon: const Icon(Icons.clear, size: 18),
                      label: Text(appL10n.uiRemoveLoop),
                      onPressed: () => stopAbLoop(),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Stack(
                children: [
                  LayoutBuilder(
                    builder: (context, c) {
                      _w = c.maxWidth;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (d) => _seekTo(d.localPosition.dx),
                        onScaleStart: _onScaleStart,
                        onScaleUpdate: _onScaleUpdate,
                        onScaleEnd: _onScaleEnd,
                        child: SizedBox(
                          height: 140,
                          width: double.infinity,
                          child: CustomPaint(
                            painter: WavePainter(
                              samples: widget.samples,
                              mip: _mip,
                              top: _top,
                              a: _a,
                              b: _b,
                              vs: _vs,
                              ve: _ve,
                              pos: _pos,
                              total: _total,
                              on: cs.primary,
                              off: cs.onSurface.withValues(alpha: .25),
                              head: cs.tertiary,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Row(
                      children: [
                        IconButton(
                          iconSize: 20,
                          visualDensity: VisualDensity.compact,
                          tooltip: appL10n.uiEditSection,
                          icon: const Icon(Icons.content_cut),
                          onPressed: _edit,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'A ${_fmt(_at(_a))}  ·  B ${_fmt(_at(_b))}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  Text(
                    appL10n.uiPinchToZoom,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  spacing: 6,
                  children: [
                    StreamBuilder<bool>(
                      stream: _player.playingStream,
                      initialData: _player.playing,
                      builder: (_, s) => IconButton.filledTonal(
                        icon: Icon(s.data! ? Icons.pause : Icons.play_arrow),
                        onPressed: () => s.data! ? _player.pause() : _play(),
                      ),
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(appL10n.uiAHere),
                      onPressed: () => _markHere(true),
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(appL10n.uiBHere),
                      onPressed: () => _markHere(false),
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(appL10n.uiAll),
                      onPressed: () => setState(() => _setView(0, 1)),
                    ),
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(appL10n.uiSection),
                      onPressed: () => setState(() {
                        final m = math.max((_b - _a) * .15, _minLen * .1);
                        _setView(_a - m, _b + m);
                      }),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
