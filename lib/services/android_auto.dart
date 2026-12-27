/// Ramas de Android Auto para emisoras, podcasts y listas.
library;

import 'package:audio_service/audio_service.dart';
import 'package:dskplay/database/radio_stations.db.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/models/podcast_model.dart';
import 'package:dskplay/models/radio_model.dart';
import 'package:dskplay/services/audio_service.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/services/playlists_manager.dart';
import 'package:dskplay/services/podcast_feed_service.dart';
import 'package:dskplay/services/podcast_manager.dart';

const autoRadios = 'auto:radios';
const autoPodcasts = 'auto:podcasts';
const autoPlaylists = 'auto:playlists';
const _radio = 'auto:radio:';
const _podcast = 'auto:podcast:';
const _episode = 'auto:episode:';
const _playlist = 'auto:playlist:';
const _song = 'auto:song:';
// Separa dos partes dentro de un mismo id.
const _sep = '\u0001';
// Un coche no es sitio para recorrer cientos de filas.
const _maxRows = 100;

// Lo ultimo listado: al tocar una fila hay que poder recuperar el episodio sin
// volver a bajar el feed.
final Map<String, ({PodcastEpisode episode, String podcast})> _episodes = {};

MediaItem _folder(String id, String title) => MediaItem(
  id: id,
  title: title,
  playable: false,
  extras: const {'isBrowsable': true},
);

// Android Auto no puede leer assets ni data URIs.
Uri? _art(Object? image) {
  final text = image?.toString() ?? '';
  return text.startsWith('http') ? Uri.tryParse(text) : null;
}

List<MediaItem> autoRootFolders() => [
  _folder(autoRadios, appL10n.radioStations),
  _folder(autoPodcasts, appL10n.podcasts),
  _folder(autoPlaylists, appL10n.playlists),
];

List<RadioStation> _stations() {
  final hidden = userHiddenRadioStationIds.value;
  final byId = {
    for (final s in userCustomRadioStations.value) s.id: s,
    for (final s in radioStationsDB)
      if (!hidden.contains(s.id)) s.id: s,
  };
  final ids = applyRadioStationOrder(byId.keys.toList());
  return [
    for (final id in ids) withRadioOverride(byId[id]!),
  ];
}

/// Listas propias (tambien las de carpetas) y las marcadas como favoritas.
List<Map> _playlists() {
  final byId = <String, Map>{};
  for (final playlist in [
    ...userCustomPlaylists.value,
    for (final folder in userPlaylistFolders.value)
      ...(folder['playlists'] as List? ?? const []).whereType<Map>(),
    ...userLikedPlaylists.value,
  ]) {
    final id = playlist['ytid']?.toString();
    if (id != null) byId.putIfAbsent(id, () => playlist);
  }
  return byId.values.toList();
}

Future<Map?> _playlistWithSongs(String id) async {
  for (final playlist in _playlists()) {
    if (playlist['ytid']?.toString() != id) continue;
    if ((playlist['list'] as List?)?.isNotEmpty ?? false) return playlist;
  }
  return getPlaylistInfoForWidget(id);
}

/// Null si [parentId] no es una de estas ramas.
Future<List<MediaItem>?> autoChildren(String parentId) async {
  if (parentId == autoRadios) {
    return [
      for (final s in _stations())
        MediaItem(
          id: '$_radio${s.id}',
          title: s.name,
          artist: s.genre,
          artUri: _art(s.image),
          playable: true,
        ),
    ];
  }

  if (parentId == autoPodcasts) {
    return [
      for (final p in podcastManager.subscriptions.value)
        _folder('$_podcast${p.id}', p.title).copyWith(artUri: _art(p.image)),
    ];
  }

  if (parentId.startsWith(_podcast)) {
    final id = parentId.substring(_podcast.length);
    final matches = podcastManager.subscriptions.value.where((p) => p.id == id);
    if (matches.isEmpty) return [];
    final feed = await fetchPodcastFeed(matches.first.feedUrl);
    if (feed == null) return [];
    final episodes = [...feed.episodes]
      ..sort(
        (a, b) =>
            (b.pubDate ?? DateTime(0)).compareTo(a.pubDate ?? DateTime(0)),
      );
    return [
      for (final e in episodes.take(_maxRows))
        () {
          _episodes[e.key] = (episode: e, podcast: feed.podcast.title);
          return MediaItem(
            id: '$_episode${e.key}',
            title: e.title,
            artist: feed.podcast.title,
            artUri: _art(e.image),
            playable: true,
          );
        }(),
    ];
  }

  if (parentId == autoPlaylists) {
    return [
      for (final p in _playlists())
        _folder(
          '$_playlist${p['ytid']}',
          p['title']?.toString() ?? '',
        ).copyWith(artUri: _art(p['image'])),
    ];
  }

  if (parentId.startsWith(_playlist)) {
    final id = parentId.substring(_playlist.length);
    final songs = (await _playlistWithSongs(id))?['list'] as List? ?? const [];
    return [
      for (var i = 0; i < songs.length && i < _maxRows; i++)
        MediaItem(
          id: '$_song$id$_sep$i',
          title: (songs[i] as Map)['title']?.toString() ?? '',
          artist: (songs[i] as Map)['artist']?.toString(),
          artUri: _art((songs[i] as Map)['lowResImage']),
          playable: true,
        ),
    ];
  }

  return null;
}

/// True si [mediaId] era de estas ramas (aunque ya no exista).
Future<bool> autoPlay(DskPlayAudioHandler handler, String mediaId) async {
  if (mediaId.startsWith(_radio)) {
    final station = findRadioStation(mediaId.substring(_radio.length));
    if (station != null) {
      await handler.playRadioStream(
        id: station.id,
        name: station.name,
        streamUrl: station.streamUrl,
        image: station.image,
        genre: station.genre,
      );
    }
    return true;
  }

  if (mediaId.startsWith(_episode)) {
    final entry = _episodes[mediaId.substring(_episode.length)];
    if (entry != null) {
      await handler.playPodcastEpisode(
        entry.episode,
        podcastTitle: entry.podcast,
        localPath:
            podcastManager.getDownloadedEpisode(entry.episode.key)?['audioPath']
                as String?,
      );
    }
    return true;
  }

  if (mediaId.startsWith(_song)) {
    final parts = mediaId.substring(_song.length).split(_sep);
    final playlist = await _playlistWithSongs(parts.first);
    final index = int.tryParse(parts.last);
    if (playlist != null && index != null) {
      await handler.playPlaylistSong(playlist: playlist, songIndex: index);
    }
    return true;
  }

  return false;
}
