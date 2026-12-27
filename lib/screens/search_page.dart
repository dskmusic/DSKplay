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
import 'dart:math';

import 'package:dskplay/constants/app_constants.dart';
import 'package:dskplay/database/radio_stations.db.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/main.dart';
import 'package:dskplay/models/radio_model.dart';
import 'package:dskplay/screens/bottom_navigation_page.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/services/data_manager.dart';
import 'package:dskplay/services/newpipe.dart';
import 'package:dskplay/services/playlists_manager.dart';
import 'package:dskplay/services/router_service.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/utilities/app_utils.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/utilities/formatter.dart';
import 'package:dskplay/widgets/artist_bar.dart';
import 'package:dskplay/widgets/confirmation_dialog.dart';
import 'package:dskplay/widgets/custom_bar.dart';
import 'package:dskplay/widgets/custom_search_bar.dart';
import 'package:dskplay/widgets/mini_player_bottom_space.dart';
import 'package:dskplay/widgets/playlist_bar.dart';
import 'package:dskplay/widgets/radio_station_card.dart';
import 'package:dskplay/widgets/seasonal_decor.dart';
import 'package:dskplay/widgets/section_title.dart';
import 'package:dskplay/widgets/song_bar.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  _SearchPageState createState() => _SearchPageState();
}

/// Busqueda pedida desde fuera (p. ej. la cancion que suena en la radio).
final ValueNotifier<String?> pendingSearchQuery = ValueNotifier(null);

// Global ValueNotifier for search history to make it reactive
final ValueNotifier<List> searchHistoryNotifier = ValueNotifier<List>(
  Hive.box('user').get('searchHistory', defaultValue: []),
);

// Backward compatibility - keep the global variable for existing code
List get searchHistory => searchHistoryNotifier.value;
set searchHistory(List value) {
  searchHistoryNotifier.value = value;
}

void reloadSearchHistoryFromStorage() {
  searchHistoryNotifier.value = Hive.box(
    'user',
  ).get('searchHistory', defaultValue: []);
}

