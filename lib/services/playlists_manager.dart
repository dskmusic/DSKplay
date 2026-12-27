/*
 *     Copyright (C) 2026 Víctor Castilla
 *
 *     DSK Play is free software: you can redistribute it and/or modify
 *     it under the terms of the GNU General Public License as published by
 *     the Free Software Foundation, either version 3 of the License, or
 *     (at your option) any later version.
 *
 *     DSK Play is distributed in the hope that it will be useful,
 *     but WITHOUT ANY WARRANTY; without even the implied warranty of
 *     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 *     GNU General Public License for more details.
 *
 *     You should have received a copy of the GNU General Public License
 *     along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 *
 *     For more information about DSK Play, including how to contribute,
 *     please visit: https://dskmusic.com or https://github.com/dskmusic
 */

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dskplay/database/albums.db.dart';
import 'package:dskplay/database/playlists.db.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/main.dart' show logger;
import 'package:dskplay/models/podcast_model.dart';
import 'package:dskplay/services/artist_service.dart';
import 'package:dskplay/services/data_manager.dart';
import 'package:dskplay/services/io_service.dart';
import 'package:dskplay/services/newpipe.dart';
import 'package:dskplay/services/playlist_download_service.dart';
import 'package:dskplay/services/podcast_manager.dart';
import 'package:dskplay/services/proxy_manager.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/utilities/app_utils.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/utilities/formatter.dart';
import 'package:dskplay/utilities/playlist_utils.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:hive/hive.dart';

List<Map> playlists = [...playlistsDB, ...albumsDB];
final userPlaylists = ValueNotifier<List<String>>(
  List<String>.from(Hive.box('user').get('playlists', defaultValue: [])),
);
final userCustomPlaylists = ValueNotifier<List<Map>>(
  List<Map>.from(Hive.box('user').get('customPlaylists', defaultValue: [])),
);
final userLikedPlaylists = ValueNotifier<List<Map>>(
  List<Map>.from(Hive.box('user').get('likedPlaylists', defaultValue: [])),
);
final userPlaylistFolders = ValueNotifier<List<Map>>(
  List<Map>.from(Hive.box('user').get('playlistFolders', defaultValue: [])),
);
final pinnedPlaylistIds = ValueNotifier<List<String>>(
  List<String>.from(
    Hive.box('user').get('pinnedPlaylistIds', defaultValue: <String>[]),
  ),
);
final onlinePlaylists = ValueNotifier<List<Map>>([]);

/// Builds the full exportable data map: user-created playlists plus every
/// piece of podcast state ([PodcastManager]'s subscriptions, listened
/// episodes, pinned podcasts and listening-time stats). Kept as a plain
/// `Map` (rather than a single `List` like the old playlists-only export)
/// so [importUserDataFromFile] can tell the two file formats apart.
Map<String, dynamic> _buildExportableUserData() {
  return {
    'customPlaylists': userCustomPlaylists.value,
    'podcastSubscriptions': podcastManager.subscriptions.value
        .map((p) => p.toMap())
        .toList(),
    'listenedPodcastEpisodes': podcastManager.listenedEpisodeKeys.value,
    'pinnedPodcastIds': podcastManager.pinnedPodcastIds.value,
    'podcastListenedSecondsByPodcast':
        podcastManager.listenedSecondsByPodcast.value,
    'podcastListenedSecondsByMonth':
        podcastManager.listenedSecondsByMonth.value,
    'podcastListenedSecondsByDay': podcastManager.listenedSecondsByDay.value,
  };
}

/// Exports every user-created playlist and all podcast data (subscriptions,
/// listened episodes, pinned podcasts, listening stats) to a single JSON
/// file the user picks a folder for. Non-destructive on import: see
/// [importUserDataFromFile].
Future<({String message, bool success})> exportUserDataToFile(
  BuildContext context,
) async {
  final hasPlaylists = userCustomPlaylists.value.isNotEmpty;
  final hasPodcasts = podcastManager.subscriptions.value.isNotEmpty;
  if (!hasPlaylists && !hasPodcasts) {
    return (message: context.l10n!.noCustomPlaylists, success: false);
  }

  await ensureExportStoragePermission();
  final dirPath = await FilePicker.getDirectoryPath();
  if (dirPath == null) {
    return (message: '${context.l10n!.chooseBackupDir}!', success: false);
  }

  try {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final file = File('$dirPath/dskplay_data_$timestamp.json');
    await file.writeAsString(json.encode(_buildExportableUserData()));
    return (message: '${context.l10n!.backedupSuccess}!', success: true);
  } catch (e, stackTrace) {
    logger.log('Error exporting user data', error: e, stackTrace: stackTrace);
    return (message: '${context.l10n!.backupError}: $e', success: false);
  }
}

/// Merges [incomingPlaylists] into [userCustomPlaylists], skipping any that
/// already exist (same logic the old playlists-only import used). Returns
/// how many were actually added.
int _mergeIncomingPlaylists(List incomingPlaylistsRaw) {
  final incomingPlaylists = incomingPlaylistsRaw
      .whereType<Map>()
      .map(Map<String, dynamic>.from)
      .toList();
  final updatedPlaylists = List<Map>.from(userCustomPlaylists.value);
  var addedCount = 0;

  for (final playlist in incomingPlaylists) {
    final songs = playlist['list'] as List? ?? [];
    final incomingYtids = songs
        .map((s) => s is Map ? s['ytid']?.toString() : null)
        .whereType<String>()
        .toList();

    if (PlaylistUtils.playlistExists(
      playlist,
      incomingYtids,
      updatedPlaylists,
    )) {
      continue;
    }

    playlist['ytid'] ??= PlaylistUtils.generateCustomPlaylistId();
    updatedPlaylists.add(playlist);
    addedCount++;
  }

  if (addedCount > 0) {
    userCustomPlaylists.value = updatedPlaylists;
    unawaited(
      addOrUpdateData<List>('user', 'customPlaylists', updatedPlaylists),
    );
  }
  return addedCount;
}

Map<String, int> _intMapFrom(dynamic raw) {
  return (raw as Map? ?? {}).map(
    (key, value) => MapEntry(key.toString(), (value as num).toInt()),
  );
}

/// Merges the podcast section of an imported data file (if present) via
/// [PodcastManager.mergeImportedPodcastData]. Returns how many things were
/// actually added.
Future<int> _mergeIncomingPodcastData(Map decoded) async {
  final podcasts = (decoded['podcastSubscriptions'] as List? ?? [])
      .whereType<Map>()
      .map((m) => Podcast.fromMap(Map<String, dynamic>.from(m)))
      .toList();

  return podcastManager.mergeImportedPodcastData(
    subscriptions: podcasts,
    listenedEpisodeKeys: List<String>.from(
      decoded['listenedPodcastEpisodes'] as List? ?? [],
    ),
    pinnedPodcastIds: List<String>.from(
      decoded['pinnedPodcastIds'] as List? ?? [],
    ),
    listenedSecondsByPodcast: _intMapFrom(
      decoded['podcastListenedSecondsByPodcast'],
    ),
    listenedSecondsByMonth: _intMapFrom(
      decoded['podcastListenedSecondsByMonth'],
    ),
    listenedSecondsByDay: _intMapFrom(decoded['podcastListenedSecondsByDay']),
  );
}

/// Imports a file previously written by [exportUserDataToFile] and merges
/// it into the current app data - never overwrites or removes anything
/// already present, only adds what's missing (duplicate playlists are
/// skipped, podcast subscriptions/listened episodes/pins are unioned, and
/// listening-time stats keep the larger value per day/month/podcast). Also
/// accepts the old playlists-only export format (a plain JSON list) for
/// backwards compatibility.
Future<({String message, bool success})> importUserDataFromFile(
  BuildContext context,
) async {
  final result = await FilePicker.pickFiles();
  final pickedPath = result?.files.firstOrNull?.path;
  if (pickedPath == null) {
    return (message: '${context.l10n!.chooseBackupFiles}!', success: false);
  }

  try {
    final decoded = json.decode(await File(pickedPath).readAsString());
    if (decoded is! List && decoded is! Map) {
      return (message: context.l10n!.restoreError, success: false);
    }

    final playlistsRaw = decoded is List
        ? decoded
        : (decoded as Map)['customPlaylists'] as List? ?? [];
    final addedPlaylists = _mergeIncomingPlaylists(playlistsRaw);

    final addedPodcastThings = decoded is Map
        ? await _mergeIncomingPodcastData(decoded)
        : 0;

    return (
      message: (addedPlaylists > 0 || addedPodcastThings > 0)
          ? '${context.l10n!.restoredSuccess}!'
          : context.l10n!.playlistAlreadyExists,
      success: true,
    );
  } catch (e, stackTrace) {
    logger.log('Error importing user data', error: e, stackTrace: stackTrace);
    return (message: '${context.l10n!.restoreError}: $e', success: false);
  }
}

