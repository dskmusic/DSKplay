import 'dart:async';
import 'dart:convert';

import 'package:dskplay/services/data_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;

/// Separa el `StreamTitle` de una emisora ("Artista - Titulo"). Null si no
/// trae nada util; `artist` null si no viene separado.
({String? artist, String title})? parseIcyTitle(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.replaceAll('-', '').trim().isEmpty) return null;
  final cut = text.indexOf(' - ');
  if (cut <= 0) return (artist: null, title: text);
  return (
    artist: text.substring(0, cut).trim(),
    title: text.substring(cut + 3).trim(),
  );
}

String _plain(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), '')
    .replaceAll(RegExp(r'[^a-z0-9\u00c0-\u024f]+'), ' ')
    .trim();

/// Caratula de la cancion en iTunes (sin clave), o null si no hay una fiable.
Future<String?> fetchRadioCover(String artist, String title) async {
  final wanted = _plain(artist);
  final uri = Uri.https('itunes.apple.com', '/search', {
    'term': '$wanted ${_plain(title)}',
    'entity': 'song',
    'limit': '5',
  });
  final response = await http.get(uri).timeout(const Duration(seconds: 8));
  if (response.statusCode != 200) return null;

  final results = (jsonDecode(response.body) as Map)['results'] as List? ?? [];
  for (final result in results.whereType<Map>()) {
    // El buscador devuelve algo casi siempre: sin coincidir el artista, mejor
    // dejar el logo de la emisora que ensenar la portada de otro.
    final found = _plain(result['artistName']?.toString() ?? '');
    if (found.isEmpty || wanted.isEmpty) continue;
    if (found.contains(wanted) || wanted.contains(found)) {
      return result['artworkUrl100']?.toString().replaceAll(
        '100x100bb',
        '600x600bb',
      );
    }
  }
  return null;
}

const _storageKey = 'radioSongHistory';
const _maxPerStation = 50;

/// Canciones que la app ha oido anunciar a la emisora, la mas reciente primero.
/// Solo se apunta lo que suena mientras la app esta reproduciendola.
List<Map> radioSongHistory(String stationId) {
  final all = Hive.box('user').get(_storageKey) as Map?;
  return List<Map>.from(all?[stationId] as List? ?? const []);
}

void addRadioSongToHistory(String stationId, String? artist, String title) {
  final songs = radioSongHistory(stationId);
  // La emisora repite el titulo al reconectar.
  if (songs.isNotEmpty &&
      songs.first['title'] == title &&
      songs.first['artist'] == artist) {
    return;
  }
  songs.insert(0, {
    'artist': artist,
    'title': title,
    'at': DateTime.now().millisecondsSinceEpoch,
  });
  final all = Map<dynamic, dynamic>.from(
    Hive.box('user').get(_storageKey) as Map? ?? {},
  );
  all[stationId] = songs.take(_maxPerStation).toList();
  unawaited(addOrUpdateData<Map>('user', _storageKey, all));
}

const _favoritesKey = 'radioSongFavorites';

/// Sube con cada cambio de favoritas, para repintar quien las muestre.
final radioFavoritesRevision = ValueNotifier<int>(0);

/// Favoritas de la emisora. Van aparte del historial: no caducan.
List<Map> radioSongFavorites(String stationId) {
  final all = Hive.box('user').get(_favoritesKey) as Map?;
  return List<Map>.from(all?[stationId] as List? ?? const []);
}

bool _sameSong(Map song, String? artist, String title) =>
    song['artist'] == artist && song['title'] == title;

bool isRadioSongFavorite(String stationId, String? artist, String title) =>
    radioSongFavorites(stationId).any((s) => _sameSong(s, artist, title));

void setRadioSongFavorite(
  String stationId,
  String? artist,
  String title, {
  required bool favorite,
}) {
  final songs = radioSongFavorites(stationId)
    ..removeWhere((s) => _sameSong(s, artist, title));
  if (favorite) {
    songs.insert(0, {
      'artist': artist,
      'title': title,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
  }
  final all = Map<dynamic, dynamic>.from(
    Hive.box('user').get(_favoritesKey) as Map? ?? {},
  );
  all[stationId] = songs;
  unawaited(addOrUpdateData<Map>('user', _favoritesKey, all));
  radioFavoritesRevision.value++;
}
