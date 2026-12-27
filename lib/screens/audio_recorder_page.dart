import 'package:dskplay/extensions/l10n.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dskplay/main.dart' show audioHandler, logger;
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

enum _Phase { idle, countdown, recording, review }

/// Grabadora del editor: cuenta atras opcional con pitidos, visualizador en
/// vivo, y al parar se puede escuchar, repetir, cancelar o aceptar. Devuelve la
/// ruta de un wav temporal (el que llama lo borra) o null si se cancela.
class AudioRecorderPage extends StatefulWidget {
  const AudioRecorderPage({super.key});

  @override
  State<AudioRecorderPage> createState() => _AudioRecorderPageState();
}

class _AudioRecorderPageState extends State<AudioRecorderPage>
    with SingleTickerProviderStateMixin {
  static const _bars = 64;

  final _rec = AudioRecorder();
  final _player = AudioPlayer(); // revision de la toma
  final _beeper = AudioPlayer(); // pitidos de la cuenta atras
  final _all = <double>[]; // nivel (0..1) cada ~60 ms de toda la toma
  final _level = ValueNotifier<double>(0);
  final _watch = Stopwatch();
  Timer? _ticker;
  StreamSubscription<Amplitude>? _ampSub;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

  _Phase _phase = _Phase.idle;
  bool _useCountdown = true;
  bool _useBeeps = true;
  int _count = 3;
  bool _abortCountdown = false;
  String? _path;
  Duration _elapsed = Duration.zero;
  bool _accepted = false;

  @override
  void initState() {
    super.initState();
    // Que la musica de fondo no se cuele en la grabacion.
    unawaited(audioHandler.pause());
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ampSub?.cancel();
    _rec.dispose();
    _player.dispose();
    _beeper.dispose();
    _pulse.dispose();
    _level.dispose();
    if (!_accepted) _deleteTake();
    super.dispose();
  }

  void _deleteTake() {
    final p = _path;
    if (p == null) return;
    try {
      File(p).deleteSync();
    } catch (_) {}
  }

  // ---- pitidos ---------------------------------------------------------------

  /// wav mono 16 bit con un tono senoidal; se cachea por frecuencia/duracion.
  Future<String> _beepFile(int hz, int ms) async {
    final tmp = await getTemporaryDirectory();
    final f = File('${tmp.path}/beep_${hz}_$ms.wav');
    if (await f.exists()) return f.path;
    const rate = 44100;
    final n = rate * ms ~/ 1000;
    final data = ByteData(44 + n * 2);
    void str(int o, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(o + i, s.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    data.setUint32(4, 36 + n * 2, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little); // PCM
    data.setUint16(22, 1, Endian.little); // mono
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    str(36, 'data');
    data.setUint32(40, n * 2, Endian.little);
    final fade = rate ~/ 100; // 10 ms de entrada y salida: sin "clic"
    for (var i = 0; i < n; i++) {
      final env = math.min(1.0, math.min(i, n - 1 - i) / fade);
      final v = math.sin(2 * math.pi * hz * i / rate) * 0.5 * env;
      data.setInt16(44 + i * 2, (v * 32767).round(), Endian.little);
    }
    await f.writeAsBytes(data.buffer.asUint8List(), flush: true);
    return f.path;
  }

  Future<void> _beep(int hz, int ms) async {
    try {
      await _beeper.setFilePath(await _beepFile(hz, ms));
      unawaited(_beeper.play());
    } catch (e) {
      logger.log('beep failed', error: e);
    }
  }

  // ---- grabar ----------------------------------------------------------------

  Future<void> _start() async {
    if (!await _rec.hasPermission()) {
      if (mounted) showToast(context, appL10n.uiMicPermissionMissing);
      return;
    }
    if (_useCountdown) {
      setState(() {
        _phase = _Phase.countdown;
        _abortCountdown = false;
      });
      for (var n = 3; n >= 1; n--) {
        if (_abortCountdown || !mounted) return;
        setState(() => _count = n);
        if (_useBeeps) unawaited(_beep(880, 120));
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (_abortCountdown || !mounted) return;
      if (_useBeeps) {
        // Agudo y mas largo = ya. Se espera a que acabe para no grabarlo.
        await _beep(1320, 250);
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      if (_abortCountdown || !mounted) return;
    }
    await _record();
  }

  Future<void> _record() async {
    final tmp = await getTemporaryDirectory();
    final path =
        '${tmp.path}/ringtone_rec_${DateTime.now().millisecondsSinceEpoch}.wav';
    try {
      // Sin procesado (AGC, cancelacion de eco, supresion de ruido): es la
      // señal tal cual, y WAV PCM 16 bit a 44,1 kHz, sin perdida.
      await _rec.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 44100,
          numChannels: 1,
          autoGain: false,
          echoCancel: false,
          noiseSuppress: false,
        ),
        path: path,
      );
    } catch (e, st) {
      logger.log('record start failed', error: e, stackTrace: st);
      if (mounted) {
        showToast(context, appL10n.uiRecordStartFailed);
        setState(() => _phase = _Phase.idle);
      }
      return;
    }
    _path = path;
    _all.clear();
    _watch
      ..reset()
      ..start();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (mounted) setState(() => _elapsed = _watch.elapsed);
    });
    _ampSub = _rec.onAmplitudeChanged(const Duration(milliseconds: 60)).listen((
      a,
    ) {
      // dB (-160..0) -> 0..1 con suelo en -60 dB.
      final v = ((a.current + 60) / 60).clamp(0.0, 1.0);
      _level.value = v;
      _all.add(v);
      if (mounted) setState(() {});
    });
    if (mounted) setState(() => _phase = _Phase.recording);
  }

  Future<void> _stop() async {
    _watch.stop();
    _ticker?.cancel();
    await _ampSub?.cancel();
    final p = await _rec.stop();
    _level.value = 0;
    if (!mounted) return;
    if (p == null) {
      setState(() => _phase = _Phase.idle);
      return;
    }
    _path = p;
    try {
      await _player.setFilePath(p);
    } catch (e) {
      logger.log('review load failed', error: e);
    }
    if (mounted) setState(() => _phase = _Phase.review);
  }

  // ---- confirmaciones --------------------------------------------------------

  Future<bool> _confirm(String msg, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(msg),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(appL10n.back),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ok),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _repeat() async {
    if (!await _confirm(
      appL10n.uiDiscardAndRerecord,
      appL10n.uiRetake,
    )) {
      return;
    }
    await _player.stop();
    _deleteTake();
    _path = null;
    _all.clear();
    if (mounted) {
      setState(() {
        _elapsed = Duration.zero;
        _phase = _Phase.idle;
      });
    }
  }

  /// Salir (boton o atras). Si hay algo grabado, avisa de que se pierde.
  Future<void> _cancel() async {
    if (_phase == _Phase.countdown) {
      _abortCountdown = true;
      setState(() => _phase = _Phase.idle);
      return;
    }
    if (_phase == _Phase.recording || _phase == _Phase.review) {
      if (!await _confirm(
        appL10n.uiLeaveLosesRecording,
        appL10n.uiExit,
      )) {
        return;
      }
      if (_phase == _Phase.recording) {
        _ticker?.cancel();
        await _ampSub?.cancel();
        await _rec.stop();
      }
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _accept() async {
    await _player.stop();
    _accepted = true;
    if (mounted) Navigator.pop(context, _path);
  }

  // ---- UI --------------------------------------------------------------------

  String _fmt(Duration d) {
    final s = d.inMilliseconds / 1000;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';
  }

  List<double> _resample(int n) {
    if (_all.isEmpty) return const [];
    if (_all.length <= n) return _all;
    final per = _all.length / n;
    return [
      for (var i = 0; i < n; i++)
        _all
            .sublist((i * per).floor(), math.min(_all.length, ((i + 1) * per).ceil()))
            .reduce(math.max),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final recording = _phase == _Phase.recording;
    final review = _phase == _Phase.review;
    // En vivo: las ultimas _bars lecturas. En revision: toda la toma comprimida.
    final values = review
        ? _resample(_bars)
        : (_all.length > _bars ? _all.sublist(_all.length - _bars) : _all);

    return PopScope(
      canPop: _phase == _Phase.idle,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(appL10n.uiRecordAudio),
          leading: BackButton(onPressed: _cancel),
        ),
        body: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          height: 200,
                          width: double.infinity,
                          child: review
                              ? StreamBuilder<Duration>(
                                  stream: _player.positionStream,
                                  builder: (_, snap) {
                                    final total =
                                        _player.duration ?? _elapsed;
                                    final p = total.inMilliseconds == 0
                                        ? 0.0
                                        : ((snap.data ?? Duration.zero)
                                                  .inMilliseconds /
                                              total.inMilliseconds)
                                              .clamp(0.0, 1.0);
                                    return CustomPaint(
                                      painter: _LevelPainter(
                                        values,
                                        _bars,
                                        cs.primary,
                                        cs.tertiary,
                                        progress: p,
                                      ),
                                    );
                                  },
                                )
                              : CustomPaint(
                                  painter: _LevelPainter(
                                    values,
                                    _bars,
                                    cs.error,
                                    cs.tertiary,
                                  ),
                                ),
                        ),
                        if (_phase == _Phase.countdown)
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            transitionBuilder: (c, a) =>
                                ScaleTransition(scale: a, child: c),
                            child: Text(
                              '$_count',
                              key: ValueKey(_count),
                              style: TextStyle(
                                fontSize: 120,
                                fontWeight: FontWeight.w800,
                                color: cs.primary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Text(
                  _fmt(_elapsed),
                  style: Theme.of(context).textTheme.displaySmall?.copyWith(
                    color: recording ? cs.error : null,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 16),
                if (_phase == _Phase.idle) ...[
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(appL10n.uiCountdown),
                    value: _useCountdown,
                    onChanged: (v) => setState(() => _useCountdown = v),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(appL10n.uiBeeps),
                    value: _useBeeps && _useCountdown,
                    onChanged: _useCountdown
                        ? (v) => setState(() => _useBeeps = v)
                        : null,
                  ),
                  const SizedBox(height: 16),
                  _recButton(cs, onTap: _start, icon: Icons.mic),
                ] else if (_phase == _Phase.countdown) ...[
                  Text(appL10n.uiGetReady),
                  const SizedBox(height: 16),
                  _recButton(cs, onTap: _cancel, icon: Icons.close, stop: true),
                ] else if (recording) ...[
                  _recButton(cs, onTap: _stop, icon: Icons.stop, stop: true),
                ] else ...[
                  StreamBuilder<bool>(
                    stream: _player.playingStream,
                    builder: (_, snap) => FilledButton.tonalIcon(
                      onPressed: () async {
                        if (snap.data == true) {
                          await _player.pause();
                        } else {
                          if (_player.processingState ==
                              ProcessingState.completed) {
                            await _player.seek(Duration.zero);
                          }
                          unawaited(_player.play());
                        }
                      },
                      icon: Icon(
                        snap.data == true ? Icons.stop : Icons.play_arrow,
                      ),
                      label: Text(snap.data == true ? appL10n.uiStop : appL10n.uiListen),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _repeat,
                        icon: const Icon(Icons.replay),
                        label: Text(appL10n.uiRetake),
                      ),
                      TextButton(
                        onPressed: _cancel,
                        child: Text(appL10n.cancel),
                      ),
                      FilledButton.icon(
                        onPressed: _accept,
                        icon: const Icon(Icons.check),
                        label: Text(appL10n.uiAccept),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Boton grande: circulo rojo con anillo que late (mas fuerte con el nivel).
  Widget _recButton(
    ColorScheme cs, {
    required VoidCallback onTap,
    required IconData icon,
    bool stop = false,
  }) => SizedBox(
    width: 140,
    height: 140,
    child: GestureDetector(
      onTap: onTap,
      child: AnimatedBuilder(
        animation: Listenable.merge([_pulse, _level]),
        builder: (_, __) {
          final ring = 78 + 22 * _pulse.value + 40 * _level.value;
          return Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: ring,
                height: ring,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.error.withValues(alpha: .18),
                ),
              ),
              Container(
                width: 78,
                height: 78,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.error,
                  boxShadow: [
                    BoxShadow(
                      color: cs.error.withValues(alpha: .5),
                      blurRadius: 18,
                    ),
                  ],
                ),
                child: Icon(icon, color: cs.onError, size: 36),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Barras redondeadas centradas en vertical, la mas nueva a la derecha. Con
/// [progress] (revision) lo ya reproducido va a color y el resto atenuado.
class _LevelPainter extends CustomPainter {
  _LevelPainter(
    this.values,
    this.count,
    this.c1,
    this.c2, {
    this.progress,
  });

  final List<double> values;
  final int count;
  final Color c1, c2;
  final double? progress;

  @override
  void paint(Canvas canvas, Size size) {
    final slot = size.width / count;
    final paint = Paint();
    final mid = size.height / 2;
    // En vivo se alinean a la derecha; en revision ocupan todo el ancho.
    final offset = progress == null ? count - values.length : 0;
    for (var i = 0; i < count; i++) {
      final idx = i - offset;
      final v = idx >= 0 && idx < values.length ? values[idx] : 0.0;
      final h = math.max(4.0, v * size.height * .95);
      var color = Color.lerp(c1, c2, v)!;
      if (progress != null) {
        color = color.withValues(alpha: i / count <= progress! ? 1 : .3);
      } else {
        color = color.withValues(alpha: .35 + .65 * (i / count));
      }
      paint.color = color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(i * slot + slot / 2, mid),
            width: slot * .6,
            height: h,
          ),
          Radius.circular(slot * .3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) => true; // las lecturas cambian cada frame
}
