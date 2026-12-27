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
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/main.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/services/download_notification_service.dart';
import 'package:dskplay/services/local_files_service.dart';
import 'package:dskplay/services/pin_shortcut_service.dart';
import 'package:dskplay/services/playlists_manager.dart';
import 'package:dskplay/services/ringtone_service.dart';
import 'package:dskplay/services/router_service.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/services/song_export_service.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/utilities/formatter.dart';
import 'package:dskplay/utilities/playlist_dialogs.dart';
import 'package:dskplay/widgets/confirmation_dialog.dart';
import 'package:dskplay/widgets/no_artwork_cube.dart';
import 'package:dskplay/widgets/overflow_menu_button.dart';
import 'package:dskplay/widgets/popup_menu_item.dart';
import 'package:dskplay/widgets/rename_song_dialog.dart';
import 'package:dskplay/widgets/swipe_action_pane.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

List<PopupMenuEntry<String>> _buildSongMenuItems({
  required BuildContext context,
  required ColorScheme colorScheme,
  required ValueListenable<bool> songLikeStatus,
  required ValueListenable<bool> songOfflineStatus,
  required bool showQueueActions,
  bool isRecentSong = false,
  bool canRename = false,
  bool canRemove = false,
  bool showDismissSuggestion = false,
  bool showGoToArtist = false,
  bool showRemoveFromTimeMachine = false,
}) {
  final l10n = context.l10n!;
  final playNextText = l10n.playNext;
  final addToQueueText = l10n.addToQueue;
  final removeFromLikedSongsText = l10n.removeFromLikedSongs;
  final addToLikedSongsText = l10n.addToLikedSongs;
  final removeFromPlaylistText = l10n.removeFromPlaylist;
  final addToPlaylistText = l10n.addToPlaylist;
  final removeFromRecentlyPlayedText = l10n.removeFromRecentlyPlayed;
  final removeOfflineText = l10n.removeOffline;
  final makeOfflineText = l10n.makeOffline;
  final renameSongText = l10n.renameSong;

  return [
    if (showQueueActions)
      buildPopupMenuItem<String>(
        value: 'play_next',
        icon: FluentIcons.receipt_play_24_regular,
        label: playNextText,
        colorScheme: colorScheme,
      ),
    if (showGoToArtist)
      buildPopupMenuItem<String>(
        value: 'go_to_artist',
        icon: FluentIcons.person_24_regular,
        label: l10n.goToArtist,
        colorScheme: colorScheme,
      ),
    if (showQueueActions)
      buildPopupMenuItem<String>(
        value: 'add_to_queue',
        icon: FluentIcons.text_bullet_list_add_24_regular,
        label: addToQueueText,
        colorScheme: colorScheme,
      ),
    if (!offlineMode.value)
      PopupMenuItem<String>(
        value: 'like',
        child: ValueListenableBuilder<bool>(
          valueListenable: songLikeStatus,
          builder: (_, value, __) {
            return Row(
              children: [
                Icon(
                  _SongBarState.likeStatusToIconMapper[value],
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  value ? removeFromLikedSongsText : addToLikedSongsText,
                  style: TextStyle(color: colorScheme.onSurface),
                ),
              ],
            );
          },
        ),
      ),
    if (canRename)
      buildPopupMenuItem<String>(
        value: 'rename',
        icon: FluentIcons.edit_24_regular,
        label: renameSongText,
        colorScheme: colorScheme,
      ),
    if (canRemove)
      buildPopupMenuItem<String>(
        value: 'remove',
        icon: FluentIcons.delete_24_regular,
        label: removeFromPlaylistText,
        colorScheme: colorScheme,
      ),
    if (!offlineMode.value)
      buildPopupMenuItem<String>(
        value: 'add_to_playlist',
        icon: FluentIcons.album_add_24_regular,
        label: addToPlaylistText,
        colorScheme: colorScheme,
      ),
    if (isRecentSong)
      buildPopupMenuItem<String>(
        value: 'remove_from_recents',
        icon: FluentIcons.delete_24_regular,
        label: removeFromRecentlyPlayedText,
        colorScheme: colorScheme,
      ),
    if (showDismissSuggestion)
      buildPopupMenuItem<String>(
        value: 'dismiss_suggestion',
        icon: FluentIcons.eye_off_24_regular,
        label: l10n.dismissSuggestion,
        colorScheme: colorScheme,
      ),
    if (showRemoveFromTimeMachine)
      buildPopupMenuItem<String>(
        value: 'remove_from_time_machine',
        icon: FluentIcons.delete_24_regular,
        label: l10n.removeFromTimeMachine,
        colorScheme: colorScheme,
      ),
    if (!offlineMode.value || songOfflineStatus.value)
      PopupMenuItem<String>(
        value: 'offline',
        child: ValueListenableBuilder<bool>(
          valueListenable: songOfflineStatus,
          builder: (_, value, __) {
            return Row(
              children: [
                Icon(
                  value
                      ? FluentIcons.cloud_dismiss_24_regular
                      : FluentIcons.cloud_arrow_down_24_regular,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  value ? removeOfflineText : makeOfflineText,
                  style: TextStyle(color: colorScheme.onSurface),
                ),
              ],
            );
          },
        ),
      ),
    buildPopupMenuItem<String>(
      value: 'export_device',
      icon: FluentIcons.arrow_download_24_regular,
      label: l10n.downloadToDevice,
      colorScheme: colorScheme,
    ),
    buildPopupMenuItem<String>(
      value: 'share',
      icon: FluentIcons.share_24_regular,
      label: l10n.share,
      colorScheme: colorScheme,
    ),
    buildPopupMenuItem<String>(
      value: 'edit_audio',
      icon: FluentIcons.cut_24_regular,
      label: appL10n.uiEditAudio,
      colorScheme: colorScheme,
    ),
    buildPopupMenuItem<String>(
      value: 'set_ringtone',
      icon: FluentIcons.alert_24_regular,
      label: appL10n.uiSetAsRingtone,
      colorScheme: colorScheme,
    ),
    buildPopupMenuItem<String>(
      value: 'pin_shortcut',
      icon: FluentIcons.add_circle_24_regular,
      label: appL10n.uiAddToHomeScreen,
      colorScheme: colorScheme,
    ),
  ];
}