bool isArtistPlaylist(dynamic playlist) =>
    PlaylistUtils.isArtistPlaylist(playlist);

/// Carpetas de un tipo concreto: 'custom' para las de la seccion de listas
/// propias (las de siempre, sin marca) y 'liked' para las de favoritas.
List<Map> playlistFoldersOfKind(String kind) => userPlaylistFolders.value
    .where((folder) => (folder['kind']?.toString() ?? 'custom') == kind)
    .toList();

/// ytids que ya viven dentro de una carpeta de [kind], para no repetirlos en
/// el listado principal de esa seccion.
Set<String> playlistIdsInFolders(String kind) => {
  for (final folder in playlistFoldersOfKind(kind))
    for (final playlist in (folder['playlists'] as List? ?? []))
      if (playlist['ytid'] != null) playlist['ytid'].toString(),
};

List<Map> getLikedPlaylistItems({
  bool includeArtists = false,
  bool includeInFolders = false,
}) {
  final inFolders = includeInFolders
      ? const <String>{}
      : playlistIdsInFolders('liked');
  return userLikedPlaylists.value
      .where((playlist) => includeArtists || !isArtistPlaylist(playlist))
      .where((playlist) => !inFolders.contains(playlist['ytid']?.toString()))
      .toList();
}

List<Map> getLikedArtistItems({bool offlineOnly = false}) {
  final artists = <Map>[];
  for (final playlist in userLikedPlaylists.value.where(isArtistPlaylist)) {
    if (!offlineOnly) {
      artists.add(playlist);
      continue;
    }

    final offlineArtist = _findOfflinePlaylist(
      playlist['ytid']?.toString() ?? '',
    );
    if (offlineArtist != null) {
      artists.add(offlineArtist);
    }
  }
  return artists;
}

/// Reorders one entry within the liked-playlists or liked-artists section of
/// the library (the two views [getLikedPlaylistItems]/[getLikedArtistItems]
/// filter out of the same underlying [userLikedPlaylists] list). [newIndex]
/// is the target position within that filtered view, not the full list -
/// other-type entries keep their existing relative order around it.
void reorderLikedLibraryItem(
  String ytid,
  int newIndex, {
  required bool isArtist,
}) {
  final inFolders = isArtist
      ? const <String>{}
      : playlistIdsInFolders('liked');
  final full = List<Map>.from(userLikedPlaylists.value);
  final matchingIndices = <int>[
    for (var i = 0; i < full.length; i++)
      if (isArtistPlaylist(full[i]) == isArtist &&
          !inFolders.contains(full[i]['ytid']?.toString()))
        i,
  ];
  final subList = [for (final i in matchingIndices) full[i]];

  final oldIndex = subList.indexWhere((p) => p['ytid']?.toString() == ytid);
  if (oldIndex == -1) return;

  final target = newIndex.clamp(0, subList.length - 1);
  final item = subList.removeAt(oldIndex);
  subList.insert(target, item);

  for (var i = 0; i < matchingIndices.length; i++) {
    full[matchingIndices[i]] = subList[i];
  }

  userLikedPlaylists.value = full;
  unawaited(addOrUpdateData<List>('user', 'likedPlaylists', full));
}

/// Reorders one entry within the library's custom-playlists section. Like
/// [reorderLikedLibraryItem], [newIndex] is the position inside the filtered
/// view ([getPlaylistsNotInFolders]) - playlists kept inside folders stay
/// where they are in the underlying [userCustomPlaylists] list.
void reorderCustomPlaylist(String ytid, int newIndex) {
  final playlistsInFolders = <String>{
    for (final folder in userPlaylistFolders.value)
      for (final playlist in (folder['playlists'] as List? ?? []))
        if (playlist['ytid'] != null) playlist['ytid'].toString(),
  };

  final full = List<Map>.from(userCustomPlaylists.value);
  final matchingIndices = <int>[
    for (var i = 0; i < full.length; i++)
      if (!playlistsInFolders.contains(full[i]['ytid']?.toString())) i,
  ];
  final subList = [for (final i in matchingIndices) full[i]];

  final oldIndex = subList.indexWhere((p) => p['ytid']?.toString() == ytid);
  if (oldIndex == -1) return;

  final target = newIndex.clamp(0, subList.length - 1);
  subList.insert(target, subList.removeAt(oldIndex));

  for (var i = 0; i < matchingIndices.length; i++) {
    full[matchingIndices[i]] = subList[i];
  }

  userCustomPlaylists.value = full;
  unawaited(addOrUpdateData<List>('user', 'customPlaylists', full));
}

void reloadPlaylistLibraryStateFromStorage() {
  final userBox = Hive.box('user');
  userPlaylists.value = List<String>.from(
    userBox.get('playlists', defaultValue: []),
  );
  userCustomPlaylists.value = List<Map>.from(
    userBox.get('customPlaylists', defaultValue: []),
  );
  userLikedPlaylists.value = List<Map>.from(
    userBox.get('likedPlaylists', defaultValue: []),
  );
  userPlaylistFolders.value = List<Map>.from(
    userBox.get('playlistFolders', defaultValue: []),
  );
  pinnedPlaylistIds.value = List<String>.from(
    userBox.get('pinnedPlaylistIds', defaultValue: <String>[]),
  );
}

void _updateOnlineCache(Map? p) {
  if (p != null && !onlinePlaylists.value.any((x) => x['ytid'] == p['ytid'])) {
    onlinePlaylists.value = [...onlinePlaylists.value, p];
  }
}

Map? _searchAppPlaylistsById(String id) {
  for (final p in userCustomPlaylists.value) {
    if (p['ytid']?.toString() == id) return p;
  }
  for (final f in userPlaylistFolders.value) {
    for (final p in (f['playlists'] as List? ?? [])) {
      if (p['ytid']?.toString() == id) return p as Map;
    }
  }
  for (final p in userLikedPlaylists.value) {
    if (p['ytid']?.toString() == id) return p;
  }
  for (final p in onlinePlaylists.value) {
    if (p['ytid']?.toString() == id) return p;
  }
  for (final p in offlinePlaylistService.offlinePlaylists.value) {
    if (p['ytid']?.toString() == id) return p as Map;
  }
  for (final p in playlists) {
    if (p['ytid']?.toString() == id) return p;
  }
  return null;
}

List<Map> resolvePinnedPlaylists(List<String> ids) {
  if (ids.isEmpty) return [];
  final result = <Map>[];
  for (final id in ids) {
    final match = _searchAppPlaylistsById(id);
    if (match != null) result.add(match);
  }
  return result;
}

const pinnedPlaylistsLimit = 5;

var _playlistLikeUpdateToken = 0;
final _latestPlaylistLikeUpdateTokens = <String, int>{};

Future<List<dynamic>> getUserPlaylists() async {
  final futures = userPlaylists.value.map((playlistID) async {
    try {
      final plist = await NewPipe.playlist(playlistID);
      return {
        'ytid': plist.id,
        'title': plist.title,
        'image': null,
        'source': 'user-youtube',
        'list': [],
      };
    } catch (e, stackTrace) {
      logger.log(
        'Error occurred while fetching the playlist:',
        error: e,
        stackTrace: stackTrace,
      );
      return {
        'ytid': playlistID,
        'title': appL10n.uiFailedPlaylist,
        'image': null,
        'source': 'user-youtube',
        'list': [],
      };
    }
  });

  final results = await Future.wait(futures);
  for (final result in results) {
    _updateOnlineCache(result);
  }
  return results.toList();
}

