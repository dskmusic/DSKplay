import 'dart:math';

import 'package:dskplay/main.dart' show audioHandler;
import 'package:dskplay/utilities/formatter.dart';

// Palabras que solo marcan otra version de la misma cancion.
final _versionNoise = RegExp(
  r'\b(remaster(ed)?|live|version|edit|mono|stereo|deluxe|bonus|single|'
  r'radio|original|album|explicit|\d{4})\b',
);

String _songKey(Map song) {
  final title = formatSongTitle(song['title']?.toString() ?? '')
      .toLowerCase()
      .replaceAll(_versionNoise, '')
      .replaceAll(RegExp('[^a-z0-9]+'), '');
  final artist = (song['artist']?.toString() ?? '').toLowerCase().replaceAll(
    RegExp('[^a-z0-9]+'),
    '',
  );
  return '$artist:$title';
}

/// Quita duplicados por ytid y por titulo parecido (remasters, lives...),
/// y devuelve la lista mezclada de forma uniforme (Fisher-Yates).
/// [keep] (la cancion que suena ahora) nunca se descarta.
List<Map> shuffleUnique(Iterable songs, {Map? keep}) {
  final seenIds = <String>{};
  final seenKeys = <String>{};
  final unique = <Map>[];
  if (keep != null) {
    seenIds.add(keep['ytid']?.toString() ?? '');
    seenKeys.add(_songKey(keep));
  }
  for (final song in songs.whereType<Map>()) {
    if (identical(song, keep)) {
      unique.add(song);
      continue;
    }
    final id = song['ytid']?.toString() ?? '';
    if (id.isEmpty || !seenIds.add(id)) continue;
    final key = _songKey(song);
    // Titulo vacio tras limpiar: no se usa como clave, solo cuenta el ytid.
    if (!key.endsWith(':') && !seenKeys.add(key)) continue;
    unique.add(song);
  }
  return unique..shuffle(Random.secure());
}

Future<void> shuffleAndPlay(Iterable songs) async {
  final shuffled = shuffleUnique(songs);
  if (shuffled.isEmpty) return;
  await audioHandler.addPlaylistToQueue(
    shuffled,
    replace: true,
    startIndex: 0,
  );
}