Future<void> _handleSongMenuAction({
  required BuildContext context,
  required String value,
  required dynamic song,
  required String ytid,
  required ValueNotifier<bool> songLikeStatus,
  required ValueNotifier<bool> songOfflineStatus,
  VoidCallback? onRemove,
  VoidCallback? onDismissSuggestion,
  FutureOr<void> Function()? onRename,
  VoidCallback? onRemoveFromTimeMachine,
  String? shortcutPlaylistId,
  List? shortcutSongs,
}) async {
  switch (value) {
    case 'play_next':
      await audioHandler.playNext(song);
      showToast(
        context,
        context.l10n!.songAdded,
        duration: const Duration(seconds: 1),
      );
      break;
    case 'go_to_artist':
      final artistName = song is Map
          ? (song['artist']?.toString().trim() ?? '')
          : '';
      if (artistName.isEmpty) return;
      unawaited(
        context.push(
          '${NavigationManager.searchPath}/artist/${Uri.encodeComponent(artistName)}',
          extra: {'title': artistName, 'ytid': artistName},
        ),
      );
      break;
    case 'add_to_queue':
      await audioHandler.addToQueue(song);
      showToast(
        context,
        context.l10n!.songAdded,
        duration: const Duration(seconds: 1),
      );
      break;
    case 'like':
      final newValue = !songLikeStatus.value;
      // Quitar de favoritos siempre pregunta: el corazón vive pegado al
      // resto de acciones y un toque de más lo borraba sin avisar y sin
      // forma de deshacerlo.
      if (!newValue &&
          !await _confirmRemoval(
            context,
            context.l10n!.removeFromFavoritesConfirm,
          )) {
        break;
      }
      songLikeStatus.value = newValue;
      showToast(
        context,
        newValue
            ? context.l10n!.addedToLikedSongs
            : context.l10n!.removedFromLikedSongs,
        duration: const Duration(seconds: 1),
      );
      try {
        await updateSongLikeStatus(ytid, newValue, songData: song);
      } catch (e) {
        logger.log('Error updating song like status', error: e);
        songLikeStatus.value = !newValue;
      }
      break;
    case 'remove':
      // Cualquier borrado pide confirmacion, venga del menu o del deslizar.
      if (await _confirmRemoval(
        context,
        context.l10n!.removeSongFromPlaylistQuestion(
          _songTitleOf(context, song),
        ),
      )) {
        onRemove?.call();
      }
      break;
    case 'dismiss_suggestion':
      onDismissSuggestion?.call();
      break;
    case 'rename':
      await onRename?.call();
      break;
    case 'add_to_playlist':
      showAddToPlaylistDialog(context, song: song);
      break;
    case 'remove_from_recents':
      await _removeFromRecentsWithUndo(context, ytid);
      break;
    case 'offline':
      await _toggleSongOfflineStatus(context, song, ytid, songOfflineStatus);
      break;
    case 'remove_from_time_machine':
      await _confirmAndRemoveFromTimeMachine(context, onRemoveFromTimeMachine);
      break;
    case 'export_device':
      await _exportSongToDeviceFlow(context, song);
      break;
    case 'share':
      await shareSongFlow(context, song, ytid);
      break;
    case 'edit_audio':
      await editSongAudio(context, song);
      break;
    case 'set_ringtone':
      await setSongAsRingtone(context, song);
      break;
    case 'pin_shortcut':
      if (song is Map) {
        await pinSongShortcut(
          context,
          song,
          playlistId: shortcutPlaylistId,
          songs: shortcutSongs,
        );
      }
      break;
  }
}