Future<String> addUserPlaylist(String input, BuildContext context) async {
  String? playlistId = input;

  if (input.startsWith('http://') || input.startsWith('https://')) {
    playlistId = extractYoutubePlaylistId(input);

    if (playlistId == null) {
      return '${context.l10n!.notYTlist}!';
    }
  }

  try {
    if (playlistExistsAnywhere(playlistId)) {
      return '${context.l10n!.playlistAlreadyExists}!';
    }

    final playlist = await NewPipe.playlist(playlistId);
    if (playlist.title.isEmpty) {
      return '${context.l10n!.invalidYouTubePlaylist}!';
    }

    userPlaylists.value = [...userPlaylists.value, playlistId];
    unawaited(addOrUpdateData<List>('user', 'playlists', userPlaylists.value));
    return '${context.l10n!.addedSuccess}!';
  } catch (e, stackTrace) {
    logger.log('Error adding user playlist', error: e, stackTrace: stackTrace);
    return '${context.l10n!.error}: $e';
  }
}

(String message, String playlistId) createCustomPlaylist(
  String playlistName,
  String? image,
  BuildContext context,
) {
  final newPlaylistId = PlaylistUtils.generateCustomPlaylistId();
  final creationTime = DateTime.now().millisecondsSinceEpoch;
  final customPlaylist = {
    'ytid': newPlaylistId,
    'title': playlistName,
    'source': 'user-created',
    if (image != null) 'image': image,
    'list': [],
    'createdAt': creationTime,
  };
  userCustomPlaylists.value = [...userCustomPlaylists.value, customPlaylist];
  unawaited(
    addOrUpdateData<List>('user', 'customPlaylists', userCustomPlaylists.value),
  );
  return ('${context.l10n!.addedSuccess}!', newPlaylistId);
}

String addSongInCustomPlaylist(
  BuildContext context,
  String playlistId,
  Map song, {
  int? indexToInsert,
}) {
  return switch (addSongToCustomPlaylistById(
    playlistId,
    song,
    indexToInsert: indexToInsert,
  )) {
    AddSongResult.added => context.l10n!.songAdded,
    AddSongResult.duplicate => context.l10n!.songAlreadyInPlaylist,
    AddSongResult.notFound => context.l10n!.error,
  };
}

enum AddSongResult { added, duplicate, notFound }

/// Igual que [addSongInCustomPlaylist] pero sin BuildContext, para quien
/// añade canciones fuera de la UI (importaciones que siguen corriendo con la
/// app cerrada, ver spotify_import_service.dart).
AddSongResult addSongToCustomPlaylistById(
  String playlistId,
  Map song, {
  int? indexToInsert,
}) {
  final found = _findCustomPlaylist(playlistId);
  final customPlaylist = found?.playlist;
  final isFromFolder = found?.isFromFolder ?? false;

  if (customPlaylist != null) {
    final List<dynamic> playlistSongs = customPlaylist['list'];
    if (playlistSongs.any(
      (playlistElement) => playlistElement['ytid'] == song['ytid'],
    )) {
      return AddSongResult.duplicate;
    }
    if (indexToInsert != null) {
      final safeIndex = indexToInsert.clamp(0, playlistSongs.length);
      playlistSongs.insert(safeIndex, song);
    } else {
      playlistSongs.add(song);
    }
    if (isFromFolder) {
      unawaited(
        addOrUpdateData<List>(
          'user',
          'playlistFolders',
          userPlaylistFolders.value,
        ),
      );
    } else {
      unawaited(
        addOrUpdateData<List>(
          'user',
          'customPlaylists',
          userCustomPlaylists.value,
        ),
      );
    }

    offlinePlaylistService.checkAndAutoMarkOffline(customPlaylist);
    return AddSongResult.added;
  } else {
    logger.log('Custom playlist not found for ytid: $playlistId');
    return AddSongResult.notFound;
  }
}

List<Map> getUserCustomPlaylists() {
  return [
    ...userCustomPlaylists.value
        .where((p) => p['source'] == 'user-created')
        .cast<Map>(),
    for (final folder in userPlaylistFolders.value)
      ...(folder['playlists'] as List<dynamic>? ?? [])
          .where((p) => p['source'] == 'user-created')
          .cast<Map>(),
  ];
}

String addSongsInCustomPlaylist(
  BuildContext context,
  String playlistId,
  List<dynamic> songs,
) {
  final found = _findCustomPlaylist(playlistId);
  final customPlaylist = found?.playlist;
  final isFromFolder = found?.isFromFolder ?? false;

  if (customPlaylist != null) {
    final List<dynamic> playlistSongs = customPlaylist['list'];

    final newSongs = <dynamic>[];
    for (final song in songs) {
      final alreadyExists = playlistSongs.any(
        (playlistElement) => playlistElement['ytid'] == song['ytid'],
      );
      if (!alreadyExists) {
        playlistSongs.add(song);
        newSongs.add(song);
      }
    }

    if (newSongs.isNotEmpty) {
      if (isFromFolder) {
        unawaited(
          addOrUpdateData<List>(
            'user',
            'playlistFolders',
            userPlaylistFolders.value,
          ),
        );
      } else {
        unawaited(
          addOrUpdateData<List>(
            'user',
            'customPlaylists',
            userCustomPlaylists.value,
          ),
        );
      }
      offlinePlaylistService.checkAndAutoMarkOffline(customPlaylist);
      return context.l10n!.addedSuccess;
    } else {
      return context.l10n!.songAlreadyInPlaylist;
    }
  } else {
    logger.log('Custom playlist not found for ytid: $playlistId');
    return context.l10n!.error;
  }
}

/// Guarda la lista de canciones donde toque según el origen: lista propia
/// (suelta o dentro de una carpeta), lista que gusta, o la caché de la
/// lista de YouTube. Devuelve false si no se pudo guardar.
bool _persistPlaylistSongs(Map playlist, List playlistSongs) {
  try {
    if (playlist['source'] == 'user-created') {
      final playlistId = playlist['ytid']?.toString();
      final isInFolder =
          playlistId != null &&
          userPlaylistFolders.value.any((folder) {
            final folderPlaylists = folder['playlists'] as List<dynamic>? ?? [];
            return folderPlaylists.any(
              (p) => p['ytid']?.toString() == playlistId,
            );
          });

      if (isInFolder) {
        userPlaylistFolders.value = List<Map>.from(userPlaylistFolders.value);
        unawaited(
          addOrUpdateData<List>(
            'user',
            'playlistFolders',
            userPlaylistFolders.value,
          ),
        );
      } else {
        unawaited(
          addOrUpdateData<List>(
            'user',
            'customPlaylists',
            userCustomPlaylists.value,
          ),
        );
      }
    } else {
      final playlistId = playlist['ytid']?.toString();

      final likedIndex = userLikedPlaylists.value.indexWhere(
        (p) => p['ytid']?.toString() == playlistId,
      );
      if (likedIndex != -1) {
        final updatedLiked = List<Map>.from(userLikedPlaylists.value);
        updatedLiked[likedIndex] = {
          ...updatedLiked[likedIndex],
          'list': playlistSongs,
        };
        userLikedPlaylists.value = updatedLiked;
        unawaited(
          addOrUpdateData<List>(
            'user',
            'likedPlaylists',
            userLikedPlaylists.value,
          ),
        );
      }

      if (playlistId != null && playlistId.isNotEmpty) {
        unawaited(
          addOrUpdateData<List>(
            'cache',
            'playlistSongs$playlistId',
            playlistSongs,
          ),
        );
      }
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error saving playlist changes',
      error: e,
      stackTrace: stackTrace,
    );
    return false;
  }
  return true;
}

/// Mueve una canción dentro de una lista propia. [newIndex] es la posición
/// destino en la misma lista completa que se está mostrando.
bool reorderSongInPlaylist(Map playlist, int oldIndex, int newIndex) {
  try {
    final songs = List<dynamic>.from(playlist['list'] as List? ?? const []);
    if (oldIndex < 0 || oldIndex >= songs.length) return false;
    final target = newIndex.clamp(0, songs.length - 1);
    if (target == oldIndex) return false;
    songs.insert(target, songs.removeAt(oldIndex));
    playlist['list'] = songs;
    return _persistPlaylistSongs(playlist, songs);
  } catch (e, stackTrace) {
    logger.log('Error reordering song', error: e, stackTrace: stackTrace);
    return false;
  }
}

