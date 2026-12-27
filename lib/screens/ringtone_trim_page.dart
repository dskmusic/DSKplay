import 'package:dskplay/extensions/l10n.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dskplay/main.dart' show audioHandler, logger;
import 'package:dskplay/screens/audio_recorder_page.dart';
import 'package:dskplay/services/io_service.dart'
    show recordingsDirPath, sanitizeFileName;
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:file_picker/file_picker.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

const waveRate = 4000; // Hz del PCM auxiliar: sobra para dibujar la onda.
const waveMipStep = 64; // muestras por valor del nivel "lejos" de la onda.
const _minSel = Duration(milliseconds: 500);
const _minView = Duration(seconds: 2);

/// Ultima carpeta elegida en "Guardar como" (solo durante la sesion).
String? _lastSaveDir;

/// Decodifica [path] a PCM mono de baja frecuencia. Null si ffmpeg falla.
Future<Int16List?> decodeWaveform(String path) async {
  final tmp = await getTemporaryDirectory();
  final raw = File('${tmp.path}/ringtone_wave.raw');
  try {
    final session = await FFmpegKit.executeWithArguments([
      '-y', '-i', path, '-vn', '-ac', '1', '-ar', '$waveRate', '-f', 's16le',
      raw.path,
    ]);
    if (!ReturnCode.isSuccess(await session.getReturnCode())) return null;
    final bytes = await raw.readAsBytes();
    if (bytes.length < 2) return null;
    // Copia: asInt16List exige alineacion y el buffer puede tener offset.
    return Int16List.view(Uint8List.fromList(bytes).buffer, 0, bytes.length ~/ 2);
  } catch (e, st) {
    logger.log('ringtone decode failed', error: e, stackTrace: st);
    return null;
  } finally {
    if (await raw.exists()) await raw.delete();
  }
}

/// Todo lo que el editor puede hacerle al audio. [start]..[end] es la
/// seleccion; [removeInside] la quita en vez de conservarla.
class EditSpec {
  EditSpec({
    required this.start,
    required this.end,
    required this.total,
    this.removeInside = false,
    this.speed = 1,
    this.gainDb = 0,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.reverse = false,
    this.echo = false,
    this.pitch = 0,
    this.bass = 0,
    this.treble = 0,
    this.voiceRemove = false,
    this.normalize = false,
    this.phone = false,
    this.mod,
    this.echoMs = 250,
    this.echoDecay = 0.4,
    this.reverb = false,
    this.reverbAmt = 0.4,
    this.voice,
    this.voiceAmt = 0.5,
    this.crush = false,
    this.crushBits = 8,
    this.denoise = false,
    this.denoiseDb = 12,
    this.compress = false,
    this.compAmt = 0.5,
    this.distort = false,
    this.distortAmt = 0.5,
    this.wide = false,
    this.wideAmt = 0.5,
    this.name,
    this.format = 'mp3',
  });

  final Duration start, end, total;
  final bool removeInside, reverse, echo, voiceRemove, normalize, phone;
  final bool reverb, crush, denoise, compress, distort, wide;
  final double denoiseDb, compAmt, distortAmt, wideAmt;
  final double speed, gainDb, fadeIn, fadeOut; // fundidos en segundos
  final double pitch, bass, treble; // semitonos, dB, dB
  final String? mod; // chorus | flanger | phaser | tremolo
  final double echoMs, echoDecay; // eco: retardo e intensidad
  final double reverbAmt; // 0..1
  final String? voice; // ardilla | grave | robot | alien
  final double voiceAmt; // 0..1: cuanto de "extremo" es la voz
  final double crushBits; // lo-fi: bits de resolucion
  String? name; // solo "Guardar como"
  String format; // mp3 | m4a | wav
  String? dir; // carpeta de destino; null = Grabaciones

  /// Pone nombre y formato de salida ("Guardar como") y se devuelve a si misma.
  EditSpec withSave(String name, String format, String? dir) {
    this.name = name;
    this.format = format;
    this.dir = dir;
    return this;
  }

  bool get isWhole => start == Duration.zero && end == total;
  bool get hasEffects =>
      speed != 1 ||
      gainDb != 0 ||
      fadeIn > 0 ||
      fadeOut > 0 ||
      reverse ||
      echo ||
      pitch != 0 ||
      bass != 0 ||
      treble != 0 ||
      voiceRemove ||
      normalize ||
      phone ||
      mod != null ||
      reverb ||
      voice != null ||
      crush ||
      denoise ||
      compress ||
      distort ||
      wide;

  /// Sin cambios: el audio original ya vale tal cual.
  bool get isIdentity => isWhole && !removeInside && !hasEffects;

  /// Duracion del resultado, en segundos.
  double get outSeconds {
    final sel = (end - start).inMilliseconds / 1000;
    final tot = total.inMilliseconds / 1000;
    return (removeInside ? tot - sel : sel) / speed;
  }
}