String _songTitleOf(BuildContext context, dynamic song) {
  final title = song is Map ? (song['title']?.toString().trim() ?? '') : '';
  return title.isEmpty ? context.l10n!.thisSong : title;
}

/// El historial es de bajo riesgo y se rehace solo escuchando: en vez de
/// preguntar antes, se quita y se ofrece deshacer.
Future<void> _removeFromRecentsWithUndo(
  BuildContext context,
  dynamic ytid,
) async {
  final index = userRecentlyPlayed.value.indexWhere((s) => s['ytid'] == ytid);
  final removed = index == -1
      ? null
      : Map.from(userRecentlyPlayed.value[index] as Map);
  try {
    await removeFromRecentlyPlayed(ytid);
  } catch (e) {
    logger.log('Error removing from recently played', error: e);
    return;
  }
  if (removed == null || !context.mounted) return;
  showToastWithButton(
    context,
    context.l10n!.removedFromRecents,
    context.l10n!.undo,
    () => restoreToRecentlyPlayed(removed, index),
  );
}

/// Confirmación estándar para cualquier borrado de una canción.
Future<bool> _confirmRemoval(BuildContext context, String message) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => ConfirmationDialog(
      confirmationMessage: message,
      submitMessage: dialogContext.l10n!.remove,
      isDangerous: true,
      onCancel: () => Navigator.of(dialogContext).pop(false),
      onSubmit: () => Navigator.of(dialogContext).pop(true),
    ),
  );
  return confirmed ?? false;
}

Future<void> _confirmAndRemoveFromTimeMachine(
  BuildContext context,
  VoidCallback? onRemoveFromTimeMachine,
) async {
  if (await _confirmRemoval(
    context,
    context.l10n!.removeFromTimeMachineQuestion,
  )) {
    onRemoveFromTimeMachine?.call();
  }
}

Future<void> _exportSongToDeviceFlow(BuildContext context, dynamic song) async {
  final title = song is Map ? (song['title']?.toString() ?? '') : '';
  final notificationTitle = title.isEmpty
      ? appL10n.uiDownloadingSong
      : appL10n.uiDownloadingNamed(title);
  final notifications = DownloadNotificationService();

  showToast(
    context,
    context.l10n!.downloadingToDevice,
    duration: const Duration(seconds: 1),
  );

  unawaited(notifications.showProgress(notificationTitle, progress: 0));
  var lastReportedPercent = -1;
  final path = await exportSongToDevice(
    song,
    onProgress: (progress) {
      final percent = (progress * 100).clamp(0, 100).round();
      if (percent == lastReportedPercent) return;
      lastReportedPercent = percent;
      unawaited(
        notifications.showProgress(notificationTitle, progress: percent),
      );
    },
  );
  await notifications.showResult(notificationTitle, success: path != null);

  if (!context.mounted) return;

  showToast(
    context,
    path != null
        ? '${context.l10n!.savedToDevice} $exportDirPath'
        : context.l10n!.downloadFailed,
  );
}

/// The song sharing menu (choose YouTube link or MP3 file) used by the song
/// bar's overflow menu, also reused by the full-screen player's share button.
Future<void> shareSongFlow(
  BuildContext context,
  dynamic song,
  String ytid,
) async {
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(context.l10n!.share),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.of(context).pop('file'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                const Icon(FluentIcons.music_note_2_24_regular),
                const SizedBox(width: 12),
                Text(context.l10n!.shareSongFile),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        SimpleDialogOption(
          onPressed: () => Navigator.of(context).pop('link'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                const Icon(FluentIcons.link_20_regular),
                const SizedBox(width: 12),
                Text(context.l10n!.shareSongLink),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  if (choice == null || !context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => ConfirmationDialog(
      confirmationMessage: choice == 'link'
          ? dialogContext.l10n!.shareSongLink
          : dialogContext.l10n!.shareSongFile,
      submitMessage: dialogContext.l10n!.share,
      onCancel: () => Navigator.of(dialogContext).pop(false),
      onSubmit: () => Navigator.of(dialogContext).pop(true),
    ),
  );

  if (confirmed != true || !context.mounted) return;

  final title = song is Map ? (song['title']?.toString() ?? '') : '';

  if (choice == 'link') {
    await SharePlus.instance.share(
      ShareParams(text: 'https://youtube.com/watch?v=$ytid', subject: title),
    );
    return;
  }

  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 3),
            ),
            const SizedBox(width: 20),
            Text(context.l10n!.preparingShare),
          ],
        ),
      ),
    ),
  );

  final path = await exportSongToDevice(song);

  if (context.mounted) {
    Navigator.of(context, rootNavigator: true).pop();
  }
  if (!context.mounted) return;

  if (path == null) {
    showToast(context, context.l10n!.downloadFailed);
    return;
  }

  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(path, mimeType: 'audio/mpeg')],
      subject: title,
      title: title,
    ),
  );
}

