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

import 'package:dskplay/main.dart' show logger;
import 'package:dskplay/services/common_services.dart' show originalRadioStation;
import 'package:dskplay/services/data_manager.dart';
import 'package:dskplay/services/podcast_manager.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/utilities/listening_stats_utils.dart';
import 'package:dskplay/utilities/map_utils.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';

final listeningStatsService = ListeningStatsService();

class ListeningStatsService {
  static const storageKey = 'wrappedListeningStats';

  Map<String, dynamic>? _stats;
  // Stats are accumulated in memory and only written to Hive at meaningful
  // checkpoints (track change, pause, stop, app backgrounding) via [flush],
  // instead of on a periodic timer. This keeps device I/O off the hot path
  // during continuous playback.
  bool _dirty = false;
  Duration _listeningTimeRemainder = Duration.zero;

  // Playback-session bookkeeping stays here so the audio handler can focus on
  // transport and lifecycle, not on stats-specific state transitions.
  Map<String, dynamic>? _sessionSong;
  String? _sessionSongId;
  Duration? _sessionDuration;
  Duration _sessionListened = Duration.zero;
  DateTime? _sessionLastTick;
  bool _sessionQualified = false;
  bool _sessionLastAudioPlayerPlaying = false;

  bool get hasStats {
    final now = DateTime.now();
    final stats = _filteredStats(now);
    final history = stats['history'] as Map<String, dynamic>;
    return hasDisplayableListeningStats(_asMap(stats['currentMonth'])) ||
        history.values.any(
          (month) => hasDisplayableListeningStats(_asMap(month)),
        ) ||
        (isListeningStatsAnnualWindow(now) &&
            hasDisplayableAnnualListeningStats(stats, now));
  }

  bool get isAnnualRecapAvailable {
    final now = DateTime.now();
    if (!isListeningStatsAnnualWindow(now)) return false;

    return hasDisplayableAnnualListeningStats(_filteredStats(now), now);
  }

  int get year => listeningStatsAnnualYear(DateTime.now());

  int get yearTotalSeconds {
    final now = DateTime.now();
    return annualTotalSecondsFromStats(_filteredStats(now), now);
  }

  List<String> get availableMonthKeys => monthKeys();

  /// [musicOnly] deja fuera los podcasts aunque Time Machine los incluya (la
  /// portada solo cuenta musica).
  List<String> monthKeys({bool musicOnly = false}) {
    final now = DateTime.now();
    return visibleListeningStatsMonthKeys(
      _filteredStats(now, musicOnly),
      now,
    );
  }

  Map<String, dynamic>? monthStats(String monthKey, {bool musicOnly = false}) {
    final stats = _filteredStats(null, musicOnly);
    Map<String, dynamic>? month;
    if (monthKey == stats['currentMonthKey']?.toString()) {
      month = _asMap(stats['currentMonth']);
    } else {
      final history = stats['history'] as Map<String, dynamic>;
      month = _asMap(history[monthKey]);
    }

    return month;
  }

  List<Map<String, dynamic>> monthTopSongs(
    String monthKey, {
    int limit = wrappedMonthlyHistorySongsLimit,
    bool musicOnly = false,
  }) {
    final month = monthStats(monthKey, musicOnly: musicOnly);
    return sortedListeningSongs(_asMap(month?['songs']), limit: limit);
  }

  List<Map<String, dynamic>> yearTopSongs({
    int limit = wrappedAnnualSongsLimit,
  }) {
    final now = DateTime.now();
    final months = annualListeningMonthsFromStats(_filteredStats(now), now);
    return annualListeningSongsFromMonths(months, limit: limit);
  }

  void recordListeningTime(
    Duration listenedDuration, {
    DateTime? listenedAt,
    bool isPodcastEpisode = false,
  }) {
    if (!wrappedEnabled.value) return;
    if (listenedDuration <= Duration.zero) return;

    _listeningTimeRemainder += listenedDuration;
    final wholeSeconds = _listeningTimeRemainder.inSeconds;
    if (wholeSeconds <= 0) return;
    _listeningTimeRemainder -= Duration(seconds: wholeSeconds);

    final now = listenedAt ?? DateTime.now();
    _stats = applyListeningTimeDelta(
      _readStats(now),
      listenedDuration: Duration(seconds: wholeSeconds),
      listenedAt: now,
      isPodcastEpisode: isPodcastEpisode,
    );
    _markDirty();
  }