/// Aplica [s] a [src] y lo escribe en [out] (el formato lo da [EditSpec.format]).
/// Un solo filter_complex: recorte/quitar -> invertir -> velocidad -> volumen
/// -> eco -> fundidos. Devuelve false si ffmpeg falla.
Future<bool> renderAudio(String src, EditSpec s, String out) async {
  String sec(Duration d) => (d.inMilliseconds / 1000).toStringAsFixed(3);
  final a = sec(s.start), b = sec(s.end);
  const reset = 'asetpts=PTS-STARTPTS';

  final g = StringBuffer();
  if (!s.removeInside) {
    g.write('[0:a]atrim=start=$a:end=$b,$reset[s];');
  } else {
    final before = s.start > Duration.zero, after = s.end < s.total;
    if (before && after) {
      g.write(
        '[0:a]asplit=2[x][y];'
        '[x]atrim=end=$a,$reset[p1];'
        '[y]atrim=start=$b,$reset[p2];'
        '[p1][p2]concat=n=2:v=0:a=1[s];',
      );
    } else if (before) {
      g.write('[0:a]atrim=end=$a,$reset[s];');
    } else if (after) {
      g.write('[0:a]atrim=start=$b,$reset[s];');
    } else {
      return false; // quitarlo todo no deja nada
    }
  }

  final dur = s.outSeconds;
  final fi = math.min(s.fadeIn, dur / 2), fo = math.min(s.fadeOut, dur / 2);
  // Tono (semitonos) sin cambiar la duracion: se remuestrea para subirlo y
  // atempo lo compensa. aresample=44100 antes porque asetrate depende de la
  // frecuencia de la fuente (un opus de YouTube va a 48000).
  String pitchChain(double st) {
    final pf = math.pow(2, st / 12).toDouble();
    return 'aresample=44100,asetrate=${(44100 * pf).round()},aresample=44100,'
        'atempo=${(1 / pf).toStringAsFixed(5)}';
  }

  final va = s.voiceAmt;
  final rd = 0.2 + 0.5 * s.reverbAmt; // decaimiento de la reverb
  final fx = <String>[
    if (s.reverse) 'areverse',
    if (s.voiceRemove) 'pan=stereo|c0=c0-c1|c1=c1-c0', // quita lo centrado
    if (s.pitch != 0) pitchChain(s.pitch),
    // Voces: tono (con duracion constante) mas algun color.
    ...switch (s.voice) {
      'ardilla' => <String>[pitchChain(3 + 9 * va)],
      'grave' => <String>[pitchChain(-(2 + 8 * va))],
      'robot' => <String>[
        'aecho=0.8:0.9:8:${(0.4 + 0.4 * va).toStringAsFixed(2)}',
        'tremolo=f=30:d=${(0.4 + 0.6 * va).toStringAsFixed(2)}',
      ],
      'alien' => <String>[
        pitchChain(2 + 4 * va),
        'vibrato=f=8:d=${(0.3 + 0.7 * va).toStringAsFixed(2)}',
      ],
      'nino' => <String>[pitchChain(3 + 5 * va)],
      'monstruo' => <String>[
        pitchChain(-(5 + 7 * va)),
        'aecho=0.8:0.9:30:${(0.3 + 0.3 * va).toStringAsFixed(2)}',
      ],
      'demonio' => <String>[
        pitchChain(-(3 + 5 * va)),
        'tremolo=f=8:d=${(0.3 + 0.5 * va).toStringAsFixed(2)}',
        'aecho=0.8:0.88:45:0.4',
      ],
      'megafono' => <String>[
        'highpass=f=450,lowpass=f=3200',
        'acrusher=bits=${(12 - 5 * va).round()}:mode=log:aa=1',
        'volume=${(3 + 6 * va).toStringAsFixed(1)}dB',
      ],
      'agua' => <String>[
        'lowpass=f=${(1200 - 800 * va).round()}',
        'vibrato=f=4:d=${(0.3 + 0.5 * va).toStringAsFixed(2)}',
      ],
      'fantasma' => <String>[
        pitchChain(-(1 + 2 * va)),
        'tremolo=f=3:d=${(0.3 + 0.4 * va).toStringAsFixed(2)}',
        'aecho=0.8:0.9:60|140|280:0.5|0.4|0.3',
      ],
      _ => <String>[],
    },
    if (s.denoise) 'afftdn=nr=${s.denoiseDb.round()}:nf=-30',
    if (s.wide) 'extrastereo=m=${(1 + 2 * s.wideAmt).toStringAsFixed(2)}',
    if (s.speed != 1) 'atempo=${s.speed.toStringAsFixed(3)}',
    if (s.bass != 0) 'bass=g=${s.bass.toStringAsFixed(1)}',
    if (s.treble != 0) 'treble=g=${s.treble.toStringAsFixed(1)}',
    if (s.phone) 'highpass=f=300,lowpass=f=3400',
    switch (s.mod) {
      'chorus' => 'chorus=0.5:0.9:50|60|40:0.4|0.32|0.3:0.25|0.4|0.3:2|2.3|1.3',
      'flanger' => 'flanger',
      'phaser' => 'aphaser',
      'tremolo' => 'tremolo=f=6:d=0.6',
      'vibrato' => 'vibrato=f=6:d=0.5',
      _ => '',
    },
    if (s.echo)
      'aecho=0.8:0.88:${s.echoMs.round()}:${s.echoDecay.toStringAsFixed(2)}',
    if (s.reverb)
      'aecho=0.8:0.88:40|90|160|300:${rd.toStringAsFixed(2)}|'
          '${(rd * .8).toStringAsFixed(2)}|${(rd * .6).toStringAsFixed(2)}|'
          '${(rd * .4).toStringAsFixed(2)}',
    if (s.crush) 'acrusher=bits=${s.crushBits.round()}:mode=log:aa=1',
    if (s.compress)
      'acompressor=threshold=0.1:ratio=${(2 + 8 * s.compAmt).toStringAsFixed(1)}'
          ':attack=20:release=250:makeup=${(1 + 2 * s.compAmt).toStringAsFixed(1)}',
    if (s.distort)
      'volume=${(6 + 18 * s.distortAmt).toStringAsFixed(1)}dB,asoftclip=type=tanh',
    if (s.normalize) 'dynaudnorm',
    if (s.gainDb != 0) 'volume=${s.gainDb.toStringAsFixed(1)}dB',
    if (fi > 0) 'afade=t=in:st=0:d=${fi.toStringAsFixed(2)}',
    if (fo > 0)
      'afade=t=out:st=${(dur - fo).toStringAsFixed(2)}:d=${fo.toStringAsFixed(2)}',
  ];
  final chain = fx.where((e) => e.isNotEmpty).join(',');
  g.write('[s]${chain.isEmpty ? 'anull' : chain}[o]');

  final codec = switch (s.format) {
    'm4a' => ['-c:a', 'aac', '-b:a', '192k'],
    'wav' => ['-c:a', 'pcm_s16le'],
    _ => ['-c:a', 'libmp3lame', '-b:a', '192k'],
  };
  final session = await FFmpegKit.executeWithArguments([
    '-y', '-i', src, '-filter_complex', g.toString(), '-map', '[o]', '-vn',
    ...codec, out,
  ]);
  final ok = ReturnCode.isSuccess(await session.getReturnCode());
  if (!ok) {
    final log = await session.getOutput() ?? '';
    logger.log(
      'renderAudio failed: ${log.length > 400 ? log.substring(log.length - 400) : log}',
    );
  }
  return ok;
}

/// Editor de audio: onda con zoom (pellizco), tiradores, tiempos manuales,
/// preescucha y efectos. Sirve para "Establecer como tono" ([forRingtone]) y
/// para "Editar audio" (guardar como). Devuelve `(ruta, EditSpec)` o null si se
/// cancela; la ruta es la fuente sobre la que aplicar [renderAudio] (el
/// original o una copia de trabajo temporal que borra quien llama).
class RingtoneTrimPage extends StatefulWidget {
  const RingtoneTrimPage({
    required this.path,
    required this.title,
    this.forRingtone = true,
    this.sourceIsUnsaved = false,
    this.initialStart,
    this.initialEnd,
    super.key,
  });

  final String path;
  final String title;
  final bool forRingtone;
  /// El audio de partida es una grabacion que no existe en ningun otro sitio.
  final bool sourceIsUnsaved;
  /// Seleccion inicial (p. ej. el tramo del bucle A-B).
  final Duration? initialStart, initialEnd;

  @override
  State<RingtoneTrimPage> createState() => _RingtoneTrimPageState();
}