Future<void> _toggleSongOfflineStatus(
  BuildContext context,
  dynamic song,
  String ytid,
  ValueNotifier<bool> songOfflineStatus,
) async {
  final originalValue = songOfflineStatus.value;
  // Quitar de sin conexion borra el archivo descargado: se confirma.
  if (originalValue &&
      !await _confirmRemoval(
        context,
        context.l10n!.removeDownloadQuestion(_songTitleOf(context, song)),
      )) {
    return;
  }
  if (!context.mounted) return;
  songOfflineStatus.value = !originalValue;

  try {
    final bool success;
    if (originalValue) {
      success = await removeSongFromOffline(ytid);
      if (success && context.mounted) {
        showToast(context, context.l10n!.songRemovedFromOffline);
      }
    } else {
      final title = song is Map ? (song['title']?.toString() ?? '') : '';
      final notificationTitle = title.isEmpty
          ? appL10n.uiAvailableOffline
          : appL10n.uiOfflineTitle(title);
      final notifications = DownloadNotificationService();

      unawaited(notifications.showProgress(notificationTitle, progress: 0));
      var lastReportedPercent = -1;
      success = await makeSongOffline(
        song,
        onProgress: (progress) {
          final percent = (progress * 100).clamp(0, 100).round();
          if (percent == lastReportedPercent) return;
          lastReportedPercent = percent;
          unawaited(
            notifications.showProgress(notificationTitle, progress: percent),
          );
        },
      );
      await notifications.showResult(notificationTitle, success: success);

      if (success && context.mounted) {
        showToast(context, context.l10n!.songAddedToOffline);
      }
    }

    if (!success) {
      songOfflineStatus.value = originalValue;
    }
  } catch (e) {
    songOfflineStatus.value = originalValue;
    logger.log('Error toggling offline status', error: e);
    if (context.mounted) {
      showToast(context, context.l10n!.error);
    }
  }
}

class SongBar extends StatefulWidget {
  const SongBar(
    this.song,
    this.clearPlaylist, {
    this.backgroundColor,
    this.showMusicDuration = false,
    this.onPlay,
    this.isRecentSong,
    this.onRemove,
    this.onDismissSuggestion,
    this.onRemoveFromTimeMachine,
    this.borderRadius = BorderRadius.zero,
    this.isFromLikedSongs = false,
    this.isFromOfflineSongsList = false,
    this.showQueueActions = true,
    this.showPlayTime = false,
    this.playlistId,
    this.shortcutPlaylistId,
    this.shortcutSongs,
    this.onRenamed,
    this.rank,
    this.barPadding,
    this.playCountLabel,
    this.reorderHandle,
    super.key,
  });

  final dynamic song;
  final bool clearPlaylist;
  final Color? backgroundColor;
  final VoidCallback? onRemove;
  final VoidCallback? onDismissSuggestion;
  final VoidCallback? onRemoveFromTimeMachine;
  final VoidCallback? onPlay;
  final bool? isRecentSong;
  final bool showMusicDuration;
  final bool showPlayTime;
  final BorderRadius borderRadius;
  final bool isFromLikedSongs;
  // Offline downloads tab: the swipe-left action just removes it from
  // offline instead of also offering a separate "download to device" /
  // "make offline" pair that would be redundant here.
  final bool isFromOfflineSongsList;
  final bool showQueueActions;
  final String? playlistId;

  /// Lista o album de la que viene esta fila, para que "Anadir al escritorio"
  /// pueda conservarla (null: la cancion se anade suelta).
  final String? shortcutPlaylistId;

  /// Lista que se esta viendo cuando no tiene identificador (resultados,
  /// sugerencias): el acceso directo la lleva dentro.
  final List? shortcutSongs;
  final VoidCallback? onRenamed;
  final EdgeInsetsGeometry? barPadding;
  final int? rank;
  // YouTube Music's own shortened counter (e.g. `331M`) for the artist page's
  // "top songs" shelf, shown instead of [showPlayTime]'s local play count.
  final String? playCountLabel;

  /// Drag handle shown right before the three-dot menu (e.g. a
  /// [ReorderableDragStartListener]-wrapped icon), for lists that support
  /// manual reordering. Null hides it.
  final Widget? reorderHandle;
  @override
  State<SongBar> createState() => _SongBarState();
}