  void recordListening(
    Map song,
    Duration listenedDuration, {
    bool incrementPlayCount = false,
    bool countTotalSeconds = true,
    DateTime? listenedAt,
  }) {
    final now = listenedAt ?? DateTime.now();

    // Podcast statistics have their own dedicated stats screen and are not
    // part of the monthly/annual "Wrapped" summaries, so they're recorded
    // regardless of the wrappedEnabled toggle - a user who disables Wrapped
    // (a song-recap feature) shouldn't silently lose podcast tracking too.
    if (song['isPodcastEpisode'] == true) {
      final podcastId = song['podcastId']?.toString();
      if (podcastId != null && podcastId.isNotEmpty) {
        unawaited(
          podcastManager.recordListenedTime(
            podcastId,
            listenedDuration,
            now,
            episodeKey: song['ytid']?.toString(),
            episodeTitle: song['title']?.toString(),
            podcastTitle: song['artist']?.toString(),
          ),
        );
      }
    }

    if (!wrappedEnabled.value) return;

    _stats = applyListeningStatsDelta(
      _readStats(now),
      song: song,
      listenedDuration: listenedDuration,
      listenedAt: now,
      incrementPlayCount: incrementPlayCount,
      countTotalSeconds: countTotalSeconds,
    );
    if (incrementPlayCount || listenedDuration > Duration.zero) {
      _markDirty();
    }
  }

  void updateListeningSessionDuration(
    String? currentSongYtid,
    Duration duration,
  ) {
    if (_sessionSongId == currentSongYtid) {
      _sessionDuration = duration;
    }
  }

  void startListeningSession(
    Map song, {
    Duration? duration,
    DateTime? startedAt,
  }) {
    // Podcast episodes track listening time unconditionally (see
    // recordListening); everything else stays gated on Wrapped.
    if (!wrappedEnabled.value && song['isPodcastEpisode'] != true) return;

    final ytid = song['ytid']?.toString();
    if (ytid == null || ytid.isEmpty) return;

    _sessionSong = cloneMap(song);
    _sessionSongId = ytid;
    _sessionDuration = duration ?? _durationFromSong(song);
    _sessionListened = Duration.zero;
    _sessionQualified = false;
    _sessionLastTick = startedAt ?? DateTime.now();
    // A session is started only once playback has begun, so mark it playing now;
    // otherwise ticks before the next playerState transition would be dropped.
    _sessionLastAudioPlayerPlaying = true;
  }

  void resumeListeningSession({Map? currentSong}) {
    // Radio y podcasts no pasan por la cola: `currentSong` seria la ultima
    // cancion que hubo en ella y se le apuntaria este tiempo.
    final outOfQueue =
        _sessionSong?['isLive'] == true ||
        _sessionSong?['isPodcastEpisode'] == true;
    final song = outOfQueue ? _sessionSong : currentSong;
    if (song == null) return;
    if (!wrappedEnabled.value && song['isPodcastEpisode'] != true) return;

    final ytid = song['ytid']?.toString();
    if (ytid == null || ytid.isEmpty) return;

    if (_sessionSongId != ytid) {
      // Reached from handlePlayerStateForListeningStats before
      // _sessionLastAudioPlayerPlaying is updated, so the flag still holds the
      // pre-transition value (false). We just got a "playing" event for a
      // different song, meaning the previous one was playing up to this tick;
      // pass wasPlaying: true explicitly so its final tick isn't dropped.
      finishListeningSession(countCurrentTick: true, wasPlaying: true);
      startListeningSession(song);
      return;
    }

    _sessionLastTick = DateTime.now();
    _sessionLastAudioPlayerPlaying = true;
  }

