import 'dart:convert';

import 'package:dskplay/services/lyrics_manager.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:http/http.dart' as http;

/// Traduce letras a espanol. Motor segun [translationEngine]:
/// 0 = automatico (Google y, si falla o no hay red, ML Kit), 1 = solo Google,
/// 2 = solo ML Kit (offline; la primera vez descarga el modelo del idioma).
/// Devuelve null si no se pudo traducir y lanza [LyricsAlreadySpanish] si la
/// letra ya esta en espanol.
class LyricsAlreadySpanish implements Exception {}

// ponytail: cache en memoria por texto original; sin persistir.
final _cache = <String, List<String>>{};

Future<List<String>?> translateLinesToSpanish(List<String> lines) async {
  final key = lines.join('\n');
  final cached = _cache[key];
  if (cached != null) return cached;

  final engine = translationEngine.value;
  List<String>? out;
  if (engine != 2) {
    try {
      out = await _google(lines);
    } on LyricsAlreadySpanish {
      rethrow;
    } catch (_) {
      if (engine == 1) rethrow;
    }
  }
  out ??= await _mlkit(lines);
  if (out != null) _cache[key] = out;
  return out;
}

// ponytail: endpoint no oficial sin clave; si Google lo cambia o bloquea, en
// modo automatico se cae a ML Kit.
Future<List<String>> _google(List<String> lines) async {
  Future<(String, String)> call(String text) async {
    final res = await http
        .post(
          Uri.parse(
            'https://translate.googleapis.com/translate_a/single'
            '?client=gtx&sl=auto&tl=es&dt=t',
          ),
          body: {'q': text},
        )
        .timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as List;
    final translated = (data[0] as List).map((s) => s[0] as String).join();
    return (translated, data[2] as String);
  }

  // Todo de una vez para conservar el contexto.
  final (whole, lang) = await call(lines.join('\n'));
  if (lang.split('-').first == 'es') throw LyricsAlreadySpanish();
  final split = whole.split('\n');
  if (split.length == lines.length) return split;

  // El numero de lineas no cuadra: linea a linea (cada repetida una vez).
  final seen = <String, String>{};
  for (final line in lines) {
    if (line.trim().isEmpty || seen.containsKey(line)) continue;
    seen[line] = (await call(line)).$1.trim();
  }
  return [for (final l in lines) seen[l] ?? l];
}

Future<List<String>?> _mlkit(List<String> lines) async {
  final key = lines.join('\n');
  final sample = key.length > 600 ? key.substring(0, 600) : key;
  final identifier = LanguageIdentifier(confidenceThreshold: 0.4);
  final String code;
  try {
    code = await identifier.identifyLanguage(sample);
  } finally {
    await identifier.close();
  }
  if (code == 'und') return null;
  if (code.split('-').first == 'es') throw LyricsAlreadySpanish();

  final source =
      BCP47Code.fromRawValue(code) ??
      BCP47Code.fromRawValue(code.split('-').first);
  if (source == null) return null;

  final translator = OnDeviceTranslator(
    sourceLanguage: source,
    targetLanguage: TranslateLanguage.spanish,
  );
  try {
    final seen = <String, String>{};
    for (final line in lines) {
      if (line.trim().isEmpty || seen.containsKey(line)) continue;
      seen[line] = await translator.translateText(line);
    }
    return [for (final l in lines) seen[l] ?? l];
  } finally {
    await translator.close();
  }
}

/// Version en espanol de [r] conservando los tiempos. Lanza
/// [LyricsAlreadySpanish] o devuelve null si no se pudo traducir.
Future<LyricsResult?> translateLyricsResult(LyricsResult r) async {
  final synced = r.syncedLines;
  final lines = synced != null
      ? [for (final l in synced) l.text]
      : r.plainText.split('\n');
  final out = await translateLinesToSpanish(lines);
  if (out == null) return null;
  return LyricsResult(
    plainText: out.join('\n'),
    source: r.source,
    syncedLines: synced == null
        ? null
        : [
            for (var i = 0; i < synced.length; i++)
              LyricLine(synced[i].timestamp, out[i]),
          ],
  );
}