class _SongBarState extends State<SongBar> {
  static const likeStatusToIconMapper = {
    true: FluentIcons.heart_off_24_regular,
    false: FluentIcons.heart_24_regular,
  };

  late final ValueNotifier<bool> _songLikeStatus;
  late final ValueNotifier<bool> _songOfflineStatus;
  late String _songTitle;
  late String _songArtist;
  late final String? _artworkPath;
  late final String? _audioPath;
  late final String _lowResImageUrl;
  late final String _ytid;

  @override
  void initState() {
    super.initState();

    // Cache frequently accessed values
    _songTitle = widget.song['title'] ?? '';
    _songArtist = widget.song['artist']?.toString() ?? '';
    _artworkPath = widget.song['artworkPath'];
    _audioPath = widget.song['audioPath'];
    _lowResImageUrl = songArtworkUrl(widget.song);
    _ytid = widget.song['ytid'] ?? '';

    // Initialize ValueNotifiers only once
    _songLikeStatus = ValueNotifier(isSongAlreadyLiked(_ytid));
    final isOffline = isSongAlreadyOffline(_ytid);
    _songOfflineStatus = ValueNotifier(isOffline);
    userLikedSongsList.addListener(_syncLikeStatus);
    userOfflineSongs.addListener(_syncOfflineStatus);
  }

  void _syncLikeStatus() {
    final newStatus = isSongAlreadyLiked(_ytid);
    if (_songLikeStatus.value != newStatus) {
      _songLikeStatus.value = newStatus;
    }
  }

  void _syncOfflineStatus() {
    final newStatus = isSongAlreadyOffline(_ytid);
    if (_songOfflineStatus.value != newStatus) {
      _songOfflineStatus.value = newStatus;
    }
  }

  @override
  void didUpdateWidget(SongBar oldWidget) {
    super.didUpdateWidget(oldWidget);

    // Update cached title and artist if they changed
    final newTitle = widget.song['title'] ?? '';
    final newArtist = widget.song['artist']?.toString() ?? '';

    if (_songTitle != newTitle || _songArtist != newArtist) {
      setState(() {
        _songTitle = newTitle;
        _songArtist = newArtist;
      });
    }
  }

  @override
  void dispose() {
    userLikedSongsList.removeListener(_syncLikeStatus);
    userOfflineSongs.removeListener(_syncOfflineStatus);
    _songLikeStatus.dispose();
    _songOfflineStatus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // La marca de "sonando" se recalcula sola cuando cambia la cancion activa.
    return ValueListenableBuilder<String?>(
      valueListenable: nowPlayingYtid,
      builder: (context, playingYtid, _) => _buildRow(
        context,
        isNowPlaying: _ytid.isNotEmpty && _ytid == playingYtid,
      ),
    );
  }

