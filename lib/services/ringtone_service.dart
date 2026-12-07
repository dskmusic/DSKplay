import 'dart:async';
import 'dart:io';

import 'package:dskplay/main.dart' show logger;
import 'package:dskplay/screens/audio_recorder_page.dart';
import 'package:dskplay/screens/ringtone_trim_page.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/services/io_service.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

// Editor de audio: "Establecer como tono" y "Editar audio" (guardar como).
// Los dos comparten origen del audio, pantalla (RingtoneTrimPage) y render
// (renderAudio); cambia solo el destino.

const _channel = MethodChannel('dskplay/ringtone');

/// "Establecer como tono": deja elegir recorte/efectos y lo fija como tono de
/// llamada. Sirve para canciones online y locales.
Future<void> setSongAsRingtone(BuildContext context, dynamic song) async {
  // Raiz, igual que showDialog: con el navigator de la pestaña el pop cerraba
  // otra ruta y el dialogo se quedaba tapando el editor.
  final nav = Navigator.of(context, rootNavigator: true);
  final title = _titleOf(song);
  final name = sanitizeFileName(title.isEmpty ? 'Tono DSKplay' : title);

  // El permiso se pide antes de descargar y editar para no perder el trabajo.
  if (!await _channel
      .invokeMethod<bool>('ensurePermission')
      .then((v) => v ?? false)) {
    if (context.mounted) {
      showToast(
        context,
        'Activa "Modificar ajustes del sistema" para DSK Play y vuelve a intentarlo',
      );
    }
    return;
  }

  final src = await resolveAudioSource(context, nav, song);
  String? work; // copia de trabajo del editor, si la hubo
  try {
    if (src.path == null || !await File(src.path!).exists()) {
      if (context.mounted) showToast(context, 'No se pudo descargar la canción');
      return;
    }
    if (!context.mounted) return;

    final res = await nav.push<(String, EditSpec)>(
      MaterialPageRoute(
        builder: (_) => RingtoneTrimPage(path: src.path!, title: title),
      ),
    );
    if (res == null) return;
    final source = res.$1, spec = res.$2;
    if (source != src.path) work = source;

    var finalPath = source;
    // Sin cambios y ya mp3: no hace falta recodificar.
    if (!(spec.isIdentity && source.toLowerCase().endsWith('.mp3'))) {
      final tmp = await getTemporaryDirectory();
      final out = '${tmp.path}/ringtone_cut.mp3';
      if (!context.mounted) return;
      final ok = await _busy(
        context,
        nav,
        'Procesando...',
        () => renderAudio(source, spec, out),
      );
      if (!ok) {
        if (context.mounted) showToast(context, 'No se pudo procesar el audio');
        return;
      }
      finalPath = out;
    }

    final ok = await _channel.invokeMethod<bool>('set', {
      'path': finalPath,
      'title': name,
    });
    if (context.mounted) {
      showToast(
        context,
        ok == true ? 'Tono establecido' : 'No se pudo establecer el tono',
      );
    }
  } catch (e, st) {
    logger.log('Error setting ringtone', error: e, stackTrace: st);
    if (context.mounted) showToast(context, 'No se pudo establecer el tono');
  } finally {
    await _deleteQuietly(work);
    await _deleteQuietly(src.temp ? src.path : null);
  }
}

/// "Editar audio": recorta/quita, cambia velocidad, volumen, fundidos, etc. y
/// guarda una copia en la carpeta de descargas, sin tocar el original.
Future<void> editSongAudio(
  BuildContext context,
  dynamic song, {
  Duration? start,
  Duration? end,
}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final src = await resolveAudioSource(context, nav, song);
  if (!context.mounted) return;
  await _editFromSource(context, nav, src, _titleOf(song),
      start: start, end: end);
}

/// "Grabar" (biblioteca): graba con el micrófono y lleva la toma al editor,
/// donde se puede modificar y guardar. Lo que no se guarde se pierde.
Future<void> recordAndEditAudio(BuildContext context) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final rec = await nav.push<String>(
    MaterialPageRoute(builder: (_) => const AudioRecorderPage()),
  );
  if (rec == null || !context.mounted) return;
  await _editFromSource(
    context,
    nav,
    (path: rec, temp: true),
    'Grabación',
    isRecording: true,
  );
}