class _RingtoneTrimPageState extends State<RingtoneTrimPage> {
  // El LoudnessEnhancer permite subir volumen (+dB) en vivo; setVolume solo baja.
  final _enhancer = AndroidLoudnessEnhancer();
  // Ecualizador: graves = primera banda, agudos = ultima (aprox. a los
  // filtros bass/treble del render, que son shelf y no suenan identicos).
  final _eq = AndroidEqualizer();
  late final _player = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_enhancer, _eq]),
  );
  StreamSubscription<Duration>? _posSub;
  final _pos = ValueNotifier<Duration>(Duration.zero);
  final _startCtl = TextEditingController();
  final _endCtl = TextEditingController();

  Int16List? _samples;
  Int16List? _mip; // maximos de waveMipStep muestras
  int _top = 1;
  Duration _total = Duration.zero;
  bool _failed = false;

  double _a = 0, _b = 1; // seleccion, 0..1 (por defecto todo)
  double _vs = 0, _ve = 1; // ventana visible, 0..1
  bool _autoZoom = false;
  bool _loop = true;

  // Edicion
  bool _removeInside = false; // false: conservar seleccion; true: quitarla
  double _speed = 1, _gainDb = 0, _fadeIn = 0, _fadeOut = 0;
  bool _reverse = false, _echo = false;
  double _pitch = 0, _bass = 0, _treble = 0; // semitonos, dB, dB
  bool _voiceRemove = false, _normalize = false, _phone = false;
  String? _mod; // chorus | flanger | phaser | tremolo
  double _echoMs = 250, _echoDecay = .4, _reverbAmt = .4;
  bool _reverb = false, _crush = false;
  double _crushBits = 8;
  String? _voice; // ardilla | grave | robot | alien
  double _voiceAmt = .5;
  bool _denoise = false, _compress = false, _distort = false, _wide = false;
  double _denoiseDb = 12, _compAmt = .5, _distortAmt = .5, _wideAmt = .5;

  void _resetFx() {
    _denoise = false;
    _compress = false;
    _distort = false;
    _wide = false;
    _denoiseDb = 12;
    _compAmt = .5;
    _distortAmt = .5;
    _wideAmt = .5;
    _echoMs = 250;
    _echoDecay = .4;
    _reverb = false;
    _reverbAmt = .4;
    _crush = false;
    _crushBits = 8;
    _voice = null;
    _voiceAmt = .5;
    _speed = 1;
    _gainDb = 0;
    _fadeIn = 0;
    _fadeOut = 0;
    _reverse = false;
    _echo = false;
    _pitch = 0;
    _bass = 0;
    _treble = 0;
    _voiceRemove = false;
    _normalize = false;
    _phone = false;
    _mod = null;
  }

  // Copia de trabajo: "Aplicar" renderiza recorte + efectos a un wav y sigue
  // editando sobre el; _history permite deshacer. El original no se toca.
  late String _src = widget.path;
  late String _title = widget.title; // pasa a "Grabación" tras grabar
  final _history = <String>[];
  final _redoStack = <String>[];
  final _workFiles = <String>[];
  String? _returned; // la copia de trabajo que se devuelve (no se borra aqui)
  int _workN = 0;
  bool _resultMode = false; // suena "el resultado" (con efectos), no la fuente
  bool _rendering = false;
  // true: la reproduccion empezo dentro de la seleccion y se para (o repite)
  // en su final. false: empezo con un toque fuera de ella y sigue hasta el final.
  bool _bounded = true;

  // Gesto
  double _w = 1;
  int _gCount = 0;
  double _baseVs = 0, _baseVe = 1, _baseScale = 1, _baseFocalX = 0;
  int _active = 0; // 0 = inicio, 1 = fin

  @override
  void initState() {
    super.initState();
    // Que no suene la musica de fondo mientras se edita.
    unawaited(audioHandler.pause());
    decodeWaveform(widget.path).then(_onDecoded);
    // Mientras se prepara el wav se puede preescuchar el original.
    _player.setFilePath(widget.path).catchError((Object e) {
      logger.log('ringtone preview load failed', error: e);
      return null;
    });
    unawaited(_prepareWavPreview());
    _posSub = _player
        .createPositionStream(
          minPeriod: const Duration(milliseconds: 30),
          maxPeriod: const Duration(milliseconds: 60),
        )
        .listen(_onPos);
    // Sin bucle, el resultado llega al final: se para y vuelve al principio.
    _stateSub = _player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed && _resultMode) {
        _player.pause();
        _player.seek(Duration.zero);
      }
    });
  }

  StreamSubscription<ProcessingState>? _stateSub;

  File? _wav;

  /// El audio original (webm/opus, m4a) es lento de buscar: cada seek tarda y
  /// el bucle tiene un hueco. Un wav sin comprimir se salta al instante, asi
  /// que la preescucha pasa a sonar desde una copia en wav en cuanto esta.
  Future<void> _prepareWavPreview() async {
    final tmp = await getTemporaryDirectory();
    final wav = File('${tmp.path}/ringtone_preview.wav');
    try {
      final session = await FFmpegKit.executeWithArguments([
        '-y', '-i', widget.path, '-vn', '-ac', '2', '-ar', '44100',
        '-c:a', 'pcm_s16le', wav.path,
      ]);
      if (!mounted || !ReturnCode.isSuccess(await session.getReturnCode())) {
        return;
      }
      _wav = wav;
      // Si ya se aplico algo o suena el resultado, esta fuente ya no es la activa.
      if (_src != widget.path || _resultMode) return;
      final wasPlaying = _player.playing;
      final at = _player.position;
      await _player.setFilePath(wav.path);
      if (wasPlaying) {
        await _player.seek(at);
        unawaited(_player.play());
      }
    } catch (e, st) {
      logger.log('ringtone wav preview failed', error: e, stackTrace: st);
    }
  }

  void _onDecoded(Int16List? s) {
    if (!mounted) return;
    if (s == null) return setState(() => _failed = true);
    final mip = Int16List((s.length / waveMipStep).ceil());
    var top = 1;
    for (var i = 0; i < mip.length; i++) {
      var m = 0;
      for (var j = i * waveMipStep; j < math.min((i + 1) * waveMipStep, s.length); j++) {
        m = math.max(m, s[j].abs());
      }
      mip[i] = math.min(m, 32767);
      top = math.max(top, m);
    }
    setState(() {
      _samples = s;
      _mip = mip;
      _top = top;
      _total = Duration(milliseconds: s.length * 1000 ~/ waveRate);
      final t = math.max(1, _total.inMilliseconds);
      if (widget.initialStart != null && widget.initialEnd != null) {
        _a = (widget.initialStart!.inMilliseconds / t).clamp(0.0, 1.0);
        _b = (widget.initialEnd!.inMilliseconds / t).clamp(_a + _minGap, 1.0);
      }
      _syncFields();
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _posSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    unawaited(_wav?.delete().then<void>((_) {}, onError: (Object _) {}));
    for (final f in [..._workFiles, 'result']) {
      if (f == _returned) continue;
      final path = f == 'result' ? _resultPath : f;
      if (path != null) {
        unawaited(File(path).delete().then<void>((_) {}, onError: (Object _) {}));
      }
    }
    _pos.dispose();
    _startCtl.dispose();
    _endCtl.dispose();
    super.dispose();
  }

  // ---- utilidades --------------------------------------------------------

  Duration _at(double f) =>
      Duration(milliseconds: (f * _total.inMilliseconds).round());
  double _frac(Duration d) =>
      (d.inMilliseconds / math.max(1, _total.inMilliseconds)).clamp(0.0, 1.0);
  double get _minGap => _minSel.inMilliseconds / _total.inMilliseconds;
  double get _minLen =>
      math.min(1.0, _minView.inMilliseconds / _total.inMilliseconds);

  String _fmt(Duration d) {
    final s = d.inMilliseconds / 1000;
    return '${s ~/ 60}:${(s % 60).toStringAsFixed(1).padLeft(4, '0')}';
  }

  /// Acepta "1:23.4", "83.4" o "1:23,4".
  Duration? _parse(String t) {
    final p = t.trim().replaceAll(',', '.').split(':');
    if (p.isEmpty || p.length > 2) return null;
    final s = double.tryParse(p.last);
    final m = p.length == 2 ? double.tryParse(p.first) : 0.0;
    if (s == null || m == null) return null;
    return Duration(milliseconds: ((m * 60 + s) * 1000).round());
  }

  void _syncFields() {
    _startCtl.text = _fmt(_at(_a));
    _endCtl.text = _fmt(_at(_b));
  }

  // ---- seleccion y zoom ----------------------------------------------------

  void _setA(double f) {
    _a = f.clamp(0.0, _b - _minGap);
    _afterSelection();
  }

  void _setB(double f) {
    _b = f.clamp(_a + _minGap, 1.0);
    _afterSelection();
  }

  void _afterSelection() {
    _syncFields();
    // Si suena fuera de la seleccion, vuelve al inicio.
    final p = _frac(_pos.value);
    if (_player.playing && _bounded && (p < _a || p > _b)) {
      _player.seek(_at(_a));
    }
  }

  void _setView(double vs, double ve) {
    final len = (ve - vs).clamp(_minLen, 1.0);
    final s = vs.clamp(0.0, 1.0 - len);
    _vs = s;
    _ve = s + len;
  }

  /// Zoom a la seleccion con un margen a cada lado.
  void _zoomToSelection() {
    final margin = math.max((_b - _a) * .15, _minLen * .1);
    _setView(_a - margin, _b + margin);
  }

  void _applyText(bool start, String text) {
    final d = _parse(text);
    setState(() {
      if (d != null) {
        start ? _setA(_frac(d)) : _setB(_frac(d));
        if (_autoZoom) _zoomToSelection();
      }
      _syncFields();
    });
  }

  void _nudge(bool start, int ms) => setState(() {
    final f = ms / _total.inMilliseconds;
    start ? _setA(_a + f) : _setB(_b + f);
    if (_autoZoom) _zoomToSelection();
  });

  // ---- gestos ----------------------------------------------------------------

  void _rebase(ScaleUpdateDetails? d, ScaleStartDetails? s) {
    _baseVs = _vs;
    _baseVe = _ve;
    _baseScale = d?.scale ?? 1;
    _baseFocalX = d?.localFocalPoint.dx ?? s!.localFocalPoint.dx;
  }

  // Modos del gesto, fijados al empezar y que no cambian hasta soltar todo:
  // un dedo sobre un tirador lo arrastra, un dedo en otro sitio desplaza la
  // vista, dos dedos hacen zoom. Si un gesto de zoom se queda en un dedo al ir
  // levantando los dedos, NO pasa a arrastrar el tirador (modo ignorar): eso
  // era lo que "rodaba" la seleccion al soltar.
  static const _grabPx = 40.0;
  static const _modeIgnore = 0, _modeDrag = 1, _modePan = 2, _modeZoom = 3;
  int _mode = _modeIgnore;
  double _grab = 0; // desfase tirador - dedo, para que no salte al agarrarlo

  double _px(double f) => (f - _vs) / (_ve - _vs) * _w;

  // Dedos en la onda desde que se toco con el primero. Flutter reinicia el
  // gesto (onScaleEnd + onScaleStart) cada vez que cambia el numero de dedos,
  // asi que al levantar uno tras un pellizco llegaba un "inicio con un dedo"
  // nuevo que agarraba el tirador. _multi recuerda que hubo dos dedos y deja
  // el resto del contacto inerte.
  int _pointers = 0;
  bool _multi = false;

  void _pointerGone() {
    if (_pointers > 0) _pointers--;
    if (_pointers == 0) _multi = false;
  }

  void _onScaleStart(ScaleStartDetails d) {
    _gCount = d.pointerCount;
    _rebase(null, d);
    if (_gCount >= 2) {
      _mode = _modeZoom;
      return;
    }
    if (_multi) {
      _mode = _modeIgnore;
      return;
    }
    final dx = d.localFocalPoint.dx;
    final da = (dx - _px(_a)).abs(), db = (dx - _px(_b)).abs();
    if (math.min(da, db) <= _grabPx) {
      _mode = _modeDrag;
      _active = da <= db ? 0 : 1;
      _grab = _px(_active == 0 ? _a : _b) - dx;
    } else {
      _mode = _modePan;
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (d.pointerCount != _gCount) {
      _gCount = d.pointerCount;
      _rebase(d, null);
      _mode = _gCount >= 2 ? _modeZoom : _modeIgnore;
      return;
    }
    setState(() {
      final dx = d.localFocalPoint.dx;
      switch (_mode) {
        case _modeZoom:
          final baseLen = _baseVe - _baseVs;
          final len = (baseLen / (d.scale / _baseScale)).clamp(_minLen, 1.0);
          final focal = _baseVs + _baseFocalX / _w * baseLen;
          final vs = focal - dx / _w * len;
          _setView(vs, vs + len);
        case _modePan:
          final len = _baseVe - _baseVs;
          final vs = _baseVs - (dx - _baseFocalX) / _w * len;
          _setView(vs, vs + len);
        case _modeDrag:
          final f = _vs + (dx + _grab) / _w * (_ve - _vs);
          _active == 0 ? _setA(f) : _setB(f);
      }
    });
  }

  void _onScaleEnd(ScaleEndDetails d) {
    // Solo tras arrastrar un tirador: tras un pellizco la vista es la que el
    // usuario ha elegido y no se le quita.
    if (_autoZoom && _mode == _modeDrag) setState(_zoomToSelection);
    _mode = _modeIgnore;
  }

  // ---- preescucha --------------------------------------------------------------

  // ---- efectos en vivo -----------------------------------------------------
  // Velocidad, volumen y fundidos suenan en directo en la preescucha normal.
  // Invertir y eco no se pueden hacer asi: solo con "Escuchar resultado", que
  // renderiza (y entonces el reproductor va sin efectos: ya vienen en el wav).

  double get _baseVol =>
      _gainDb < 0 ? math.pow(10, _gainDb / 20).toDouble() : 1.0;

  /// Velocidad y volumen base. Sin parametro, lo que hay en pantalla; con
  /// [off], todo neutro (cuando suena un wav ya renderizado).
  void _applyLive({bool off = false}) {
    final speed = off ? 1.0 : _speed;
    final gain = off ? 0.0 : _gainDb;
    final pitch = off ? 0.0 : _pitch;
    final bass = off ? 0.0 : _bass;
    final treble = off ? 0.0 : _treble;
    unawaited(
      Future(() async {
        await _player.setSpeed(speed);
        await _player.setPitch(math.pow(2, pitch / 12).toDouble());
        await _eq.setEnabled(bass != 0 || treble != 0);
        if (bass != 0 || treble != 0) {
          final p = await _eq.parameters;
          double clamp(double v) => v.clamp(p.minDecibels, p.maxDecibels);
          await p.bands.first.setGain(clamp(bass));
          await p.bands.last.setGain(clamp(treble));
        }
        await _player.setVolume(gain < 0 ? math.pow(10, gain / 20).toDouble() : 1.0);
        await _enhancer.setEnabled(gain > 0);
        if (gain > 0) await _enhancer.setTargetGain(gain);
      }).catchError((Object e) => logger.log('live fx failed', error: e)),
    );
  }

  /// Los fundidos se hacen moviendo el volumen segun la posicion. Duran lo que
  /// marcan en el resultado, es decir, (duracion * velocidad) en la fuente.
  void _fadeVolume(Duration p) {
    if (_removeInside || !_bounded || (_fadeIn <= 0 && _fadeOut <= 0)) return;
    final s = _at(_a), e = _at(_b);
    var f = 1.0;
    if (_fadeIn > 0) {
      f = math.min(f, ((p - s).inMilliseconds / (_fadeIn * _speed * 1000)).clamp(0.0, 1.0));
    }
    if (_fadeOut > 0) {
      f = math.min(f, ((e - p).inMilliseconds / (_fadeOut * _speed * 1000)).clamp(0.0, 1.0));
    }
    _player.setVolume((_baseVol * f).clamp(0.0, 1.0));
  }

  void _onPos(Duration p) {
    // Con el resultado sonando, la posicion es de otro fichero: sin cabezal.
    _pos.value = _resultMode ? Duration.zero : p;
    if (!_resultMode && _player.playing) _fadeVolume(p);
    if (_resultMode ||
        _total == Duration.zero ||
        !_player.playing ||
        !_bounded) {
      return;
    }
    // Un poco antes del final: el sondeo es cada 30-60 ms y asi no se cuela.
    if (p >= _at(_b) - const Duration(milliseconds: 40)) {
      _player.seek(_at(_a));
      if (!_loop) _player.pause();
    }
  }

  /// Preescucha: siempre desde el inicio de la seleccion.
  Future<void> _togglePreview() async {
    if (_player.playing && !_resultMode) return _player.pause();
    await _leaveResult();
    _bounded = true;
    await _player.seek(_at(_a));
    unawaited(_player.play());
  }

  /// Toque en la onda: suena desde ese punto.
  Future<void> _playFrom(double dx) async {
    await _leaveResult();
    final f = (_vs + dx / _w * (_ve - _vs)).clamp(0.0, 1.0);
    _bounded = f >= _a && f < _b;
    await _player.seek(_at(f));
    unawaited(_player.play());
  }

  /// Fichero que suena normalmente: el wav del original, o la copia de trabajo
  /// (que ya es wav) tras un "Aplicar".
  String get _playPath => _src == widget.path ? (_wav?.path ?? _src) : _src;

  String? _resultPath;

  /// "Escuchar resultado": renderiza seleccion + efectos a un wav temporal y lo
  /// reproduce (con bucle si esta activo), sin tocar la copia de trabajo.
  Future<void> _playResult({bool restart = false}) async {
    if (!restart && _player.playing && _resultMode) return _player.pause();
    final spec = _currentSpec(format: 'wav');
    if (spec == null) return;
    if (spec.isIdentity) {
      // Nada que renderizar (p. ej. se quito el efecto): suena en vivo.
      if (restart) await _leaveResult();
      return _togglePreview();
    }
    setState(() => _rendering = true);
    final tmp = await getTemporaryDirectory();
    // Nombres alternos: el anterior puede estar sonando mientras se renderiza.
    final out = '${tmp.path}/ringtone_result_${_resultN++ % 2}.wav';
    final ok = await renderAudio(_src, spec, out);
    if (!mounted) return;
    setState(() => _rendering = false);
    if (!ok) {
      showToast(context, appL10n.uiPreviewFailed);
      return;
    }
    final prev = _resultPath;
    _resultPath = out;
    _resultMode = true;
    _applyLive(off: true); // el wav ya lleva velocidad, volumen y fundidos
    await _player.setFilePath(out);
    await _player.setLoopMode(_loop ? LoopMode.one : LoopMode.off);
    unawaited(_player.play());
    if (prev != null && prev != out) {
      unawaited(File(prev).delete().then<void>((_) {}, onError: (Object _) {}));
    }
    // Hubo cambios mientras renderizaba: otra pasada.
    if (_autoPending) {
      _autoPending = false;
      unawaited(_playResult(restart: true));
    }
  }

  // ---- autopreview ----------------------------------------------------------
  // Al cambiar un efecto de render (preset, interruptor, deslizador) vuelve a
  // renderizar y suena solo, tras una pausa corta para no renderizar en cada
  // tick de un deslizador.
  bool _autoPreview = true;
  bool _autoPending = false;
  int _resultN = 0;
  Timer? _autoTimer;

  void _autoPrev() {
    if (!_autoPreview) return;
    _autoTimer?.cancel();
    _autoTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      if (_rendering) {
        _autoPending = true;
      } else {
        unawaited(_playResult(restart: true));
      }
    });
  }

  Future<void> _leaveResult() async {
    if (!_resultMode) return;
    _resultMode = false;
    await _player.pause();
    await _player.setLoopMode(LoopMode.off);
    await _player.setFilePath(_playPath);
    _applyLive();
  }

  /// Spec con lo que hay en pantalla. Null (y aviso) si quitaria todo.
  EditSpec? _currentSpec({String format = 'mp3'}) {
    final whole = _a <= .0005 && _b >= .9995;
    if (_removeInside && whole) {
      showToast(context, appL10n.uiSelectionRemovesAll);
      return null;
    }
    return EditSpec(
      start: whole ? Duration.zero : _at(_a),
      end: whole ? _total : _at(_b),
      total: _total,
      removeInside: _removeInside,
      speed: _speed,
      gainDb: _gainDb,
      fadeIn: _fadeIn,
      fadeOut: _fadeOut,
      reverse: _reverse,
      echo: _echo,
      pitch: _pitch,
      bass: _bass,
      treble: _treble,
      voiceRemove: _voiceRemove,
      normalize: _normalize,
      phone: _phone,
      mod: _mod,
      echoMs: _echoMs,
      echoDecay: _echoDecay,
      reverb: _reverb,
      reverbAmt: _reverbAmt,
      voice: _voice,
      voiceAmt: _voiceAmt,
      crush: _crush,
      crushBits: _crushBits,
      denoise: _denoise,
      denoiseDb: _denoiseDb,
      compress: _compress,
      compAmt: _compAmt,
      distort: _distort,
      distortAmt: _distortAmt,
      wide: _wide,
      wideAmt: _wideAmt,
      format: format,
    );
  }

  bool get _canApply {
    final whole = _a <= .0005 && _b >= .9995;
    return !_rendering && (_removeInside || !whole || _fxActive);
  }

  /// Aplica recorte/quitar + efectos a una copia nueva y sigue editando sobre
  /// ella.
  Future<void> _apply() async {
    final spec = _currentSpec(format: 'wav');
    if (spec == null || spec.isIdentity) return;
    await _leaveResult();
    await _player.pause();
    setState(() => _rendering = true);
    final tmp = await getTemporaryDirectory();
    final out = '${tmp.path}/ringtone_work_${_workN++}.wav';
    final ok = await renderAudio(_src, spec, out);
    if (!mounted) return;
    if (!ok) {
      setState(() => _rendering = false);
      showToast(context, appL10n.uiApplyFailed);
      return;
    }
    // Un Mantener nuevo descarta lo que se podia rehacer.
    for (final f in _redoStack) {
      _workFiles.remove(f);
      unawaited(File(f).delete().then<void>((_) {}, onError: (Object _) {}));
    }
    _redoStack.clear();
    _workFiles.add(out);
    _history.add(_src);
    await _loadSource(out);
  }

  Future<void> _undo() async {
    if (_history.isEmpty || _rendering) return;
    await _leaveResult();
    final prev = _history.removeLast();
    _redoStack.add(_src); // la copia se conserva para poder rehacer
    await _loadSource(prev);
  }

  /// Grabar con el microfono y llevar la toma aqui para editarla. Sustituye
  /// al audio actual: avisa si hay cambios sin guardar.
  Future<void> _recordNew() async {
    if (_workFiles.isNotEmpty ||
        _fxActive ||
        _removeInside ||
        _a > .0005 ||
        _b < .9995) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text(
            appL10n.uiRecordLosesEdits,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(appL10n.back),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(appL10n.uiRecord),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _leaveResult();
    await _player.pause();
    if (!mounted) return;
    final path = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const AudioRecorderPage()),
    );
    if (path == null || !mounted) return;
    // La toma sustituye a todo lo anterior (original aparte, que no se toca).
    for (final f in _workFiles) {
      unawaited(File(f).delete().then<void>((_) {}, onError: (Object _) {}));
    }
    _workFiles
      ..clear()
      ..add(path);
    _history.clear();
    _redoStack.clear();
    _title = appL10n.uiRecording;
    await _loadSource(path);
  }

  Future<void> _redo() async {
    if (_redoStack.isEmpty || _rendering) return;
    await _leaveResult();
    final next = _redoStack.removeLast();
    _history.add(_src);
    await _loadSource(next);
  }

  /// Cambia la fuente de trabajo: nueva onda, seleccion y efectos a cero.
  Future<void> _loadSource(String path) async {
    _src = path;
    setState(() {
      _rendering = true;
      _samples = null;
      _a = 0;
      _b = 1;
      _vs = 0;
      _ve = 1;
      _removeInside = false;
      _resetFx();
    });
    final s = await decodeWaveform(path);
    if (!mounted) return;
    _onDecoded(s);
    try {
      await _player.setFilePath(_playPath);
    } catch (e) {
      logger.log('ringtone reload failed', error: e);
    }
    _applyLive(); // efectos a cero tras aplicar
    if (mounted) setState(() => _rendering = false);
  }

  /// Compartir sin salir del editor (por si despues tambien se quiere guardar):
  /// renderiza a mp3 con lo que hay en pantalla y abre el selector del sistema.
  Future<void> _share() async {
    final spec = _currentSpec(format: 'mp3');
    if (spec == null) return;
    await _leaveResult();
    await _player.pause();
    setState(() => _rendering = true);
    final tmp = await getTemporaryDirectory();
    final dir = Directory('${tmp.path}/share_edit');
    await dir.create(recursive: true);
    final out = '${dir.path}/${sanitizeFileName(_title)}.mp3';
    final ok = await renderAudio(_src, spec, out);
    if (!mounted) return;
    setState(() => _rendering = false);
    if (!ok) {
      showToast(context, appL10n.uiPrepareAudioFailed);
      return;
    }
    // El fichero no se borra aqui: la app destino lo lee despues de cerrarse
    // el selector. Vive en el cache, que limpia el sistema.
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(out, mimeType: 'audio/mpeg')],
        subject: _title,
      ),
    );
  }

  Future<void> _accept() async {
    var spec = _currentSpec();
    if (spec == null) return;
    unawaited(_player.pause());
    if (!widget.forRingtone) {
      final r = await _askSave();
      if (r == null || !mounted) return;
      spec = spec.withSave(r.name, r.format, r.dir);
    }
    if (!mounted) return;
    // La spec es sobre la copia de trabajo actual, asi que se devuelve su ruta.
    if (_src != widget.path) _returned = _src;
    Navigator.pop(context, (_src, spec));
  }

  /// "Guardar como": nombre, formato y carpeta (por defecto Grabaciones, o la
  /// ultima elegida en esta sesion).
  Future<({String name, String format, String? dir})?> _askSave() {
    final ctl = TextEditingController(text: '${_title} (editado)');
    var format = 'mp3';
    String? dir = _lastSaveDir; // null = carpeta Grabaciones
    return showDialog<({String name, String format, String? dir})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(appL10n.uiSaveAs),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctl,
                decoration: InputDecoration(
                  labelText: appL10n.name,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              // Destino: Grabaciones (carpeta propia) u otra a elegir.
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.folder_outlined),
                title: Text(
                  dir?.split('/').last ?? appL10n.uiRecordings,
                ),
                subtitle: Text(
                  dir ?? recordingsDirPath,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: TextButton(
                  onPressed: () async {
                    final picked = await FilePicker.getDirectoryPath();
                    if (picked != null) setD(() => dir = picked);
                  },
                  child: Text(appL10n.uiChoose),
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'mp3', label: Text('MP3')),
                    ButtonSegment(value: 'm4a', label: Text('M4A')),
                    ButtonSegment(value: 'wav', label: Text('WAV')),
                  ],
                  selected: {format},
                  onSelectionChanged: (s) => setD(() => format = s.first),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(appL10n.cancel),
            ),
            FilledButton(
              onPressed: () {
                final n = ctl.text.trim();
                _lastSaveDir = dir;
                Navigator.pop(ctx, (
                  name: n.isEmpty ? '${_title} (editado)' : n,
                  format: format,
                  dir: dir,
                ));
              },
              child: Text(appL10n.uiSave),
            ),
          ],
        ),
      ),
    );
  }

  // ---- UI ----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_hasUnsaved,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            icon: const Icon(Icons.mic),
            tooltip: appL10n.uiRecord,
            onPressed: _rendering ? null : _recordNew,
          ),
        ],
        title: Text(widget.forRingtone ? appL10n.uiSetAsRingtone : appL10n.uiEditAudio),
      ),
      // SafeArea: el scroll termina sobre la barra de navegacion de Android en
      // vez de pasar por debajo (la app va de borde a borde).
      body: SafeArea(
        top: false,
        child: _failed
          ? Center(child: Text(appL10n.uiReadAudioFailed))
          : _samples == null
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _title,
                          style: Theme.of(context).textTheme.titleMedium,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: _history.isEmpty || _rendering ? null : _undo,
                        icon: const Icon(Icons.undo),
                        tooltip: appL10n.undo,
                      ),
                      IconButton(
                        onPressed: _redoStack.isEmpty || _rendering ? null : _redo,
                        icon: const Icon(Icons.redo),
                        tooltip: appL10n.uiRedo,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  LayoutBuilder(
                    builder: (context, c) {
                      _w = c.maxWidth;
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (d) => _playFrom(d.localPosition.dx),
                        onScaleStart: _onScaleStart,
                        onScaleUpdate: _onScaleUpdate,
                        onScaleEnd: _onScaleEnd,
                        child: Listener(
                          onPointerDown: (_) {
                            if (++_pointers >= 2) _multi = true;
                          },
                          onPointerUp: (_) => _pointerGone(),
                          onPointerCancel: (_) => _pointerGone(),
                          child: SizedBox(
                          height: 160,
                          width: double.infinity,
                          child: CustomPaint(
                            painter: WavePainter(
                              samples: _samples!,
                              mip: _mip!,
                              top: _top,
                              a: _a,
                              b: _b,
                              vs: _vs,
                              ve: _ve,
                              pos: _pos,
                              total: _total,
                              on: _removeInside ? cs.error : cs.primary,
                              off: cs.onSurface.withValues(alpha: .25),
                              head: cs.tertiary,
                            ),
                          ),
                        ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        appL10n.uiViewRange(_fmt(_at(_vs)), _fmt(_at(_ve))),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        appL10n.uiPinchToZoom,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ActionChip(
                        label: Text(appL10n.uiAll),
                        onPressed: () => setState(() => _setView(0, 1)),
                      ),
                      ActionChip(
                        label: Text(appL10n.uiSelection),
                        onPressed: () => setState(_zoomToSelection),
                      ),
                      FilterChip(
                        label: const Text('Auto'),
                        selected: _autoZoom,
                        onSelected: (v) => setState(() {
                          _autoZoom = v;
                          if (v) _zoomToSelection();
                        }),
                      ),
                      // Bucle: solo icono, se enciende de color.
                      IconButton.filledTonal(
                        isSelected: _loop,
                        tooltip: appL10n.uiLoop,
                        icon: const Icon(Icons.repeat),
                        selectedIcon: const Icon(Icons.repeat_on),
                        visualDensity: VisualDensity.compact,
                        style: _loop
                            ? null
                            : IconButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                side: BorderSide(color: cs.outlineVariant),
                              ),
                        onPressed: () {
                          setState(() => _loop = !_loop);
                          if (_resultMode) {
                            _player.setLoopMode(
                              _loop ? LoopMode.one : LoopMode.off,
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _timeField(appL10n.uiStart, true, _startCtl),
                  const SizedBox(height: 12),
                  _timeField(appL10n.uiEnd, false, _endCtl),
                  const SizedBox(height: 8),
                  Center(
                    child: Text(
                      appL10n.uiSelectionResult(_fmt(_at(_b) - _at(_a)), _fmt(_resultDuration)),
                      style: TextStyle(color: cs.primary),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // Preescucha en vivo (sin renderizar): ▶ / ■.
                      StreamBuilder<bool>(
                        stream: _player.playingStream,
                        builder: (_, snap) {
                          final playing = snap.data == true && !_resultMode;
                          return IconButton.filledTonal(
                            visualDensity: VisualDensity.compact,
                            onPressed: _togglePreview,
                            tooltip: playing ? appL10n.uiStop : appL10n.uiPreListen,
                            icon: Icon(playing ? Icons.stop : Icons.play_arrow),
                          );
                        },
                      ),
                      const SizedBox(width: 12),
                      // FittedBox: si no cabe en pantallas estrechas, se escala.
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: false,
                        icon: Icon(Icons.content_cut, size: 18),
                        label: Text(appL10n.uiKeep),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: Icon(Icons.delete_outline, size: 18),
                        label: Text(appL10n.uiRemove),
                      ),
                    ],
                    selected: {_removeInside},
                    onSelectionChanged: (s) =>
                        setState(() => _removeInside = s.first),
                  ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // Copia de "Mantener": aplica el recorte sin bajar.
                      IconButton.filled(
                        visualDensity: VisualDensity.compact,
                        onPressed: _canApply ? _apply : null,
                        tooltip: appL10n.uiKeepSel,
                        icon: const Icon(Icons.check),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _effects(),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      // Tono: solo Establecer. Editar: Guardar como a la
                      // izquierda y Compartir a la derecha.
                      Expanded(
                        child: FilledButton(
                          onPressed: _accept,
                          child: Text(
                            widget.forRingtone ? appL10n.uiSet : appL10n.uiSaveAsDots,
                          ),
                        ),
                      ),
                      if (!widget.forRingtone) ...[
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _rendering ? null : _share,
                            icon: const Icon(Icons.share),
                            label: Text(appL10n.share),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
      ),
    ),
    );
  }

  /// Hay trabajo que se perderia al salir: una toma recien grabada, copias
  /// aplicadas, un recorte o efectos sin aplicar.
  bool get _hasUnsaved =>
      widget.sourceIsUnsaved ||
      _workFiles.isNotEmpty ||
      _fxActive ||
      _removeInside ||
      _a > .0005 ||
      _b < .9995;

  /// Atras (boton, flecha o gesto): avisa antes de tirar el trabajo.
  Future<void> _confirmExit() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(
          appL10n.uiLeaveLosesEdits,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(appL10n.uiKeepEditing),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(appL10n.uiExit),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      unawaited(_player.pause());
      Navigator.pop(context); // pop directo: no pasa por PopScope
    }
  }

  Duration get _resultDuration {
    final sel = _at(_b) - _at(_a);
    final base = _removeInside ? _total - sel : sel;
    return Duration(milliseconds: (base.inMilliseconds / _speed).round());
  }

  bool get _fxActive =>
      _speed != 1 ||
      _gainDb != 0 ||
      _fadeIn > 0 ||
      _fadeOut > 0 ||
      _reverse ||
      _echo ||
      _pitch != 0 ||
      _bass != 0 ||
      _treble != 0 ||
      _voiceRemove ||
      _normalize ||
      _phone ||
      _mod != null ||
      _reverb ||
      _voice != null ||
      _crush ||
      _denoise ||
      _compress ||
      _distort ||
      _wide;

  Widget _effects() => Card(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    child: ExpansionTile(
      leading: const Icon(Icons.tune),
      title: Text(appL10n.uiEffects),
      subtitle: _fxActive ? Text(appL10n.uiActive) : null,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            appL10n.uiEffectsHelp,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        Text(appL10n.uiLive, style: Theme.of(context).textTheme.titleSmall),
        _slider(
          appL10n.uiSpeed,
          '${_speed.toStringAsFixed(2)}×',
          _speed,
          .5,
          2,
          30,
          (v) => _speed = (v * 20).round() / 20,
        ),
        _slider(
          appL10n.uiPitch,
          '${_pitch > 0 ? '+' : ''}${_pitch.toStringAsFixed(0)} st',
          _pitch,
          -6,
          6,
          12,
          (v) => _pitch = v.roundToDouble(),
        ),
        _slider(
          appL10n.uiBass,
          '${_bass > 0 ? '+' : ''}${_bass.toStringAsFixed(0)} dB',
          _bass,
          -10,
          10,
          20,
          (v) => _bass = v.roundToDouble(),
        ),
        _slider(
          appL10n.uiTreble,
          '${_treble > 0 ? '+' : ''}${_treble.toStringAsFixed(0)} dB',
          _treble,
          -10,
          10,
          20,
          (v) => _treble = v.roundToDouble(),
        ),
        _slider(
          appL10n.uiVolume,
          '${_gainDb > 0 ? '+' : ''}${_gainDb.toStringAsFixed(0)} dB',
          _gainDb,
          -12,
          12,
          24,
          (v) => _gainDb = v.roundToDouble(),
        ),
        _slider(
          appL10n.uiFadeIn,
          '${_fadeIn.toStringAsFixed(1)} s',
          _fadeIn,
          0,
          10,
          20,
          (v) => _fadeIn = (v * 2).round() / 2,
        ),
        _slider(
          appL10n.uiFadeOut,
          '${_fadeOut.toStringAsFixed(1)} s',
          _fadeOut,
          0,
          10,
          20,
          (v) => _fadeOut = (v * 2).round() / 2,
        ),
        const SizedBox(height: 8),
        Text(
          appL10n.uiRendered,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        _fxSwitch(appL10n.uiReverse, _reverse, (v) => _reverse = v),
        _fxSwitch(appL10n.uiEcho, _echo, (v) => _echo = v),
        if (_echo) ...[
          _rslider(
            appL10n.uiDelay,
            '${_echoMs.round()} ms',
            _echoMs,
            50,
            800,
            15,
            (v) => _echoMs = (v / 50).round() * 50.0,
          ),
          _rslider(
            appL10n.uiIntensity,
            _echoDecay.toStringAsFixed(2),
            _echoDecay,
            .1,
            .9,
            8,
            (v) => _echoDecay = (v * 10).round() / 10,
          ),
        ],
        _fxSwitch('Reverb', _reverb, (v) => _reverb = v),
        if (_reverb)
          _rslider(
            appL10n.uiAmount,
            '${(_reverbAmt * 100).round()}%',
            _reverbAmt,
            0,
            1,
            10,
            (v) => _reverbAmt = (v * 10).round() / 10,
          ),
        _fxSwitch(
          appL10n.uiLofi,
          _crush,
          (v) => _crush = v,
          hint: appL10n.uiRetroConsole,
        ),
        if (_crush)
          _rslider(
            'Bits',
            '${_crushBits.round()}',
            _crushBits,
            2,
            12,
            10,
            (v) => _crushBits = v.roundToDouble(),
          ),
        _fxSwitch(
          appL10n.uiRemoveVocals,
          _voiceRemove,
          (v) => _voiceRemove = v,
          hint: appL10n.uiRemoveVocalsHelp,
        ),
        _fxSwitch(appL10n.uiNormalizeVolume, _normalize, (v) => _normalize = v),
        _fxSwitch(
          appL10n.uiRadioPhone,
          _phone,
          (v) => _phone = v,
          hint: appL10n.uiCutsBassTreble,
        ),
        _fxSwitch(
          appL10n.uiNoiseReduction,
          _denoise,
          (v) => _denoise = v,
          hint: appL10n.uiUsefulForRecordings,
        ),
        if (_denoise)
          _rslider(
            appL10n.uiReduction,
            '${_denoiseDb.round()} dB',
            _denoiseDb,
            4,
            30,
            13,
            (v) => _denoiseDb = v.roundToDouble(),
          ),
        _fxSwitch(
          appL10n.uiCompressor,
          _compress,
          (v) => _compress = v,
          hint: appL10n.uiCompressorHelp,
        ),
        if (_compress)
          _rslider(
            appL10n.uiStrength,
            '${(_compAmt * 100).round()}%',
            _compAmt,
            0,
            1,
            10,
            (v) => _compAmt = (v * 10).round() / 10,
          ),
        _fxSwitch(appL10n.uiDistortion, _distort, (v) => _distort = v),
        if (_distort)
          _rslider(
            appL10n.uiGain,
            '${(_distortAmt * 100).round()}%',
            _distortAmt,
            0,
            1,
            10,
            (v) => _distortAmt = (v * 10).round() / 10,
          ),
        _fxSwitch(
          appL10n.uiWideStereo,
          _wide,
          (v) => _wide = v,
          hint: appL10n.uiStereoOnly,
        ),
        if (_wide)
          _rslider(
            appL10n.uiWidth,
            '${(_wideAmt * 100).round()}%',
            _wideAmt,
            0,
            1,
            10,
            (v) => _wideAmt = (v * 10).round() / 10,
          ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final m in [
              (null, appL10n.uiNoModulation),
              ('chorus', 'Chorus'),
              ('flanger', 'Flanger'),
              ('phaser', 'Phaser'),
              ('tremolo', appL10n.uiTremolo),
              ('vibrato', 'Vibrato'),
            ])
              ChoiceChip(
                showCheckmark: false, // el tick desplazaba los demas chips
                selectedColor: Theme.of(context).colorScheme.primaryContainer,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                label: Text(m.$2),
                selected: _mod == m.$1,
                onSelected: (_) {
                  setState(() => _mod = m.$1);
                  _autoPrev();
                },
              ),
          ],
        ),
        const SizedBox(height: 12),
        Text(appL10n.uiVoice, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          children: [
            for (final v in [
              (null, appL10n.uiVoiceNormal),
              ('ardilla', appL10n.uiVoiceChipmunk),
              ('grave', appL10n.uiVoiceDeep),
              ('robot', appL10n.uiVoiceRobot),
              ('alien', appL10n.uiVoiceAlien),
              ('nino', appL10n.uiVoiceChild),
              ('monstruo', appL10n.uiVoiceMonster),
              ('demonio', appL10n.uiVoiceDemon),
              ('megafono', appL10n.uiVoiceMegaphone),
              ('agua', appL10n.uiVoiceUnderwater),
              ('fantasma', appL10n.uiVoiceGhost),
            ])
              ChoiceChip(
                showCheckmark: false, // el tick desplazaba los demas chips
                selectedColor: Theme.of(context).colorScheme.primaryContainer,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                label: Text(v.$2),
                selected: _voice == v.$1,
                onSelected: (_) {
                  setState(() => _voice = v.$1);
                  _autoPrev();
                },
              ),
          ],
        ),
        if (_voice != null)
          _rslider(
            appL10n.uiIntensity,
            '${(_voiceAmt * 100).round()}%',
            _voiceAmt,
            0,
            1,
            10,
            (v) => _voiceAmt = (v * 10).round() / 10,
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _fxActive
                ? () {
                    setState(_resetFx);
                    if (!_resultMode) _applyLive();
                  }
                : null,
            child: Text(appL10n.uiResetEffects),
          ),
        ),
        // Dentro del panel: solo hacen falta cuando se ven los efectos.
        _previewKeepRow(),
        // Autopreview: pequeño, bajo Previsualizar.
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              appL10n.uiPreviewOnChange,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Transform.scale(
              scale: .7,
              child: Switch(
                value: _autoPreview,
                onChanged: (v) => setState(() => _autoPreview = v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
      ],
    ),
  );

  /// Debajo de los efectos: Previsualizar oye el resultado (renderiza si hace
  /// falta: "quitar" o efectos de render); Mantener lo aplica y se sigue
  /// editando sobre el; el icono deshace el ultimo Mantener.
  Widget _previewKeepRow() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      StreamBuilder<bool>(
        stream: _player.playingStream,
        builder: (_, snap) {
          final playing = snap.data == true && _resultMode;
          return OutlinedButton.icon(
            onPressed: _rendering ? null : _playResult,
            icon: _rendering
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(playing ? Icons.stop : Icons.visibility),
            label: Text(playing ? appL10n.uiStop : appL10n.uiPreview),
          );
        },
      ),
      const SizedBox(width: 12),
      FilledButton.tonalIcon(
        onPressed: _canApply ? _apply : null,
        icon: const Icon(Icons.check),
        label: Text(appL10n.uiKeepSel),
      ),
    ],
  );

  Widget _fxSwitch(
    String title,
    bool value,
    void Function(bool) set, {
    String? hint,
  }) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(title),
    subtitle: hint == null ? null : Text(hint),
    value: value,
    onChanged: (v) {
      setState(() => set(v));
      _autoPrev(); // los interruptores son todos de render
    },
  );

  /// Deslizador de un efecto de render: al cambiarlo, autopreview.
  Widget _rslider(
    String label,
    String valueText,
    double value,
    double min,
    double max,
    int divisions,
    void Function(double) set,
  ) => _slider(label, valueText, value, min, max, divisions, (v) {
    set(v);
    _autoPrev();
  });

  Widget _slider(
    String label,
    String valueText,
    double value,
    double min,
    double max,
    int divisions,
    void Function(double) set,
  ) => Row(
    children: [
      SizedBox(width: 120, child: Text(label)),
      Expanded(
        child: Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: (v) {
            setState(() => set(v));
            if (!_resultMode) _applyLive();
          },
        ),
      ),
      SizedBox(
        width: 56,
        child: Text(valueText, textAlign: TextAlign.end),
      ),
    ],
  );

  /// Una fila a todo el ancho: [-0,1 s]  campo grande  [+0,1 s].
  Widget _timeField(String label, bool start, TextEditingController ctl) => Row(
    children: [
      IconButton.filledTonal(
        icon: const Icon(Icons.remove),
        tooltip: '-0,1 s',
        onPressed: () => _nudge(start, -100),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: TextField(
          controller: ctl,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleLarge,
          keyboardType: TextInputType.text,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 14,
            ),
          ),
          onSubmitted: (t) => _applyText(start, t),
          onTapOutside: (_) {
            FocusScope.of(context).unfocus();
            _applyText(start, ctl.text);
          },
        ),
      ),
      const SizedBox(width: 12),
      IconButton.filledTonal(
        icon: const Icon(Icons.add),
        tooltip: '+0,1 s',
        onPressed: () => _nudge(start, 100),
      ),
    ],
  );
}