  Widget _buildRow(BuildContext context, {required bool isNowPlaying}) {
    final colorScheme = Theme.of(context).colorScheme;
    final _plays = widget.showPlayTime
        ? (widget.song['listeningCount'] is int)
              ? widget.song['listeningCount'] as int
              : int.tryParse(widget.song['listeningCount']?.toString() ?? '') ??
                    0
        : null;

    final row = Material(
      color: isNowPlaying
          ? colorScheme.primaryContainer
          : (widget.backgroundColor ?? colorScheme.surfaceContainerLow),
      borderRadius: widget.borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _handleSongTap,
        child: Padding(
          padding:
              widget.barPadding ??
              const EdgeInsetsDirectional.symmetric(
                vertical: 10,
                horizontal: 12,
              ),
          child: Row(
            children: [
              if (widget.reorderHandle != null) widget.reorderHandle!,
              if (widget.rank != null) ...[
                SizedBox(
                  width: 28,
                  child: Text(
                    '${widget.rank}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colorScheme.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],

              _buildAlbumArt(colorScheme),
              const SizedBox(width: 14),

              Expanded(
                child: _SongInfo(
                  title: _songTitle,
                  artist: _songArtist,
                  plays: _plays,
                  playCountLabel: widget.playCountLabel,
                  colorScheme: colorScheme,
                ),
              ),

              if (isNowPlaying)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(
                    FluentIcons.speaker_2_24_filled,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                ),
              OverflowMenuButton<String>(
                onSelected: _runMenuAction,
                itemBuilder: (context) => _buildMenuItems(context, colorScheme),
              ),
            ],
          ),
        ),
      ),
    );

    return Slidable(
      key: ValueKey(_ytid.isNotEmpty ? _ytid : identityHashCode(widget.song)),
      startActionPane: buildSwipeActionPane(_buildStartActions(colorScheme)),
      endActionPane: buildSwipeActionPane(_buildEndActions(colorScheme)),
      child: row,
    );
  }

  Future<void> _runMenuAction(String value) => _handleSongMenuAction(
    context: context,
    value: value,
    song: widget.song,
    ytid: _ytid,
    songLikeStatus: _songLikeStatus,
    songOfflineStatus: _songOfflineStatus,
    onRemove: widget.onRemove,
    onDismissSuggestion: widget.onDismissSuggestion,
    onRename: () => _handleRenameSong(context),
    onRemoveFromTimeMachine: widget.onRemoveFromTimeMachine,
    shortcutPlaylistId: widget.shortcutPlaylistId,
    shortcutSongs: widget.shortcutSongs,
  );

  List<SlidableAction> _buildStartActions(ColorScheme colorScheme) {
    return [
      if (widget.showQueueActions) ...[
        SlidableAction(
          onPressed: (_) => _runMenuAction('play_next'),
          backgroundColor: colorScheme.primaryContainer,
          foregroundColor: colorScheme.onPrimaryContainer,
          icon: FluentIcons.receipt_play_24_regular,
          label: appL10n.uiNext,
        ),
        SlidableAction(
          onPressed: (_) => _runMenuAction('add_to_queue'),
          backgroundColor: colorScheme.primaryContainer,
          foregroundColor: colorScheme.onPrimaryContainer,
          icon: FluentIcons.text_bullet_list_add_24_regular,
          label: appL10n.queue,
        ),
      ],
      if (!offlineMode.value)
        SlidableAction(
          onPressed: (_) => _runMenuAction('add_to_playlist'),
          backgroundColor: colorScheme.primaryContainer,
          foregroundColor: colorScheme.onPrimaryContainer,
          icon: FluentIcons.album_add_24_regular,
          label: appL10n.uiList,
        ),
    ];
  }

  // Priority order mirrors the popup menu: whichever context-specific action
  // applies (remove from playlist / recents / suggestions / time machine)
  // takes the primary slot, then offline + share round it out for every
  // context (search results, YT playlists & albums fall through to case 5).
  // ponytail: reads _songOfflineStatus.value once per build, so the label
  // only refreshes on the next rebuild (e.g. after tapping it), not live
  // like the popup menu's ValueListenableBuilder. Upgrade if that's ever
  // noticeable in practice.
  Future<void> _confirmRemoveOffline() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmationDialog(
        confirmationMessage: appL10n.uiDeleteOfflineSongQ,
        submitMessage: appL10n.delete,
        isDangerous: true,
        onCancel: () => Navigator.of(dialogContext).pop(false),
        onSubmit: () => Navigator.of(dialogContext).pop(true),
      ),
    );
    if (confirmed == true) await _runMenuAction('offline');
  }

  List<SlidableAction> _buildEndActions(ColorScheme colorScheme) {
    final l10n = context.l10n!;
    if (widget.isFromOfflineSongsList) {
      return [
        SlidableAction(
          onPressed: (_) => _confirmRemoveOffline(),
          backgroundColor: colorScheme.errorContainer,
          foregroundColor: colorScheme.onErrorContainer,
          icon: FluentIcons.delete_24_regular,
          label: appL10n.delete,
        ),
        SlidableAction(
          onPressed: (_) => _runMenuAction('share'),
          backgroundColor: colorScheme.secondaryContainer,
          foregroundColor: colorScheme.onSecondaryContainer,
          icon: FluentIcons.share_24_regular,
          label: l10n.share,
        ),
      ];
    }
    final SlidableAction primary;
    if (widget.onRemove != null) {
      primary = SlidableAction(
        onPressed: (_) => _runMenuAction('remove'),
        backgroundColor: colorScheme.errorContainer,
        foregroundColor: colorScheme.onErrorContainer,
        icon: FluentIcons.delete_24_regular,
        label: appL10n.delete,
      );
    } else if (widget.isRecentSong == true) {
      primary = SlidableAction(
        onPressed: (_) => _runMenuAction('remove_from_recents'),
        backgroundColor: colorScheme.errorContainer,
        foregroundColor: colorScheme.onErrorContainer,
        icon: FluentIcons.delete_24_regular,
        label: appL10n.delete,
      );
    } else if (widget.onDismissSuggestion != null) {
      primary = SlidableAction(
        onPressed: (_) => _runMenuAction('dismiss_suggestion'),
        backgroundColor: colorScheme.errorContainer,
        foregroundColor: colorScheme.onErrorContainer,
        icon: FluentIcons.eye_off_24_regular,
        label: appL10n.uiDiscard,
      );
    } else if (widget.onRemoveFromTimeMachine != null) {
      primary = SlidableAction(
        onPressed: (_) => _runMenuAction('remove_from_time_machine'),
        backgroundColor: colorScheme.errorContainer,
        foregroundColor: colorScheme.onErrorContainer,
        icon: FluentIcons.delete_24_regular,
        label: appL10n.delete,
      );
    } else {
      primary = SlidableAction(
        onPressed: (_) => _runMenuAction('export_device'),
        backgroundColor: colorScheme.secondaryContainer,
        foregroundColor: colorScheme.onSecondaryContainer,
        icon: FluentIcons.arrow_download_24_regular,
        label: appL10n.download,
      );
    }

    return [
      primary,
      if (!offlineMode.value || _songOfflineStatus.value)
        SlidableAction(
          onPressed: (_) => _runMenuAction('offline'),
          backgroundColor: colorScheme.secondaryContainer,
          foregroundColor: colorScheme.onSecondaryContainer,
          icon: _songOfflineStatus.value
              ? FluentIcons.cloud_dismiss_24_regular
              : FluentIcons.cloud_arrow_down_24_regular,
          label: appL10n.uiOfflineShort,
        ),
      SlidableAction(
        onPressed: (_) => _runMenuAction('share'),
        backgroundColor: colorScheme.secondaryContainer,
        foregroundColor: colorScheme.onSecondaryContainer,
        icon: FluentIcons.share_24_regular,
        label: l10n.share,
      ),
    ];
  }