// Gates URL parsing below to actual YouTube/YT Music links - otherwise a
// plain search query that happens to look like a bare 11-char video id
// would be misdetected as a video paste.
final _youtubeUrlRegex = RegExp(r'(youtube\.com|youtu\.be)');

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _searchBar = TextEditingController();
  final FocusNode _inputNode = FocusNode();
  final ValueNotifier<bool> _fetchingSongs = ValueNotifier(false);
  List<dynamic> _songsSearchResult = [];
  List<Map<String, dynamic>> _artistsSearchResult = [];
  List<dynamic> _albumsSearchResult = [];
  List<dynamic> _playlistsSearchResult = [];
  List<RadioStation> _radioStationsSearchResult = [];
  List<String> _suggestionsList = [];
  Timer? _debounce;
  int _latestSuggestionRequest = 0;
  int _searchRequestId = 0;
  static const _maxHistoryItems = 30;

  /// Query the current results belong to; empty = no search active.
  String _activeQuery = '';

  // null = show all categories
  String? _selectedCategory;

  static const _categoryKeys = ['songs', 'artists', 'albums', 'playlists', 'radio'];

  Future<void> _submitSearch([String? query]) async {
    if (query != null) {
      _searchBar.text = query;
      _searchBar.selection = TextSelection.fromPosition(
        TextPosition(offset: _searchBar.text.length),
      );
    }

    _latestSuggestionRequest++;
    _debounce?.cancel();
    _suggestionsList = [];
    if (mounted) setState(() {});

    await search();
    _inputNode.unfocus();
  }

  @override
  void initState() {
    super.initState();
    pendingSearchQuery.addListener(_runPendingSearch);
    // La pestana puede crearse justo por esa peticion.
    WidgetsBinding.instance.addPostFrameCallback((_) => _runPendingSearch());
  }

  void _runPendingSearch() {
    final query = pendingSearchQuery.value;
    if (query == null || !mounted) return;
    pendingSearchQuery.value = null;
    unawaited(_submitSearch(query));
  }

  @override
  void dispose() {
    pendingSearchQuery.removeListener(_runPendingSearch);
    _searchBar.dispose();
    _inputNode.dispose();
    _fetchingSongs.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> search() async {
    final query = _searchBar.text.trim();
    final requestId = ++_searchRequestId;
    bool isStale() => !mounted || requestId != _searchRequestId;

    if (query.isEmpty) {
      _activeQuery = '';
      _songsSearchResult = [];
      _artistsSearchResult = [];
      _albumsSearchResult = [];
      _playlistsSearchResult = [];
      _radioStationsSearchResult = [];
      _suggestionsList = [];
      _fetchingSongs.value = false;
      if (mounted) setState(() {});
      return;
    }
    _fetchingSongs.value = true;

    // Re-searching an old query moves it back to the top; history is capped.
    final updatedHistory = List.from(searchHistory)
      ..remove(query)
      ..insert(0, query);
    if (updatedHistory.length > _maxHistoryItems) {
      updatedHistory.removeRange(_maxHistoryItems, updatedHistory.length);
    }
    searchHistoryNotifier.value = updatedHistory;
    unawaited(addOrUpdateData<List>('user', 'searchHistory', updatedHistory));

    final needle = query.toLowerCase();
    _activeQuery = query;
    _songsSearchResult = [];
    _artistsSearchResult = [];
    _albumsSearchResult = [];
    _playlistsSearchResult = [];
    // Radio stations are local, so they show up immediately.
    _radioStationsSearchResult = radioStationsDB
        .map(withRadioOverride)
        .where(
          (station) =>
              station.name.toLowerCase().contains(needle) ||
              (station.genre?.toLowerCase().contains(needle) ?? false),
        )
        .toList();
    if (mounted) setState(() {});

    try {
      if (await _handlePastedYoutubeUrl(query)) return;
      if (isStale()) return;

      // One broken source must not block the others.
      Future<List<dynamic>> guard(
        String label,
        Future<List<dynamic>> Function() task,
      ) async {
        try {
          return await task();
        } catch (e, stackTrace) {
          logger.log(
            'Error while searching online $label',
            error: e,
            stackTrace: stackTrace,
          );
          return const [];
        }
      }

      void update(void Function() change) {
        if (isStale()) return;
        change();
        setState(() {});
      }

      // Started once so the songs fallback reuses it without a second request.
      final artistsFuture = guard('artists', () => searchArtists(query));
      final songsFuture = guard('songs', () async {
        final songs = await fetchSongsList(query);
        if (songs.isNotEmpty) return songs;
        final artists = await artistsFuture;
        if (artists.isEmpty) return const [];
        return _fetchSongsForArtist(query, artists.first);
      });

      // Each section appears as soon as its own request finishes.
      await Future.wait([
        artistsFuture.then(
          (v) => update(
            () => _artistsSearchResult = v
                .whereType<Map>()
                .map(Map<String, dynamic>.from)
                .toList(),
          ),
        ),
        songsFuture.then((v) => update(() => _songsSearchResult = v)),
        guard('albums', () => getPlaylists(query: query, type: 'album')).then(
          (v) => update(() => _albumsSearchResult = v),
        ),
        guard(
          'playlists',
          () => getPlaylists(query: query, type: 'playlist'),
        ).then((v) => update(() => _playlistsSearchResult = v)),
      ]);
    } finally {
      if (!isStale()) {
        _fetchingSongs.value = false;
        setState(() {});
      }
    }
  }

  /// If [query] is a pasted YouTube/YT Music link, resolves it directly
  /// (as a playlist if it carries `list=`, otherwise as a single video) and
  /// shows it as a search result instead of running a text search on the
  /// raw URL. Returns whether the query was handled this way.
  Future<bool> _handlePastedYoutubeUrl(String query) async {
    if (!_youtubeUrlRegex.hasMatch(query)) return false;

    final playlistId = PlaylistId.parsePlaylistId(query);
    if (playlistId != null) {
      final playlist = await getPlaylistInfoForWidget(playlistId);
      _songsSearchResult = [];
      _artistsSearchResult = [];
      _albumsSearchResult = [];
      _radioStationsSearchResult = [];
      _playlistsSearchResult = playlist != null ? [playlist] : [];
      return true;
    }

    final songId = getSongId(query);
    if (songId != null) {
      try {
        final song = await getSongDetails(0, songId);
        _songsSearchResult = [song];
      } catch (e, stackTrace) {
        logger.log(
          'Error resolving pasted song URL',
          error: e,
          stackTrace: stackTrace,
        );
        _songsSearchResult = [];
      }
      _artistsSearchResult = [];
      _albumsSearchResult = [];
      _playlistsSearchResult = [];
      _radioStationsSearchResult = [];
      return true;
    }

    return false;
  }

  Future<List<dynamic>> _fetchSongsForArtist(
    String query,
    dynamic artist,
  ) async {
    final artistName = artist['title']?.toString().trim();
    if (artistName == null || artistName.isEmpty) return [];

    final fallbackQueries = <String>{
      if (artistName.toLowerCase() != query.trim().toLowerCase()) artistName,
      '$artistName songs',
      '$artistName music',
    };

    for (final fallbackQuery in fallbackQueries) {
      final songs = await fetchSongsList(fallbackQuery);
      if (songs.isNotEmpty) return songs;
    }

    return [];
  }

  @override
  Widget build(BuildContext context) {
    final primaryColor = Theme.of(context).colorScheme.primary;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) BottomNavigationPage.handleBackPress(context);
      },
      child: Scaffold(
      appBar: AppBar(
          title: SeasonalDecorTrigger(child: Text(context.l10n!.search)),
        ),
      body: SingleChildScrollView(
        padding: commonSingleChildScrollViewPadding,
        child: Column(
          children: <Widget>[
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth > 600;
                final bar = ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isWide ? 600 : double.infinity,
                  ),
                  child: CustomSearchBar(
                    loadingProgressNotifier: _fetchingSongs,
                    controller: _searchBar,
                    focusNode: _inputNode,
                    labelText: '${context.l10n!.search}...',
                    onChanged: (value) {
                      // debounce suggestions to avoid rapid API calls
                      _debounce?.cancel();
                      final query = value;
                      final requestId = ++_latestSuggestionRequest;

                      // Clear suggestions immediately if input is empty
                      // Emptied field: back to history, drop old results.
                      if (query.trim().isEmpty) {
                        search();
                        return;
                      }

                      _debounce = Timer(
                        const Duration(milliseconds: 300),
                        () async {
                          final searchSuggestions = await getSearchSuggestions(
                            query,
                          );

                          if (!mounted ||
                              requestId != _latestSuggestionRequest ||
                              _searchBar.text != query) {
                            return;
                          }

                          _suggestionsList = List<String>.from(
                            searchSuggestions,
                          );
                          if (mounted) setState(() {});
                        },
                      );
                    },
                    onSubmitted: (String value) {
                      _submitSearch();
                    },
                  ),
                );
                if (isWide) {
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [bar],
                  );
                } else {
                  return bar;
                }
              },
            ),

            AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child:
                  (_suggestionsList.isNotEmpty || _activeQuery.isEmpty)
                  ? ValueListenableBuilder<List>(
                      valueListenable: searchHistoryNotifier,
                      builder: (context, searchHistory, _) {
                        final items = _suggestionsList.isEmpty
                            ? searchHistory
                            : _suggestionsList;

                        return Column(
                          key: ValueKey(
                            'history-${_suggestionsList.length}-${_searchBar.text}-${searchHistory.length}',
                          ),
                          children: [
                            for (int index = 0; index < items.length; index++)
                              Builder(
                                builder: (context) {
                                  final query = items[index];
                                  final borderRadius = getItemBorderRadius(
                                    index,
                                    items.length,
                                  );

                                  return CustomBar(
                                    query,
                                    FluentIcons.search_24_regular,
                                    borderRadius: borderRadius,
                                    onTap: () async {
                                      await _submitSearch(query.toString());
                                    },
                                    onLongPress: () async {
                                      final confirm =
                                          await _showConfirmationDialog(
                                            context,
                                          ) ??
                                          false;
                                      if (confirm &&
                                          searchHistory.contains(query)) {
                                        final updatedHistory = List.from(
                                          searchHistory,
                                        )..remove(query);
                                        searchHistoryNotifier.value =
                                            updatedHistory;
                                        unawaited(
                                          addOrUpdateData<List>(
                                            'user',
                                            'searchHistory',
                                            updatedHistory,
                                          ),
                                        );
                                      }
                                    },
                                  );
                                },
                              ),
                          ],
                        );
                      },
                    )
                  : _buildSearchResults(context, primaryColor),
            ),
            const MiniPlayerBottomSpace(),
          ],
        ),
      ),
      ),
    );
  }

  String _categoryLabel(BuildContext context, String key) {
    final l10n = context.l10n!;
    switch (key) {
      case 'songs':
        return l10n.songs;
      case 'artists':
        return l10n.artists;
      case 'albums':
        return l10n.albums;
      case 'playlists':
        return l10n.playlists;
      case 'radio':
        return l10n.radioStations;
      default:
        return key;
    }
  }

  Widget _buildCategoryFilter() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(context.l10n!.all),
                selected: _selectedCategory == null,
                onSelected: (_) => setState(() => _selectedCategory = null),
              ),
            ),
            for (final key in _categoryKeys)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(_categoryLabel(context, key)),
                  selected: _selectedCategory == key,
                  onSelected: (_) => setState(() => _selectedCategory = key),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchResults(BuildContext context, Color primaryColor) {
    final widgets = <Widget>[_buildCategoryFilter()];
    final category = _selectedCategory;

    // Artists section
    if ((category == null || category == 'artists') &&
        _artistsSearchResult.isNotEmpty) {
      widgets.add(
        SectionTitle(
          context.l10n!.artists,
          primaryColor,
          icon: FluentIcons.person_24_filled,
        ),
      );

      final artists = _artistsSearchResult
          .take(category == null ? searchArtistsLimit.value : _artistsSearchResult.length)
          .toList();
      for (var index = 0; index < artists.length; index++) {
        final artist = Map<String, dynamic>.from(artists[index]);
        final artistId =
            artist['ytid']?.toString() ?? artist['title']?.toString() ?? '';
        if (artistId.isEmpty) continue;

        final borderRadius = getItemBorderRadius(index, artists.length);
        widgets.add(
          ArtistBar(
            key: listItemKey('search_artist', index, artist),
            artist: artist,
            borderRadius: borderRadius,
            onTap: () {
              context.push(
                '${NavigationManager.searchPath}/artist/${Uri.encodeComponent(artistId)}',
                extra: artist,
              );
            },
          ),
        );
      }
    }

    // Songs section
    if ((category == null || category == 'songs') &&
        _songsSearchResult.isNotEmpty) {
      widgets.add(
        SectionTitle(
          context.l10n!.songs,
          primaryColor,
          icon: FluentIcons.music_note_1_24_filled,
        ),
      );

      final songsCount = min(_songsSearchResult.length, category == null ? searchSectionLimit.value : 1 << 30);

      for (var index = 0; index < songsCount; index++) {
        final song = _songsSearchResult[index];
        final borderRadius = getItemBorderRadius(index, songsCount);
        widgets.add(
          SongBar(
            song,
            true,
            key: listItemKey('search_song', index, song),
            showMusicDuration: true,
            borderRadius: borderRadius,
            shortcutSongs: _songsSearchResult,
          ),
        );
      }
    }

    // Albums section
    if ((category == null || category == 'albums') &&
        _albumsSearchResult.isNotEmpty) {
      widgets.add(
        SectionTitle(
          context.l10n!.albums,
          primaryColor,
          icon: FluentIcons.album_24_filled,
        ),
      );

      final albumsCount = min(_albumsSearchResult.length, category == null ? searchSectionLimit.value : 1 << 30);

      for (var index = 0; index < albumsCount; index++) {
        final playlist = _albumsSearchResult[index];
        final borderRadius = getItemBorderRadius(index, albumsCount);

        widgets.add(
          PlaylistBar(
            key: listItemKey('search_album', index, playlist),
            playlist['title'],
            playlistId: playlist['ytid'],
            playlistArtwork: playlist['image'],
            cubeIcon: FluentIcons.cd_16_filled,
            isAlbum: true,
            borderRadius: borderRadius,
          ),
        );
      }
    }

    // Playlists section
    if ((category == null || category == 'playlists') &&
        _playlistsSearchResult.isNotEmpty) {
      widgets.add(
        SectionTitle(
          context.l10n!.playlists,
          primaryColor,
          icon: FluentIcons.text_bullet_list_24_filled,
        ),
      );

      final playlistsCount = min(_playlistsSearchResult.length, category == null ? searchSectionLimit.value : 1 << 30);

      for (var index = 0; index < playlistsCount; index++) {
        final playlist = _playlistsSearchResult[index];
        final isLast = index == playlistsCount - 1;
        final borderRadius = getItemBorderRadius(index, playlistsCount);

        widgets.add(
          Padding(
            padding: isLast ? commonListViewBottomPadding : EdgeInsets.zero,
            child: PlaylistBar(
              key: listItemKey('search_playlist', index, playlist),
              playlist['title'],
              playlistId: playlist['ytid'],
              playlistArtwork: playlist['image'],
              cubeIcon: FluentIcons.apps_list_24_filled,
              borderRadius: borderRadius,
            ),
          ),
        );
      }
    }

    // Radio Stations section
    if ((category == null || category == 'radio') &&
        _radioStationsSearchResult.isNotEmpty) {
      widgets.add(
        SectionTitle(
          context.l10n!.radioStations,
          primaryColor,
          icon: FluentIcons.speaker_2_24_filled,
        ),
      );

      final stationsCount = min(_radioStationsSearchResult.length, category == null ? searchSectionLimit.value : 1 << 30);

      for (var index = 0; index < stationsCount; index++) {
        final station = _radioStationsSearchResult[index];
        final isLast = index == stationsCount - 1;

        widgets.add(
          Padding(
            padding: isLast ? commonListViewBottomPadding : EdgeInsets.zero,
            child: RadioStationCard(
              key: listItemKey('search_radio_station', index, station),
              station: station,
              onPressed: () async {
                final success = await audioHandler.playRadioStream(
                  id: station.id,
                  name: station.name,
                  streamUrl: station.streamUrl,
                  image: station.image,
                  genre: station.genre,
                );
                if (!success && context.mounted) {
                  showToast(context, appL10n.failedPlayingRadio);
                }
              },
            ),
          ),
        );
      }
    }

    return Column(
      key: const ValueKey('results'),
      children: widgets,
    );
  }

  Future<bool?> _showConfirmationDialog(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return ConfirmationDialog(
          confirmationMessage: context.l10n!.removeSearchQueryQuestion,
          submitMessage: context.l10n!.confirm,
          onCancel: () {
            Navigator.of(context).pop(false);
          },
          onSubmit: () {
            Navigator.of(context).pop(true);
          },
        );
      },
    );
  }
}