class WavePainter extends CustomPainter {
  WavePainter({
    required this.samples,
    required this.mip,
    required this.top,
    required this.a,
    required this.b,
    required this.vs,
    required this.ve,
    required this.pos,
    required this.total,
    required this.on,
    required this.off,
    required this.head,
  }) : super(repaint: pos);

  final Int16List samples, mip;
  final int top;
  final double a, b, vs, ve;
  final ValueNotifier<Duration> pos;
  final Duration total;
  final Color on, off, head;

  @override
  void paint(Canvas canvas, Size size) {
    const step = 3.0; // px por barra
    final n = samples.length;
    final mid = size.height / 2;
    final span = (ve - vs) * n; // muestras visibles
    final perBar = span / size.width * step;
    final useMip = perBar >= waveMipStep * 2;
    final paint = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;

    for (var x = 0.0; x < size.width; x += step) {
      final i0 = (vs * n + x / size.width * span).floor();
      final i1 = math.max(i0 + 1, (i0 + perBar).ceil());
      var m = 0;
      if (useMip) {
        final j1 = math.min(mip.length, (i1 / waveMipStep).ceil());
        for (var j = i0 ~/ waveMipStep; j < j1; j++) {
          m = math.max(m, mip[j]);
        }
      } else {
        for (var j = i0; j < math.min(n, i1); j++) {
          m = math.max(m, samples[j].abs());
        }
      }
      final f = vs + (x + step / 2) / size.width * (ve - vs);
      paint.color = f >= a && f <= b ? on : off;
      final h = math.max(2.0, m / top * mid);
      canvas.drawLine(Offset(x, mid - h), Offset(x, mid + h), paint);
    }

    double px(double f) => (f - vs) / (ve - vs) * size.width;

    final handle = Paint()
      ..color = on
      ..strokeWidth = 3;
    for (final f in [a, b]) {
      if (f < vs || f > ve) continue;
      final x = px(f);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), handle);
      canvas.drawCircle(Offset(x, 0), 8, handle);
      canvas.drawCircle(Offset(x, size.height), 8, handle);
    }

    if (total > Duration.zero && pos.value > Duration.zero) {
      final f = pos.value.inMilliseconds / total.inMilliseconds;
      if (f >= vs && f <= ve) {
        canvas.drawLine(
          Offset(px(f), 0),
          Offset(px(f), size.height),
          Paint()
            ..color = head
            ..strokeWidth = 2,
        );
      }
    }
  }

  @override
  bool shouldRepaint(WavePainter old) =>
      old.a != a ||
      old.b != b ||
      old.vs != vs ||
      old.ve != ve ||
      old.samples != samples ||
      old.on != on;
}