  void _handleSongTap() {
    if (widget.onPlay != null) {
      widget.onPlay!();
      return;
    }

    if (widget.clearPlaylist) {
      audioHandler.addPlaylistToQueue([widget.song], replace: true);
    } else {
      audioHandler.playSong(widget.song);
    }
  }

  Widget _buildAlbumArt(ColorScheme colorScheme) {
    const size = 52.0;
    final isDurationAvailable =
        widget.showMusicDuration && widget.song['duration'] != null;

    return _ArtworkDisplay(
      lowResImageUrl: _lowResImageUrl,
      artworkPath: _artworkPath,
      audioPath: _audioPath,
      size: size,
      isDurationAvailable: isDurationAvailable,
      colorScheme: colorScheme,
      offlineStatus: _songOfflineStatus,
      likeStatus: _songLikeStatus,
      duration: widget.song['duration'],
    );
  }

  void _handleRenameSong(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => RenameSongDialog(
        currentTitle: _songTitle,
        currentArtist: _songArtist,
        onRename: (newTitle, newArtist) {
          _renameSong(newTitle, newArtist, context);
        },
      ),
    );
  }

  Future<void> _renameSong(
    String newTitle,
    String newArtist,
    BuildContext context,
  ) async {
    try {
      if (widget.isFromLikedSongs) {
        await renameSongInLikedSongs(_ytid, newTitle, newArtist);
        widget.song['title'] = newTitle;
        widget.song['artist'] = newArtist;
        if (context.mounted) {
          setState(() {
            _songTitle = newTitle;
            _songArtist = newArtist;
          });
          showToast(context, context.l10n!.settingChangedMsg);
        }
      } else if (widget.playlistId != null) {
        await renameSongInPlaylist(
          widget.playlistId,
          _ytid,
          newTitle,
          newArtist,
        );
        widget.song['title'] = newTitle;
        widget.song['artist'] = newArtist;
        if (context.mounted) {
          setState(() {
            _songTitle = newTitle;
            _songArtist = newArtist;
          });
          showToast(context, context.l10n!.settingChangedMsg);
          widget.onRenamed?.call();
        }
      }
    } catch (e, stackTrace) {
      logger.log('Error renaming song', error: e, stackTrace: stackTrace);
      if (context.mounted) {
        showToast(context, context.l10n!.error);
      }
    }
  }

  List<PopupMenuEntry<String>> _buildMenuItems(
    BuildContext context,
    ColorScheme colorScheme,
  ) {
    final canRename = widget.isFromLikedSongs || widget.playlistId != null;

    return _buildSongMenuItems(
      context: context,
      colorScheme: colorScheme,
      songLikeStatus: _songLikeStatus,
      songOfflineStatus: _songOfflineStatus,
      showQueueActions: widget.showQueueActions,
      isRecentSong: widget.isRecentSong == true,
      canRename: canRename,
      canRemove: widget.onRemove != null,
      showDismissSuggestion: widget.onDismissSuggestion != null,
      showGoToArtist: _songArtist.isNotEmpty,
      showRemoveFromTimeMachine: widget.onRemoveFromTimeMachine != null,
    );
  }
}

class _SongInfo extends StatelessWidget {
  const _SongInfo({
    required this.title,
    required this.artist,
    this.plays,
    this.playCountLabel,
    required this.colorScheme,
  });