Future<void> _editFromSource(
  BuildContext context,
  NavigatorState nav,
  ({String? path, bool temp}) src,
  String title, {
  bool isRecording = false,
  Duration? start,
  Duration? end,
}) async {
  String? tempOut;
  String? work; // copia de trabajo del editor, si la hubo
  try {
    if (src.path == null || !await File(src.path!).exists()) {
      if (context.mounted) showToast(context, 'No se pudo descargar la canción');
      return;
    }
    if (!context.mounted) return;

    final res = await nav.push<(String, EditSpec)>(
      MaterialPageRoute(
        builder: (_) => RingtoneTrimPage(
          path: src.path!,
          title: title,
          forRingtone: false,
          sourceIsUnsaved: isRecording,
          initialStart: start,
          initialEnd: end,
        ),
      ),
    );
    if (res == null || !context.mounted) return;
    final source = res.$1, spec = res.$2;
    if (source != src.path) work = source;

    if (!await ensureExportStoragePermission()) {
      if (context.mounted) showToast(context, 'Falta el permiso de almacenamiento');
      return;
    }

    final tmp = await getTemporaryDirectory();
    tempOut = '${tmp.path}/edit_out.${spec.format}';
    final ok = await _busy(
      context,
      nav,
      'Procesando...',
      () => renderAudio(source, spec, tempOut!),
    );
    if (!ok) {
      if (context.mounted) showToast(context, 'No se pudo procesar el audio');
      return;
    }

    final dir = Directory(spec.dir ?? recordingsDirPath);
    if (!await dir.exists()) await dir.create(recursive: true);
    final base = sanitizeFileName(spec.name ?? '$title (editado)');
    var dest = '${dir.path}/$base.${spec.format}';
    for (var i = 2; await File(dest).exists(); i++) {
      dest = '${dir.path}/$base ($i).${spec.format}';
    }
    await File(tempOut).copy(dest);
    await scanMediaFile(dest);
    notifyLocalFilesChanged();
    if (context.mounted) showToast(context, 'Guardado en ${dir.path}');
  } catch (e, st) {
    logger.log('Error editing audio', error: e, stackTrace: st);
    if (context.mounted) showToast(context, 'No se pudo guardar el audio');
  } finally {
    await _deleteQuietly(tempOut);
    await _deleteQuietly(work);
    await _deleteQuietly(src.temp ? src.path : null);
  }
}

String _titleOf(dynamic song) =>
    (song is Map ? song['title']?.toString() : null)?.trim() ?? '';

Future<void> _deleteQuietly(String? path) async {
  try {
    if (path != null) await File(path).delete();
  } catch (_) {}
}

/// Ejecuta [job] con un dialogo de espera (navigator raiz).
Future<T> _busy<T>(
  BuildContext context,
  NavigatorState nav,
  String text,
  Future<T> Function() job,
) async {
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(width: 20),
            Text(text),
          ],
        ),
      ),
    ),
  );
  try {
    return await job();
  } finally {
    nav.pop();
  }
}

/// Fichero de audio de [song]. [temp] indica que lo creamos aqui y hay que
/// borrarlo al acabar.
///
/// Cualquier cancion con un fichero en disco se usa tal cual. No basta mirar
/// isLocalFile: las entradas de la Maquina del tiempo (estadisticas) conservan
/// audioPath pero no ese indicador, y se intentaban bajar de YouTube.
Future<({String? path, bool temp})> resolveAudioSource(
  BuildContext context,
  NavigatorState nav,
  dynamic song,
) async {
  final local = song is Map ? (song['audioPath']?.toString() ?? '') : '';
  if (local.isNotEmpty && await File(local).exists()) {
    return (path: local, temp: false);
  }
  if (song is! Map || !context.mounted) return (path: null, temp: false);

  final progress = ValueNotifier<double?>(null);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => AlertDialog(
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, p, __) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 3, value: p),
              ),
              const SizedBox(width: 20),
              Text(
                p == null
                    ? 'Descargando, un momento...'
                    : 'Descargando, un momento... ${(p * 100).round()}%',
              ),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    void onProgress(double p) => progress.value = p.clamp(0.0, 1.0);
    final audioUrl = song['audioUrl']?.toString() ?? '';
    if (song['isPodcastEpisode'] == true && audioUrl.isNotEmpty) {
      // Episodio de podcast (p. ej. desde la Maquina del tiempo): su ytid es
      // una clave interna, no un video; se baja la URL del audio.
      final tmp = await getTemporaryDirectory();
      final file = File('${tmp.path}/ringtone_podcast_src');
      final ok = await downloadUriChunked(
        Uri.parse(audioUrl),
        file,
        onProgress: onProgress,
      );
      return (path: ok ? file.path : null, temp: true);
    }
    final path = await downloadRawAudioToTemp(song, onProgress: onProgress);
    return (path: path, temp: true);
  } finally {
    nav.pop(); // cierra el dialogo de espera (mismo navigator raiz)
    progress.dispose();
  }
}