bool removeSongFromPlaylist(
  Map playlist,
  Map songToRemove, {
  int? removeOneAtIndex,
}) {
  try {
    if (playlist['list'] == null) return false;

    final playlistSongs = List<dynamic>.from(playlist['list']);
    if (removeOneAtIndex != null) {
      if (removeOneAtIndex < 0 || removeOneAtIndex >= playlistSongs.length) {
        return false;
      }
      playlistSongs.removeAt(removeOneAtIndex);
    } else {
      final initialLength = playlistSongs.length;
      playlistSongs.removeWhere((song) => song['ytid'] == songToRemove['ytid']);
      if (playlistSongs.length == initialLength) return false;
    }

    playlist['list'] = playlistSongs;

    if (!_persistPlaylistSongs(playlist, playlistSongs)) return false;

    return true;
  } catch (e, stackTrace) {
    logger.log(
      'Error while removing song from playlist: ',
      error: e,
      stackTrace: stackTrace,
    );
    return false;
  }
}

void removeUserPlaylist(String playlistId) {
  final normalizedId = playlistId.trim();
  if (normalizedId.isEmpty) return;

  final updatedPlaylists = List<String>.from(userPlaylists.value)
    ..removeWhere((id) => id == normalizedId);
  userPlaylists.value = updatedPlaylists;

  final foldersChanged = _removePlaylistFromFolders(normalizedId);
  final likedChanged = _removePlaylistFromLikedPlaylists(normalizedId);
  _unpinPlaylist(normalizedId);

  unawaited(addOrUpdateData<List>('user', 'playlists', userPlaylists.value));
  if (foldersChanged) {
    unawaited(
      addOrUpdateData<List>(
        'user',
        'playlistFolders',
        userPlaylistFolders.value,
      ),
    );
  }
  if (likedChanged) {
    unawaited(
      addOrUpdateData<List>('user', 'likedPlaylists', userLikedPlaylists.value),
    );
  }
}

void removeUserPlaylistEntry(Map playlist) {
  final playlistId = playlist['ytid']?.toString().trim() ?? '';
  if (playlistId.isEmpty) return;

  final source = playlist['source']?.toString();
  if (PlaylistUtils.isCustomPlaylist(playlist)) {
    removeUserCustomPlaylist(playlistId);
    return;
  }

  if (source == 'user-youtube') {
    removeUserPlaylist(playlistId);
    return;
  }

  final existsInCustom = userCustomPlaylists.value.any(
    (p) => p['ytid']?.toString() == playlistId,
  );

  if (existsInCustom) {
    removeUserCustomPlaylist(playlistId);
  } else {
    removeUserPlaylist(playlistId);
  }
}