  final String title;
  final String artist;
  final int? plays;
  final String? playCountLabel;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 15,
            color: colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            Flexible(
              child: Text(
                artist,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w400,
                  fontSize: 13,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (playCountLabel != null ||
                (plays != null && plays! > 0)) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  '•',
                  style: TextStyle(
                    fontSize: 13,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Icon(
                FluentIcons.headphones_20_filled,
                size: 12,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 3),
              Text(
                playCountLabel ?? '$plays',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.primary,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _OfflineArtwork extends StatelessWidget {
  const _OfflineArtwork({
    required this.artworkPath,
    this.audioPath,
    required this.size,
    required this.colorScheme,
  });

  final String artworkPath;
  final String? audioPath;
  final double size;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    // A cached artworkPath recorded long ago (e.g. into listening stats/
    // recommendations) can point at a file that's since been evicted, from
    // before the cache moved to a persistent directory. Re-extract it from
    // the source audio file on demand rather than showing a blank cover.
    if (!File(artworkPath).existsSync() && audioPath != null) {
      return FutureBuilder<String?>(
        future: reextractLocalArtwork(audioPath!),
        builder: (context, snapshot) {
          final resolvedPath = snapshot.data;
          if (resolvedPath == null) {
            return NullArtworkWidget(size: size, iconSize: 30);
          }
          return _buildImage(resolvedPath);
        },
      );
    }

    return _buildImage(artworkPath);
  }

  Widget _buildImage(String path) {
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          children: [
            Image.file(
              File(path),
              width: size,
              height: size,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) =>
                  NullArtworkWidget(size: size, iconSize: 30),
            ),
            Positioned(
              top: 3,
              right: 3,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: colorScheme.tertiaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  FluentIcons.cloud_off_24_filled,
                  size: 11,
                  color: colorScheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OnlineArtwork extends StatelessWidget {
  const _OnlineArtwork({
    required this.lowResImageUrl,
    required this.size,
    required this.isDurationAvailable,
    required this.colorScheme,
    required this.duration,
    required this.isOffline,
    required this.isLiked,
  });

  final String lowResImageUrl;
  final double size;
  final bool isDurationAvailable;
  final ColorScheme colorScheme;
  final dynamic duration;
  final bool isOffline;
  final bool isLiked;

  @override
  Widget build(BuildContext context) {
    final isImageSmall = lowResImageUrl.contains('default.jpg');

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          CachedNetworkImage(
            imageUrl: lowResImageUrl,
            width: size,
            height: size,
            fit: BoxFit.cover,
            memCacheWidth: 256,
            memCacheHeight: 256,
            imageBuilder: (context, imageProvider) => ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                children: [
                  Image(
                    image: imageProvider,
                    fit: isImageSmall ? BoxFit.fill : BoxFit.cover,
                    width: size,
                    height: size,
                    centerSlice: isImageSmall
                        ? const Rect.fromLTRB(1, 1, 1, 1)
                        : null,
                  ),
                  if (isOffline)
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorScheme.tertiaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          FluentIcons.cloud_off_24_filled,
                          size: 11,
                          color: colorScheme.onTertiaryContainer,
                        ),
                      ),
                    )
                  else if (isLiked)
                    Positioned(
                      top: 3,
                      right: 3,
                      child: Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          FluentIcons.heart_24_filled,
                          size: 11,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            errorWidget: (context, url, error) =>
                const NullArtworkWidget(iconSize: 30),
          ),
          if (isDurationAvailable && !isOffline)
            Positioned(
              bottom: 4,
              right: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.85,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  formatDuration(duration),
                  style: TextStyle(
                    color: colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ArtworkDisplay extends StatelessWidget {
  const _ArtworkDisplay({
    required this.lowResImageUrl,
    required this.artworkPath,
    this.audioPath,
    required this.size,
    required this.isDurationAvailable,
    required this.colorScheme,
    required this.offlineStatus,
    required this.likeStatus,
    required this.duration,
  });

  final String lowResImageUrl;
  final String? artworkPath;
  final String? audioPath;
  final double size;
  final bool isDurationAvailable;
  final ColorScheme colorScheme;
  final ValueListenable<bool> offlineStatus;
  final ValueListenable<bool> likeStatus;
  final dynamic duration;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: offlineStatus,
      builder: (_, isOffline, __) {
        // Local files (browsed via the Local files tab) also have a real
        // artworkPath even though they're never in the offline-downloads
        // library, so this doesn't gate on isOffline - any populated local
        // artwork path should be shown as a local file image.
        if (artworkPath != null && artworkPath!.isNotEmpty) {
          return _OfflineArtwork(
            artworkPath: artworkPath!,
            audioPath: audioPath,
            size: size,
            colorScheme: colorScheme,
          );
        }

        return ValueListenableBuilder<bool>(
          valueListenable: likeStatus,
          builder: (_, isLiked, __) {
            return _OnlineArtwork(
              lowResImageUrl: lowResImageUrl,
              size: size,
              isDurationAvailable: isDurationAvailable,
              colorScheme: colorScheme,
              duration: duration,
              isOffline: isOffline,
              isLiked: isLiked,
            );
          },
        );
      },
    );
  }
}