  void recordListeningSessionProgress({
    bool? wasPlaying,
  }) {
    final song = _sessionSong;
    if (song == null) return;

    final now = DateTime.now();
    final lastTick = _sessionLastTick;
    _sessionLastTick = now;
    if (lastTick == null) return;
    // La radio no cuenta como tiempo escuchado.
    if (song['isLive'] == true) return;

    final shouldCount = wasPlaying ?? _sessionLastAudioPlayerPlaying;
    if (!shouldCount) return;

    final listenedDuration = now.difference(lastTick);
    if (listenedDuration <= Duration.zero) return;

    if (!wrappedEnabled.value && song['isPodcastEpisode'] != true) {
      return;
    }

    _sessionListened += listenedDuration;

    if (!_sessionQualified) {
      // Below the qualification threshold, listened time is only tracked
      // in-memory (_sessionListened) and never written to totalSeconds. If
      // the song is skipped before qualifying, this time is discarded
      // entirely, so a month's total minutes always matches the sum of the
      // songs actually listed for it - no "invisible" minutes from skips.
      if (_sessionListened >= qualifiedPlaybackThreshold(_sessionDuration)) {
        _sessionQualified = true;
        recordListeningTime(
          _sessionListened,
          listenedAt: now,
          isPodcastEpisode: song['isPodcastEpisode'] == true,
        );
        recordListening(
          song,
          _sessionListened,
          listenedAt: now,
          incrementPlayCount: true,
          countTotalSeconds: false,
        );
      }
      return;
    }

    recordListeningTime(
      listenedDuration,
      listenedAt: now,
      isPodcastEpisode: song['isPodcastEpisode'] == true,
    );
    recordListening(
      song,
      listenedDuration,
      listenedAt: now,
      countTotalSeconds: false,
    );
  }

  void handlePlayerStateForListeningStats(
    PlayerState state, {
    Map? currentSong,
  }) {
    if (state.playing == _sessionLastAudioPlayerPlaying) return;

    if (state.playing) {
      resumeListeningSession(currentSong: currentSong);
    } else {
      recordListeningSessionProgress(
        wasPlaying: _sessionLastAudioPlayerPlaying,
      );
    }

    _sessionLastAudioPlayerPlaying = state.playing;
  }

  void finishListeningSession({
    bool countCurrentTick = false,
    bool flushStats = true,
    bool? wasPlaying,
  }) {
    if (_sessionSong == null) return;

    if (countCurrentTick) {
      recordListeningSessionProgress(
        wasPlaying: wasPlaying,
      );
    }

    _sessionSong = null;
    _sessionSongId = null;
    _sessionDuration = null;
    _sessionListened = Duration.zero;
    _sessionLastTick = null;
    _sessionQualified = false;
    _sessionLastAudioPlayerPlaying = false;
    if (flushStats) {
      unawaited(flush().catchError((error, stackTrace) {
        logger.log(
          'Error flushing listening stats',
          error: error,
          stackTrace: stackTrace,
        );
      }));
    }
  }

  void startListeningSessionIfNeeded({
    Map? currentSong,
    bool isPlaying = false,
  }) {
    if (!wrappedEnabled.value || _sessionSong != null || !isPlaying) {
      return;
    }

    final song = currentSong;
    if (song != null) {
      startListeningSession(song);
    }
  }

  Duration? _durationFromSong(Map song) {
    final duration = song['duration'];
    if (duration is Duration) return duration;
    if (duration is int) return Duration(seconds: duration);
    if (duration is num) return Duration(seconds: duration.toInt());

    final text = duration?.toString();
    if (text == null || text.isEmpty) return null;

    final numericSeconds = int.tryParse(text);
    if (numericSeconds != null) return Duration(seconds: numericSeconds);

    final parts = text.split(':').map(int.tryParse).toList();
    if (parts.any((part) => part == null)) return null;
    if (parts.length == 2) {
      return Duration(minutes: parts[0]!, seconds: parts[1]!);
    }
    if (parts.length == 3) {
      return Duration(
        hours: parts[0]!,
        minutes: parts[1]!,
        seconds: parts[2]!,
      );
    }

    return null;
  }