void removeUserCustomPlaylist(dynamic playlist) {
  try {
    final playlistId = (playlist is Map ? playlist['ytid'] : playlist)
        ?.toString()
        .trim();
    if (playlistId == null || playlistId.isEmpty) return;

    final updatedPlaylists = List<Map>.from(userCustomPlaylists.value)
      ..removeWhere((p) => p['ytid']?.toString() == playlistId);
    userCustomPlaylists.value = updatedPlaylists;

    final foldersChanged = _removePlaylistFromFolders(playlistId);
    final likedChanged = _removePlaylistFromLikedPlaylists(playlistId);
    _unpinPlaylist(playlistId);

    unawaited(
      addOrUpdateData<List>(
        'user',
        'customPlaylists',
        userCustomPlaylists.value,
      ),
    );
    if (foldersChanged) {
      unawaited(
        addOrUpdateData<List>(
          'user',
          'playlistFolders',
          userPlaylistFolders.value,
        ),
      );
    }
    if (likedChanged) {
      unawaited(
        addOrUpdateData<List>(
          'user',
          'likedPlaylists',
          userLikedPlaylists.value,
        ),
      );
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error removing custom playlist',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

bool _removePlaylistFromFolders(String playlistId) {
  var changed = false;
  final updatedFolders = List<Map>.from(userPlaylistFolders.value);

  for (final folder in updatedFolders) {
    final folderPlaylists = List<Map>.from(folder['playlists'] ?? []);
    final previousLength = folderPlaylists.length;
    folderPlaylists.removeWhere(
      (playlist) => playlist['ytid']?.toString() == playlistId,
    );

    if (folderPlaylists.length != previousLength) {
      folder['playlists'] = folderPlaylists;
      changed = true;
    }
  }

  if (changed) {
    userPlaylistFolders.value = updatedFolders;
  }

  return changed;
}

bool _removePlaylistFromLikedPlaylists(String playlistId) {
  final updatedLikedPlaylists = _deduplicateLikedPlaylists(
    userLikedPlaylists.value,
  )..removeWhere((playlist) => playlist['ytid']?.toString() == playlistId);

  if (_likedPlaylistIdsAreEqual(
    userLikedPlaylists.value,
    updatedLikedPlaylists,
  )) {
    return false;
  }
  userLikedPlaylists.value = List<Map>.from(updatedLikedPlaylists);
  return true;
}

String createPlaylistFolder(
  String folderName, [
  BuildContext? context,
  String kind = 'custom',
]) {
  if (folderName.trim().isEmpty) {
    return context?.l10n?.enterFolderName ?? appL10n.enterFolderName;
  }

  final exists = playlistFoldersOfKind(kind).any(
    (folder) =>
        folder['name'].toString().toLowerCase() ==
        folderName.trim().toLowerCase(),
  );

  if (exists) {
    return context?.l10n?.folderAlreadyExists ?? appL10n.uiFolderExists;
  }

  final newFolder = {
    'id': DateTime.now().millisecondsSinceEpoch.toString(),
    'name': folderName.trim(),
    'kind': kind,
    'playlists': <Map>[],
    'createdAt': DateTime.now().millisecondsSinceEpoch,
  };

  userPlaylistFolders.value = [...userPlaylistFolders.value, newFolder];
  unawaited(
    addOrUpdateData<List>('user', 'playlistFolders', userPlaylistFolders.value),
  );
  return context?.l10n?.addedSuccess ?? appL10n.addedSuccess;
}

String renamePlaylistFolder(
  String folderId,
  String newName, [
  BuildContext? context,
]) {
  if (newName.trim().isEmpty) {
    return context?.l10n?.enterFolderName ?? appL10n.enterFolderName;
  }

  final updatedFolders = List<Map>.from(userPlaylistFolders.value);
  final folderIndex = updatedFolders.indexWhere((f) => f['id'] == folderId);

  if (folderIndex == -1) {
    return context?.l10n?.error ?? appL10n.uiError;
  }

  final exists = updatedFolders.any(
    (folder) =>
        folder['id'] != folderId &&
        folder['name'].toString().toLowerCase() == newName.trim().toLowerCase(),
  );

  if (exists) {
    return context?.l10n?.folderAlreadyExists ?? appL10n.uiFolderExists;
  }

  updatedFolders[folderIndex]['name'] = newName.trim();
  userPlaylistFolders.value = updatedFolders;

  unawaited(
    addOrUpdateData<List>('user', 'playlistFolders', userPlaylistFolders.value),
  );
  return context?.l10n?.folderUpdated ?? appL10n.folderUpdated;
}

/// Cambia la caratula de la carpeta [folderId]. Una cadena vacia la quita y
/// la fila vuelve al icono de carpeta.
void setPlaylistFolderImage(String folderId, String image) {
  final updatedFolders = List<Map>.from(userPlaylistFolders.value);
  final folderIndex = updatedFolders.indexWhere((f) => f['id'] == folderId);
  if (folderIndex == -1) return;

  if (image.trim().isEmpty) {
    updatedFolders[folderIndex].remove('image');
  } else {
    updatedFolders[folderIndex]['image'] = image.trim();
  }
  userPlaylistFolders.value = updatedFolders;

  unawaited(
    addOrUpdateData<List>('user', 'playlistFolders', userPlaylistFolders.value),
  );
}

/// Carpeta en la que esta guardada una lista, si esta en alguna.
Map? findFolderForPlaylist(String? playlistId, {String? kind}) {
  if (playlistId == null || playlistId.isEmpty) return null;
  for (final folder in userPlaylistFolders.value) {
    if (kind != null && folder['kind'] != kind) continue;
    final playlists = folder['playlists'] as List? ?? const [];
    if (playlists.any((p) => p is Map && p['ytid']?.toString() == playlistId)) {
      return folder;
    }
  }
  return null;
}

/// Ultima cancion escuchada de cada lista: `{idDeLista: ytid}`.
/// ponytail: guarda la cancion, no el segundo exacto; para reanudar dentro de
/// la pista habria que ir persistiendo la posicion cada pocos segundos.
final Map<String, String> _playlistProgress = Map<String, String>.from(
  Hive.box('user').get('playlistProgress', defaultValue: <String, String>{}),
);

void rememberPlaylistProgress(String? playlistId, String? ytid) {
  if (playlistId == null || playlistId.isEmpty) return;
  if (ytid == null || ytid.isEmpty) return;
  if (_playlistProgress[playlistId] == ytid) return;
  _playlistProgress[playlistId] = ytid;
  unawaited(Hive.box('user').put('playlistProgress', _playlistProgress));
}

/// Indice por el que reanudar una lista, o 0 si nunca se escucho (o si la
/// cancion guardada ya no esta en ella).
int resumePlaylistIndex(Map? playlist) {
  final playlistId = playlist?['ytid']?.toString();
  final ytid = playlistId == null ? null : _playlistProgress[playlistId];
  if (ytid == null) return 0;
  final songs = playlist?['list'] as List? ?? const [];
  final index = songs.indexWhere(
    (s) => s is Map && s['ytid']?.toString() == ytid,
  );
  return index < 0 ? 0 : index;
}

/// Mueve [playlist] a la carpeta [folderId] (o la saca, con `null`).
///
/// Con [liked] la lista solo cambia de carpeta: sigue en [userLikedPlaylists] y
/// no se toca ni la seccion de listas propias ni la de anadidas, que es lo que
/// hace falta para las carpetas de favoritas.
String movePlaylistToFolder(
  Map playlist,
  String? folderId,
  BuildContext context, {
  bool liked = false,
}) {
  try {
    final updatedFolders = List<Map>.from(userPlaylistFolders.value);
    final updatedCustomPlaylists = List<Map>.from(userCustomPlaylists.value);
    final updatedYoutubePlaylists = List<String>.from(userPlaylists.value);

    for (final folder in updatedFolders) {
      final folderPlaylists = List<Map>.from(
        folder['playlists'] ?? [],
      )..removeWhere((p) => p['ytid'] != null && p['ytid'] == playlist['ytid']);
      folder['playlists'] = folderPlaylists;
    }

    if (folderId != null) {
      final targetFolder = updatedFolders.firstWhere(
        (folder) => folder['id'] == folderId,
        orElse: () => {},
      );

      if (targetFolder.isNotEmpty) {
        // De una favorita basta con lo que pinta la fila: la copia buena, con
        // sus canciones, se queda en userLikedPlaylists.
        final entry = liked
            ? <String, dynamic>{
                'ytid': playlist['ytid'],
                'title': playlist['title'],
                'image': playlist['image'],
                'source': playlist['source'],
                'isAlbum': playlist['isAlbum'],
              }
            : playlist;
        final folderPlaylists = List<Map>.from(targetFolder['playlists'] ?? [])
          ..add(entry);
        targetFolder['playlists'] = folderPlaylists;

        if (liked) {
          // Nada que quitar: las favoritas se filtran por pertenencia.
        } else if (playlist['source'] == 'user-created') {
          updatedCustomPlaylists.removeWhere(
            (p) => p['ytid'] == playlist['ytid'],
          );
        } else if (playlist['source'] == 'user-youtube') {
          updatedYoutubePlaylists.removeWhere((p) => p == playlist['ytid']);
        }
      } else {
        logger.log(
          'Target folder with id $folderId not found for moving playlist',
        );
        return context.l10n!.error;
      }
    } else if (!liked) {
      if (playlist['source'] == 'user-created') {
        if (!updatedCustomPlaylists.any((p) => p['ytid'] == playlist['ytid'])) {
          updatedCustomPlaylists.add(playlist);
        }
      } else if (playlist['source'] == 'user-youtube') {
        if (!updatedYoutubePlaylists.contains(playlist['ytid'])) {
          updatedYoutubePlaylists.add(playlist['ytid']);
        }
      }
    }

    userPlaylistFolders.value = updatedFolders;
    userCustomPlaylists.value = updatedCustomPlaylists;
    userPlaylists.value = updatedYoutubePlaylists;

    unawaited(
      addOrUpdateData<List>(
        'user',
        'playlistFolders',
        userPlaylistFolders.value,
      ),
    );
    unawaited(
      addOrUpdateData<List>(
        'user',
        'customPlaylists',
        userCustomPlaylists.value,
      ),
    );
    unawaited(addOrUpdateData<List>('user', 'playlists', userPlaylists.value));

    return '${context.l10n!.addedSuccess}!';
  } catch (e, stackTrace) {
    logger.log(
      'Error moving playlist to folder',
      error: e,
      stackTrace: stackTrace,
    );
    return context.l10n!.error;
  }
}

String deletePlaylistFolder(String folderId, [BuildContext? context]) {
  try {
    final updatedFolders = List<Map>.from(userPlaylistFolders.value);
    final folderToDelete = updatedFolders.firstWhere(
      (folder) => folder['id'] == folderId,
      orElse: () => {},
    );

    if (folderToDelete.isNotEmpty) {
      final isLikedFolder =
          (folderToDelete['kind']?.toString() ?? 'custom') == 'liked';
      final folderPlaylists = isLikedFolder
          ? const <Map>[]
          : List<Map>.from(folderToDelete['playlists'] ?? []);
      final updatedCustomPlaylists = List<Map>.from(userCustomPlaylists.value);
      final updatedYoutubePlaylists = List<String>.from(userPlaylists.value);

      for (final playlist in folderPlaylists) {
        if (playlist['source'] == 'user-created') {
          if (playlist['ytid'] != null &&
              !updatedCustomPlaylists.any(
                (p) => p['ytid'] == playlist['ytid'],
              )) {
            updatedCustomPlaylists.add(playlist);
          }
        } else if (playlist['source'] == 'user-youtube') {
          if (playlist['ytid'] != null &&
              !updatedYoutubePlaylists.contains(playlist['ytid'])) {
            updatedYoutubePlaylists.add(playlist['ytid']);
          }
        }
      }

      updatedFolders.removeWhere((folder) => folder['id'] == folderId);

      userPlaylistFolders.value = updatedFolders;
      userCustomPlaylists.value = updatedCustomPlaylists;
      userPlaylists.value = updatedYoutubePlaylists;

      unawaited(
        addOrUpdateData<List>(
          'user',
          'playlistFolders',
          userPlaylistFolders.value,
        ),
      );
      unawaited(
        addOrUpdateData<List>(
          'user',
          'customPlaylists',
          userCustomPlaylists.value,
        ),
      );
      unawaited(
        addOrUpdateData<List>('user', 'playlists', userPlaylists.value),
      );

      return context?.l10n?.folderDeleted ?? appL10n.folderDeleted;
    }
    return context?.l10n?.error ?? appL10n.uiError;
  } catch (e, stackTrace) {
    logger.log(
      'Error deleting playlist folder',
      error: e,
      stackTrace: stackTrace,
    );
    return context?.l10n?.error ?? appL10n.uiError;
  }
}

/// Reordena una carpeta dentro de su propia seccion ([kind]): las del otro
/// tipo se quedan donde estaban en la lista guardada.
void reorderPlaylistFolder(
  String folderId,
  int newIndex, {
  String kind = 'custom',
}) {
  final full = List<Map>.from(userPlaylistFolders.value);
  final matchingIndices = <int>[
    for (var i = 0; i < full.length; i++)
      if ((full[i]['kind']?.toString() ?? 'custom') == kind) i,
  ];
  final subList = [for (final i in matchingIndices) full[i]];

  final oldIndex = subList.indexWhere((f) => f['id']?.toString() == folderId);
  if (oldIndex == -1) return;

  final target = newIndex.clamp(0, subList.length - 1);
  subList.insert(target, subList.removeAt(oldIndex));

  for (var i = 0; i < matchingIndices.length; i++) {
    full[matchingIndices[i]] = subList[i];
  }

  userPlaylistFolders.value = full;
  unawaited(addOrUpdateData<List>('user', 'playlistFolders', full));
}

/// Reordena una lista dentro de la carpeta que la contiene.
void reorderPlaylistInFolder(String folderId, String ytid, int newIndex) {
  final folders = List<Map>.from(userPlaylistFolders.value);
  final folderIndex = folders.indexWhere((f) => f['id']?.toString() == folderId);
  if (folderIndex == -1) return;

  final items = List<Map>.from(folders[folderIndex]['playlists'] ?? []);
  final oldIndex = items.indexWhere((p) => p['ytid']?.toString() == ytid);
  if (oldIndex == -1) return;

  items.insert(newIndex.clamp(0, items.length - 1), items.removeAt(oldIndex));
  folders[folderIndex]['playlists'] = items;

  userPlaylistFolders.value = folders;
  unawaited(addOrUpdateData<List>('user', 'playlistFolders', folders));
}

List<Map> getPlaylistsInFolder(String folderId) {
  try {
    final folder = userPlaylistFolders.value.firstWhere(
      (folder) => folder['id'] == folderId,
      orElse: () => {},
    );
    return List<Map>.from(folder['playlists'] ?? []);
  } catch (e, stackTrace) {
    logger.log(
      'Error getting playlists in folder',
      error: e,
      stackTrace: stackTrace,
    );
    return [];
  }
}

List<Map> getPlaylistsNotInFolders() {
  final playlistsInFolders = <String>{};
  for (final folder in userPlaylistFolders.value) {
    final folderPlaylists = folder['playlists'] as List<dynamic>? ?? [];
    for (final playlist in folderPlaylists) {
      if (playlist['ytid'] != null) {
        playlistsInFolders.add(playlist['ytid']);
      }
    }
  }

  return userCustomPlaylists.value
      .where((playlist) {
        final playlistId = playlist['ytid'];
        return playlistId == null || !playlistsInFolders.contains(playlistId);
      })
      .toList()
      .cast<Map>();
}

/// Terminos con los que se piden sugerencias a YouTube. Se rota uno al azar en
/// cada refresco para que la portada no muestre siempre las mismas listas.
const _suggestionSeeds = [
  'top hits',
  'pop hits',
  'rock classics',
  'indie mix',
  'hip hop essentials',
  'rnb soul mix',
  'electronic dance mix',
  'latin hits',
  'jazz essentials',
  'classical masterpieces',
  'metal anthems',
  'country roads mix',
  'lofi chill beats',
  'workout motivation mix',
  'focus study music',
  'road trip songs',
  'party anthems',
  'acoustic covers',
  'reggae vibes',
  '80s greatest hits',
  '90s throwback',
  '2000s hits',
  'k-pop hits',
  'anime openings',
  'movie soundtracks',
  'sleep relax music',
  'summer vibes',
  'blues legends',
  'punk rock mix',
  'french pop',
  'spanish pop',
  'flamenco esencial',
  'rock en espanol',
  'reggaeton hits',
  'salsa clasica',
  'bachata mix',
  'cumbia mix',
  'tango esencial',
  'bossa nova',
  'samba brasil',
  'afrobeats hits',
  'amapiano mix',
  'italian pop',
  'german pop',
  'nordic pop',
  'balkan hits',
  'arabic hits',
  'bollywood hits',
  'j-pop hits',
  'city pop',
  'mandopop hits',
  'turkish pop',
  'greek hits',
  'celtic folk',
  'gospel classics',
  'soul motown',
  'funk grooves',
  'disco classics',
  'house classics',
  'techno mix',
  'trance classics',
  'drum and bass mix',
  'dubstep mix',
  'synthwave mix',
  'ambient soundscapes',
  'piano covers',
  'guitar instrumental',
  'violin classical',
  'opera arias',
  'film scores epic',
  'video game music',
  'anime lofi',
  'karaoke hits',
  'acapella mix',
  'singer songwriter',
  'folk americana',
  'bluegrass mix',
  'hard rock anthems',
  'progressive rock',
  'psychedelic rock',
  'grunge 90s',
  'emo classics',
  'pop punk hits',
  'alternative rock mix',
  'shoegaze dream pop',
  'post rock',
  'trap hits',
  'drill uk',
  'old school hip hop',
  'jazz rap',
  'chillhop study',
  'meditation music',
  'yoga relax',
  'nature sounds sleep',
  'christmas classics',
  'halloween songs',
  'wedding songs',
  'love ballads',
  'breakup songs',
  'feel good songs',
  'sad songs',
  'rainy day mix',
  'morning coffee jazz',
  'sunset chill',
  'beach party mix',
  'running playlist',
  'gym hardstyle',
  'kids songs',
  'lullabies',
  'oldies 60s',
  'oldies 70s',
  'one hit wonders',
  'viral tiktok songs',
  'billboard hot 100',
  'new music friday',
  'indie folk',
  'country pop hits',
  'latin trap',
  'k-drama ost',
  'lofi hip hop radio',
  'deep focus',
  'instrumental study',
  'jazz piano bar',
];

/// Busca en YouTube listas para la seccion de sugeridas. Devuelve vacio ante
/// cualquier fallo para que la portada caiga en las listas locales.
Future<List<Map>> _fetchSuggestedPlaylists(int playlistsNum) async {
  final seed = (List<String>.from(_suggestionSeeds)..shuffle()).first;
  final cacheKey = 'suggestions_${seed.replaceAll(' ', '_')}';

  final cached = await getData(
    'cache',
    cacheKey,
    cachingDuration: const Duration(days: 1),
  );
  if (cached is List && cached.isNotEmpty) {
    return _pickSuggestions(
      cached.whereType<Map>().map(Map<String, dynamic>.from).toList(),
      playlistsNum,
    );
  }

  try {
    final found = NewPipe.playlistsOf(
      await NewPipe.search(seed, filters: const [SearchFilter.playlists]),
    );
    final mapped = found
        .where((p) => p.id.isNotEmpty && p.title.isNotEmpty)
        .map(
          (p) => <String, dynamic>{
            'ytid': p.id,
            'title': p.title,
            'image': p.thumbnail,
            'source': 'youtube',
            'list': [],
          },
        )
        .toList();
    if (mapped.isEmpty) return [];
    await addOrUpdateData('cache', cacheKey, mapped);
    return _pickSuggestions(mapped, playlistsNum);
  } catch (e, st) {
    logger.log('Error fetching suggested playlists:', error: e, stackTrace: st);
    return [];
  }
}

List<Map> _pickSuggestions(List<Map<String, dynamic>> found, int playlistsNum) {
  final picked = (List<Map<String, dynamic>>.from(found)..shuffle())
      .take(playlistsNum)
      .toList();
  picked.forEach(_updateOnlineCache);
  return picked;
}

Future<List> getPlaylists({
  String? query,
  int? playlistsNum,
  String type = 'all',
}) async {
  if (playlists.isEmpty || (playlistsNum == null && query == null)) {
    logger.log('No playlists available');
    return [];
  }

  if (query != null && playlistsNum == null) {
    final lowercaseQuery = query.toLowerCase();
    final filteredPlaylists = playlists.where((playlist) {
      final title = playlist['title'].toLowerCase();
      final matchesQuery = title.contains(lowercaseQuery);
      final matchesType =
          type == 'all' ||
          (type == 'album' && playlist['isAlbum'] == true) ||
          (type == 'playlist' && playlist['isAlbum'] != true);
      return matchesQuery && matchesType;
    }).toList();

    final searchTerm = type == 'album' ? '$query album' : query;

    late final List<YtPlaylist> searchResultsIterable;
    try {
      searchResultsIterable = NewPipe.playlistsOf(
        await NewPipe.search(
          searchTerm,
          filters: const [SearchFilter.playlists],
        ),
      );
    } catch (e, st) {
      logger.log(
        'Error while searching online songs:',
        error: e,
        stackTrace: st,
      );
      // El proxy ya no es un cliente aparte: se enruta el extractor nativo y
      // se repite la misma busqueda.
      if (useProxy.value && await ProxyManager().useAnyProxy()) {
        try {
          searchResultsIterable = NewPipe.playlistsOf(
            await NewPipe.search(
              searchTerm,
              filters: const [SearchFilter.playlists],
            ),
          );
        } catch (e2, st2) {
          logger.log('Proxy search failed:', error: e2, stackTrace: st2);
          searchResultsIterable = <YtPlaylist>[];
        }
      } else {
        searchResultsIterable = <YtPlaylist>[];
      }
    }

    final existingYtIds = onlinePlaylists.value
        .map((p) => p['ytid'] as String)
        .toSet();

    final newPlaylists = searchResultsIterable
        .map((playlist) {
          final playlistMap = {
            'ytid': playlist.id,
            'title': playlist.title,
            'image': playlist.thumbnail,
            'source': 'youtube',
            'list': [],
          };
          if (!existingYtIds.contains(playlistMap['ytid'])) {
            existingYtIds.add(playlistMap['ytid'].toString());
            return playlistMap;
          }
          return null;
        })
        .whereType<Map<String, dynamic>>()
        .toList();
    onlinePlaylists.value = [...onlinePlaylists.value, ...newPlaylists];
    return filteredPlaylists.isNotEmpty
        ? filteredPlaylists
        : onlinePlaylists.value
              .where((p) => p['title'].toLowerCase().contains(lowercaseQuery))
              .toList();
  }

  if (playlistsNum != null && query == null) {
    final online = await _fetchSuggestedPlaylists(playlistsNum);
    if (online.isNotEmpty) return online;
    final suggestedPlaylists = List<Map>.from(playlists)..shuffle();
    return suggestedPlaylists.take(playlistsNum).toList();
  }

  if (type != 'all') {
    return playlists.where((playlist) {
      return type == 'album'
          ? playlist['isAlbum'] == true
          : playlist['isAlbum'] != true;
    }).toList();
  }

  return playlists;
}

Future<List<Map<String, dynamic>>> searchArtists(
  String query, {
  int limit = 5,
  bool verifiedOnly = true,
}) async {
  return searchVerifiedArtists(query, limit: limit);
}

Future<List<dynamic>> getUserPlaylistsNotInFolders() async {
  final playlistsInFolders = <String>{};
  for (final folder in userPlaylistFolders.value) {
    final folderPlaylists = folder['playlists'] as List<dynamic>? ?? [];
    for (final playlist in folderPlaylists) {
      if (playlist['ytid'] != null && playlist['source'] == 'user-youtube') {
        playlistsInFolders.add(playlist['ytid']);
      }
    }
  }

  final allUserPlaylists = await getUserPlaylists();
  return allUserPlaylists.where((playlist) {
    return !playlistsInFolders.contains(playlist['ytid']);
  }).toList();
}

bool playlistExistsAnywhere(String playlistId) {
  final normalizedId = playlistId.trim();
  if (normalizedId.isEmpty) return false;

  if (userPlaylists.value.any((id) => id == normalizedId)) {
    return true;
  }

  if (userCustomPlaylists.value.any(
    (p) => p['ytid']?.toString() == normalizedId,
  )) {
    return true;
  }

  for (final folder in userPlaylistFolders.value) {
    final folderPlaylists = folder['playlists'] as List<dynamic>? ?? [];
    if (folderPlaylists.any((p) => p['ytid']?.toString() == normalizedId)) {
      return true;
    }
  }

  return false;
}

int findPlaylistIndexByYtId(String ytid) {
  for (var i = 0; i < playlists.length; i++) {
    if (playlists[i]['ytid'] == ytid) {
      return i;
    }
  }
  return -1;
}

Future<Map?> getPlaylistInfoForWidget(
  dynamic id, {
  bool isArtist = false,
  String? artistName,
  String? artistImage,
  String? sourceSongId,
  String? sourceVideoAuthor,
  bool preferredVerified = false,
  bool forceRefresh = false,
}) async {
  if (id == null) return null;
  final normalizedId = id.toString().trim();
  if (normalizedId.isEmpty || normalizedId == 'null') return null;
  if (isArtist) {
    final offlineArtist = _findOfflinePlaylist(normalizedId);
    if (offlineArtist != null && (!forceRefresh || offlineMode.value)) {
      return offlineArtist;
    }
    if (offlineMode.value) return null;

    return getArtistCatalog(
      normalizedId,
      preferredName: artistName,
      preferredImage: artistImage,
      sourceSongId: sourceSongId,
      sourceVideoAuthor: sourceVideoAuthor,
      forceRefresh: forceRefresh,
      preferredVerified: preferredVerified,
    );
  }
  if (normalizedId.startsWith('customId-')) {
    return _findCustomPlaylist(normalizedId)?.playlist;
  }

  final offlinePlaylist = _findOfflinePlaylist(normalizedId);
  if (offlinePlaylist != null) return offlinePlaylist;

  if (isArtistAlbumId(normalizedId)) {
    return getArtistAlbum(normalizedId, forceRefresh: forceRefresh);
  }

  return _fetchYouTubePlaylist(normalizedId);
}

Future<Map<String, dynamic>?> resolveArtistInfoForWidget(
  dynamic id, {
  String? artistName,
  String? artistImage,
  String? sourceSongId,
  String? sourceVideoAuthor,
  bool preferredVerified = false,
}) async {
  if (id == null) return null;
  final normalizedId = id.toString().trim();
  if (normalizedId.isEmpty || normalizedId == 'null') return null;

  final offlineArtist = _findOfflinePlaylist(normalizedId);
  if (offlineArtist != null) {
    return Map<String, dynamic>.from(offlineArtist);
  }
  if (offlineMode.value) return null;

  final artist = await resolveArtist(
    normalizedId,
    preferredName: artistName,
    preferredImage: artistImage,
    sourceSongId: sourceSongId,
    sourceVideoAuthor: sourceVideoAuthor,
    preferredVerified: preferredVerified,
  );

  if (artist == null) {
    logger.log(
      'No official artist channel found for "$normalizedId"'
      '${artistName == null ? '' : ' ($artistName)'}',
    );
    return null;
  }

  return {...artist, 'source': 'youtube-artist', 'isArtist': true, 'list': []};
}

({Map playlist, bool isFromFolder})? _findCustomPlaylist(String playlistId) {
  for (final playlist in userCustomPlaylists.value) {
    if (playlist['ytid'] == playlistId) {
      return (playlist: playlist, isFromFolder: false);
    }
  }
  for (final folder in userPlaylistFolders.value) {
    final folderPlaylists = folder['playlists'] as List<dynamic>? ?? [];
    for (final playlist in folderPlaylists) {
      if (playlist['ytid'] == playlistId) {
        return (playlist: playlist as Map, isFromFolder: true);
      }
    }
  }
  return null;
}

Map? _findOfflinePlaylist(String id) {
  return _findPlaylistById(offlinePlaylistService.offlinePlaylists.value, id);
}

Map? _findPlaylistById(Iterable<dynamic> playlists, String id) {
  for (final playlist in playlists) {
    if (playlist is Map && playlist['ytid']?.toString() == id) {
      return playlist;
    }
  }

  return null;
}

Future<Map?> _fetchYouTubePlaylist(String id) async {
  // 1. Local DB / in-memory caches (no network).
  var playlist = _findPlaylistById(playlists, id);

  // 2. User-added YouTube playlists.
  if (playlist == null) {
    final userPlaylists = await getUserPlaylists();
    playlist = _findPlaylistById(userPlaylists, id);
  }

  // 3. Previously fetched online playlists.
  playlist ??= _findPlaylistById(onlinePlaylists.value, id);

  // 4. Fetch from YouTube as a last resort.
  if (playlist == null) {
    try {
      final ytPlaylist = await NewPipe.playlist(id);
      playlist = {
        'ytid': ytPlaylist.id,
        'title': ytPlaylist.title,
        'image': ytPlaylist.thumbnail,
        'source': 'user-youtube',
        'list': [],
      };
      _updateOnlineCache(playlist);
    } catch (e, stackTrace) {
      logger.log(
        'Failed to fetch playlist info for id $id',
        error: e,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  // 5. Populate the song list if it is absent or empty.
  final list = playlist['list'];
  if (list == null || (list is List && list.isEmpty)) {
    playlist['list'] = await _loadSongsForPlaylist(playlist);
  }

  return playlist;
}

Future<List> _loadSongsForPlaylist(Map playlist) async {
  try {
    final playlistImage = playlist['isAlbum'] == true
        ? playlist['image'] as String?
        : null;
    final songs = await getSongsFromPlaylist(
      playlist['ytid'],
      playlistImage: playlistImage,
    );
    if (!playlists.contains(playlist)) {
      playlists.add(playlist);
    }
    return songs;
  } catch (e, stackTrace) {
    logger.log(
      'Error fetching songs for playlist ${playlist['ytid']}',
      error: e,
      stackTrace: stackTrace,
    );
    return [];
  }
}

Future<List> getSongsFromPlaylist(
  dynamic playlistId, {
  String? playlistImage,
}) async {
  final songList = await getData('cache', 'playlistSongs$playlistId') ?? [];

  if (songList.isEmpty) {
    for (final song in await NewPipe.playlistItems('$playlistId')) {
      songList.add(
        returnSongLayout(songList.length, song, playlistImage: playlistImage),
      );
    }

    unawaited(
      addOrUpdateData<List>('cache', 'playlistSongs$playlistId', songList),
    );
  }

  return songList;
}

Future updatePlaylistList(BuildContext context, String playlistId) async {
  final index = findPlaylistIndexByYtId(playlistId);
  if (index == -1) {
    logger.log('Playlist with id $playlistId not found for update');
    return null;
  }

  try {
    final songList = [];
    for (final song in await NewPipe.playlistItems(playlistId)) {
      songList.add(returnSongLayout(songList.length, song));
    }

    playlists[index]['list'] = songList;
    unawaited(
      addOrUpdateData<List>('cache', 'playlistSongs$playlistId', songList),
    );
    showToast(context, context.l10n!.playlistUpdated);
    return playlists[index];
  } catch (e, stackTrace) {
    logger.log(
      'Error updating playlist list for $playlistId',
      error: e,
      stackTrace: stackTrace,
    );
    return null;
  }
}

Future<void> renameSongInPlaylist(
  dynamic playlistId,
  dynamic songId,
  String newTitle,
  String newArtist,
) async {
  try {
    final found = _findCustomPlaylist(playlistId.toString());
    final playlist = found?.playlist;
    final isFromFolder = found?.isFromFolder ?? false;

    if (playlist != null && playlist['list'] != null) {
      final songIndex = (playlist['list'] as List).indexWhere(
        (song) => song['ytid'] == songId,
      );

      if (songIndex != -1) {
        final updatedSongs = List<dynamic>.from(playlist['list'] as List);
        updatedSongs[songIndex] =
            Map<String, dynamic>.from(updatedSongs[songIndex] as Map)
              ..['title'] = newTitle
              ..['artist'] = newArtist;

        playlist['list'] = updatedSongs;

        if (isFromFolder) {
          userPlaylistFolders.value = List<Map>.from(userPlaylistFolders.value);
          unawaited(
            addOrUpdateData<List>(
              'user',
              'playlistFolders',
              userPlaylistFolders.value,
            ),
          );
        } else {
          final updatedPlaylists = userCustomPlaylists.value
              .map((p) => p['ytid'] == playlistId ? playlist : p)
              .toList();
          userCustomPlaylists.value = updatedPlaylists;
          unawaited(
            addOrUpdateData<List>('user', 'customPlaylists', updatedPlaylists),
          );
        }
      }
    }
  } catch (e, stackTrace) {
    logger.log(
      'Error renaming song in playlist',
      error: e,
      stackTrace: stackTrace,
    );
    rethrow;
  }
}

Future<void> updatePlaylistLikeStatus(
  String playlistId,
  bool add, {
  Map? playlistData,
}) async {
  try {
    final normalizedPlaylistId = playlistId.trim();
    if (normalizedPlaylistId.isEmpty) return;

    final updateToken = ++_playlistLikeUpdateToken;
    _latestPlaylistLikeUpdateTokens[normalizedPlaylistId] = updateToken;

    final playlistToAdd = add
        ? await _resolvePlaylistForLikedStatus(
            normalizedPlaylistId,
            playlistData,
          )
        : null;

    if (_latestPlaylistLikeUpdateTokens[normalizedPlaylistId] != updateToken) {
      return;
    }

    final updatedLikedPlaylists = _deduplicateLikedPlaylists(
      userLikedPlaylists.value,
    );

    if (add) {
      if (playlistToAdd != null &&
          !updatedLikedPlaylists.any(
            (playlist) => playlist['ytid']?.toString() == normalizedPlaylistId,
          )) {
        updatedLikedPlaylists.add(playlistToAdd);
        offlinePlaylistService.checkAndAutoMarkOffline(playlistToAdd);
      }
    } else {
      updatedLikedPlaylists.removeWhere(
        (playlist) => playlist['ytid']?.toString() == normalizedPlaylistId,
      );
    }

    if (_likedPlaylistIdsAreEqual(
      userLikedPlaylists.value,
      updatedLikedPlaylists,
    )) {
      return;
    }

    userLikedPlaylists.value = List<Map>.from(updatedLikedPlaylists);
    unawaited(
      addOrUpdateData<List>('user', 'likedPlaylists', userLikedPlaylists.value),
    );
  } catch (e, stackTrace) {
    logger.log(
      'Error updating playlist like status: ',
      error: e,
      stackTrace: stackTrace,
    );
  }
}

List<Map> _deduplicateLikedPlaylists(Iterable<Map> likedPlaylists) {
  final seenPlaylistIds = <String>{};
  final deduplicatedPlaylists = <Map>[];

  for (final playlist in likedPlaylists) {
    final playlistId = playlist['ytid']?.toString();
    if (playlistId == null || playlistId.isEmpty) {
      deduplicatedPlaylists.add(playlist);
      continue;
    }

    if (seenPlaylistIds.add(playlistId)) {
      deduplicatedPlaylists.add(playlist);
    }
  }

  return deduplicatedPlaylists;
}

bool _likedPlaylistIdsAreEqual(List<Map> previous, List<Map> updated) {
  if (previous.length != updated.length) return false;

  for (var i = 0; i < previous.length; i++) {
    if (previous[i]['ytid']?.toString() != updated[i]['ytid']?.toString()) {
      return false;
    }
  }

  return true;
}

Future<Map?> _resolvePlaylistForLikedStatus(
  String playlistId,
  Map? playlistData,
) async {
  if (playlistData?['ytid']?.toString() == playlistId) {
    return Map<String, dynamic>.from(playlistData!);
  }

  final cachedPlaylist = _searchAppPlaylistsById(playlistId);
  if (cachedPlaylist != null) {
    return Map<String, dynamic>.from(cachedPlaylist);
  }

  final playlistInfo = await getPlaylistInfoForWidget(playlistId);
  return playlistInfo == null ? null : Map<String, dynamic>.from(playlistInfo);
}

bool isPlaylistPinned(String playlistId) =>
    pinnedPlaylistIds.value.contains(playlistId);

bool togglePinnedPlaylist(String playlistId, BuildContext context) {
  final current = List<String>.from(pinnedPlaylistIds.value);
  if (current.contains(playlistId)) {
    current.remove(playlistId);
    pinnedPlaylistIds.value = current;
    unawaited(addOrUpdateData<List>('user', 'pinnedPlaylistIds', current));
    return false;
  }
  if (current.length >= pinnedPlaylistsLimit) {
    return false;
  }
  current.add(playlistId);
  pinnedPlaylistIds.value = current;
  unawaited(addOrUpdateData<List>('user', 'pinnedPlaylistIds', current));
  return true;
}

void _unpinPlaylist(String playlistId) {
  if (!pinnedPlaylistIds.value.contains(playlistId)) return;
  final updated = List<String>.from(pinnedPlaylistIds.value)
    ..remove(playlistId);
  pinnedPlaylistIds.value = updated;
  unawaited(addOrUpdateData<List>('user', 'pinnedPlaylistIds', updated));
}

/// Updates the offline playlist metadata (title, image, source) when a custom
/// playlist is renamed or modified. This ensures the offline playlist section
/// in the library displays the updated information.
Future<void> syncOfflinePlaylistMetadata(Map updatedPlaylist) async {
  final playlistId = updatedPlaylist['ytid']?.toString();
  if (playlistId == null ||
      !offlinePlaylistService.isPlaylistDownloaded(playlistId)) {
    return;
  }

  final offlinePlaylists = List<dynamic>.from(
    offlinePlaylistService.offlinePlaylists.value,
  );
  final offlineIndex = offlinePlaylists.indexWhere(
    (p) => p['ytid']?.toString() == playlistId,
  );

  if (offlineIndex == -1) return;

  // Update the offline playlist with the new metadata
  offlinePlaylists[offlineIndex] = {
    ...offlinePlaylists[offlineIndex],
    'title': updatedPlaylist['title'],
    'image': updatedPlaylist['image'],
    'source': updatedPlaylist['source'],
  };

  // Create a new list to trigger ValueNotifier listeners
  offlinePlaylistService.offlinePlaylists.value = List<dynamic>.from(
    offlinePlaylists,
  );
  unawaited(
    addOrUpdateData<List>('userNoBackup', 'offlinePlaylists', offlinePlaylists),
  );
}