  /// Removes a song's listening stats from every month/year, so it stops
  /// appearing anywhere in the Time Machine.
  Future<void> removeSongFromStats(String ytid) async {
    final stats = _readStats();
    var removed = false;

    final currentMonth = _removeSongFromMonth(stats['currentMonth'], ytid);
    if (currentMonth != null) {
      stats['currentMonth'] = currentMonth;
      removed = true;
    }

    final history = _asMap(stats['history']) ?? <String, dynamic>{};
    for (final monthKey in history.keys.toList()) {
      final month = _removeSongFromMonth(history[monthKey], ytid);
      if (month != null) {
        history[monthKey] = month;
        removed = true;
      }
    }
    if (removed) {
      stats['history'] = history;
    }

    if (!removed) return;
    _markDirty();
    await flush();
  }

  /// Returns an updated copy of [month] with [ytid] removed from its songs,
  /// or null if the song wasn't present there.
  Map<String, dynamic>? _removeSongFromMonth(dynamic month, String ytid) {
    final monthMap = _asMap(month);
    final songs = _asMap(monthMap?['songs']);
    if (songs == null || !songs.containsKey(ytid)) return null;
    songs.remove(ytid);
    monthMap!['songs'] = songs;
    return monthMap;
  }

  void reload() {
    _dirty = false;
    _listeningTimeRemainder = Duration.zero;
    _stats = null;
  }

  Future<void> clearStats() async {
    _dirty = false;
    _listeningTimeRemainder = Duration.zero;
    final now = DateTime.now();
    final cleared = createEmptyListeningStats(
      now.year,
      currentMonthKey: listeningStatsMonthKey(now),
    );
    _stats = cleared;
    await deleteData('user', storageKey);
    // Persist the cleared map last so an in-flight checkpoint flush can't
    // resurrect the deleted stats (skipped if a new recording replaced _stats).
    if (identical(_stats, cleared)) {
      await addOrUpdateData('user', storageKey, cleared);
    }
  }

  /// Writes pending stats to disk if anything changed since the last write.
  /// Called at playback checkpoints and when the app is backgrounded/closed.
  Future<void> flush() async {
    await _persist();
  }

  Map<String, dynamic> _readStats([DateTime? now]) {
    final currentDate = now ?? DateTime.now();
    final cached = _stats;
    if (cached != null) {
      final previousMonthKey = cached['currentMonthKey']?.toString();
      _stats = normalizeListeningStats(cached, currentDate);
      if (previousMonthKey != _stats!['currentMonthKey']?.toString()) {
        _markDirty();
      }
      return _stats!;
    }

    final raw = Hive.box('user').get(storageKey);
    _stats = normalizeListeningStats(raw, currentDate);
    if (_shouldPersistNormalizedStats(raw, _stats!)) {
      _markDirty();
    }
    return _stats!;
  }

  /// Same as [_readStats], but with radio stations (and, when the user has
  /// disabled podcasts in Time Machine or [musicOnly] is set, podcast episodes)
  /// stripped out of every month (songs list and share of totalSeconds). Every read used for display goes
  /// through here so the toggle applies consistently everywhere Time Machine
  /// data is shown, without duplicating the filter at each call site.
  Map<String, dynamic> _filteredStats([
    DateTime? now,
    bool musicOnly = false,
  ]) {
    final stats = _readStats(now);
    final podcasts = musicOnly || !includePodcasts.value;

    final filtered = Map<String, dynamic>.from(stats);
    filtered['currentMonth'] = _stripMonth(stats['currentMonth'], podcasts);
    final history = _asMap(stats['history']) ?? <String, dynamic>{};
    filtered['history'] = Map<String, dynamic>.fromEntries(
      history.entries.map(
        (entry) => MapEntry(entry.key, _stripMonth(entry.value, podcasts)),
      ),
    );
    return filtered;
  }

  // Las radios ya no se graban, pero quedan las apuntadas antes.
  bool _isRadio(String id) =>
      id.startsWith('custom_') ||
      (id.startsWith('rb_') && id.length > 11) ||
      originalRadioStation(id) != null;

  Map<String, dynamic> _stripMonth(dynamic month, bool podcasts) {
    final monthMap = _asMap(month);
    if (monthMap == null) return <String, dynamic>{};

    final totalSeconds = _readInt(monthMap['totalSeconds']);
    final allSongs = _asMap(monthMap['songs']) ?? <String, dynamic>{};

    var podcastSecondsFromSongs = 0;
    var radioSeconds = 0;
    final songs = Map<String, dynamic>.from(allSongs)
      ..removeWhere((id, value) {
        if (_isRadio(id)) {
          radioSeconds += _readInt(_asMap(value)?['seconds']);
          return true;
        }
        final isPodcast =
            podcasts && _asMap(value)?['isPodcastEpisode'] == true;
        if (isPodcast) {
          podcastSecondsFromSongs += _readInt(_asMap(value)?['seconds']);
        }
        return isPodcast;
      });

    // The podcastSeconds ledger is only accurate for time recorded after this
    // feature shipped; older data only has it derivable from the songs map,
    // so use whichever is larger.
    final podcastSeconds = podcasts ? _readInt(monthMap['podcastSeconds']) : 0;
    final subtractSeconds =
        radioSeconds +
        (podcastSeconds > podcastSecondsFromSongs
            ? podcastSeconds
            : podcastSecondsFromSongs);

    return {
      ...monthMap,
      'totalSeconds': (totalSeconds - subtractSeconds).clamp(0, totalSeconds),
      'songs': songs,
    };
  }

  int _readInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  void _markDirty() {
    _dirty = true;
  }

  Future<void> _persist() async {
    final stats = _stats;
    if (stats == null || !_dirty) return;
    try {
      await addOrUpdateData('user', storageKey, stats);
      // Clear the dirty flag only if no newer recording replaced _stats while
      // this write was in flight, otherwise those changes would be lost.
      if (identical(_stats, stats)) {
        _dirty = false;
      }
    } catch (e, stackTrace) {
      logger.log(
        'Error persisting listening stats',
        error: e,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Map<String, dynamic>? _asMap(dynamic value) {
    if (value is! Map) return null;
    return Map<String, dynamic>.from(value);
  }

  bool _shouldPersistNormalizedStats(
    dynamic raw,
    Map<String, dynamic> normalized,
  ) {
    if (raw is! Map) return false;

    if (raw['schemaVersion'] != wrappedListeningStatsSchemaVersion) {
      return true;
    }

    if (raw.containsKey('months') ||
        raw.containsKey('yearSongs') ||
        raw.containsKey('yearTotalSeconds')) {
      return true;
    }

    if (raw['currentMonthKey']?.toString() !=
        normalized['currentMonthKey']?.toString()) {
      return true;
    }

    if (_hasUnqualifiedSongs(raw['currentMonth'])) {
      return true;
    }

    if (_songCount(raw['currentMonth']) > wrappedCurrentMonthSongsLimit) {
      return true;
    }

    final rawHistory = _asMap(raw['history']) ?? const <String, dynamic>{};
    final normalizedHistory =
        _asMap(normalized['history']) ?? const <String, dynamic>{};

    if (!_sameKeys(rawHistory, normalizedHistory)) return true;

    if (rawHistory.values.any(_hasUnqualifiedSongs)) return true;

    return rawHistory.values.any(
      (month) => _songCount(month) > wrappedMonthlyHistorySongsLimit,
    );
  }

  bool _sameKeys(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) return false;

    for (final key in a.keys) {
      if (!b.containsKey(key)) return false;
    }

    return true;
  }

  int _songCount(dynamic month) {
    final monthMap = _asMap(month);
    final songs = _asMap(monthMap?['songs']);
    return songs?.length ?? 0;
  }

  bool _hasUnqualifiedSongs(dynamic month) {
    final monthMap = _asMap(month);
    final songs = _asMap(monthMap?['songs']);
    if (songs == null) return false;

    return songs.values.any((value) {
      final song = _asMap(value);
      if (song == null) return false;
      final playCount = song['playCount'] is int
          ? song['playCount'] as int
          : int.tryParse(song['playCount']?.toString() ?? '') ?? 0;
      return playCount <= 0;
    });
  }
}
