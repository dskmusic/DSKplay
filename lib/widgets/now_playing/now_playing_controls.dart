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

import 'package:audio_service/audio_service.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/main.dart';
import 'package:dskplay/services/io_service.dart';
import 'package:dskplay/services/playlists_manager.dart';
import 'package:dskplay/services/router_service.dart';
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/utilities/app_utils.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/widgets/now_playing/marquee_text_widget.dart';
import 'package:dskplay/widgets/now_playing/now_playing_artwork.dart';
import 'package:dskplay/widgets/playback_icon_button.dart';
import 'package:dskplay/widgets/position_slider.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

/// Titulo y artista de una emisora en directo (sin barra ni botones).
class LiveTitle extends StatelessWidget {
  const LiveTitle({super.key, required this.size, required this.metadata});

  final Size size;
  final MediaItem metadata;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    Widget line(String text, Color color, double fontSize, FontWeight weight) =>
        GestureDetector(
          onTap: () async {
            await Clipboard.setData(ClipboardData(text: text));
            if (context.mounted) {
              showToast(context, context.l10n!.copiedToClipboard);
            }
          },
          child: MarqueeTextWidget(
            text: text,
            fontColor: color,
            fontSize: fontSize,
            fontWeight: weight,
          ),
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          line(
            metadata.title,
            colorScheme.secondary,
            getResponsiveTitleFontSize(size),
            FontWeight.bold,
          ),
          const SizedBox(height: 8),
          if (metadata.artist != null)
            line(
              metadata.artist!,
              colorScheme.onSurfaceVariant,
              getResponsiveArtistFontSize(size),
              FontWeight.w500,
            ),
        ],
      ),
    );
  }
}

class NowPlayingControls extends StatelessWidget {
  const NowPlayingControls({
    super.key,
    required this.size,
    required this.audioId,
    required this.adjustedIconSize,
    required this.adjustedMiniIconSize,
    required this.metadata,
  });

  final Size size;
  final dynamic audioId;
  final double adjustedIconSize;
  final double adjustedMiniIconSize;
  final MediaItem metadata;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDesktop = size.width > 800;

    final titleFontSize = getResponsiveTitleFontSize(size);
    final artistFontSize = getResponsiveArtistFontSize(size);
    final isPodcastEpisode = metadata.extras?['isPodcastEpisode'] == true;
    final canOpenArtist = _canOpenArtist(metadata);

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.maxHeight;
        final isCompact = availableHeight < 280;
        final isVeryCompact = availableHeight < 200;

        final spacing = isVeryCompact
            ? 2.0
            : isCompact
            ? 4.0
            : 8.0;
        final iconScale = isVeryCompact
            ? 0.65
            : isCompact
            ? 0.75
            : 1.0;
        final fontScale = isCompact ? 0.9 : 1.0;

        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isCompact) const Spacer(),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isDesktop ? 16 : 24,
                vertical: spacing,
              ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPress: isPodcastEpisode
                    ? () => openCurrentPodcastEpisodeList(context)
                    : canOpenArtist
                    ? () => _openArtistPage(context, metadata)
                    : null,
                // Extra vertical padding widens the tap target beyond the
                // text's own tight bounds, since title+artist together are
                // still a short, easy-to-miss strip otherwise.
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: () => _copyToClipboard(context, metadata.title),
                        child: MarqueeTextWidget(
                          text: metadata.title,
                          fontColor: colorScheme.secondary,
                          fontSize: titleFontSize * fontScale,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      SizedBox(height: spacing),
                      if (metadata.artist != null)
                        GestureDetector(
                          onTap: () =>
                              _copyToClipboard(context, metadata.artist!),
                          child: MarqueeTextWidget(
                            text: metadata.artist!,
                            fontColor: colorScheme.onSurfaceVariant,
                            fontSize: artistFontSize * fontScale,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            _buildSourceLink(context, colorScheme),
            if (!isCompact) const Spacer(),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: isDesktop ? 400 : constraints.maxWidth,
              ),
              child: const PositionSlider(),
            ),
            SizedBox(height: spacing),
            PlayerControlButtons(
              metadata: metadata,
              iconSize: adjustedIconSize * iconScale,
              miniIconSize: adjustedMiniIconSize * iconScale,
            ),
            if (!isCompact) const Spacer(),
          ],
        );
      },
    );
  }

  Future<void> _copyToClipboard(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showToast(context, context.l10n!.copiedToClipboard);
  }

  /// Enlace a la lista, album o artista del que salio lo que suena ahora.
  /// Se oculta solo cuando la reproduccion no viene de ninguna lista (radio,
  /// cola manual...), asi que no ocupa sitio cuando no aporta nada.
  Widget _buildSourceLink(BuildContext context, ColorScheme colorScheme) {
    // Un episodio de podcast se escucha por el podcast, no por la lista de la
    // que salio: en este sitio se enseña el podcast y lleva a sus episodios.
    if (metadata.extras?['isPodcastEpisode'] == true) {
      final podcastTitle =
          (audioHandler.currentPlayingPodcast?.podcastTitle ??
                  audioHandler.pendingPodcastResume?.podcastTitle ??
                  metadata.album ??
                  metadata.artist ??
                  '')
              .trim();
      if (podcastTitle.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: TextButton.icon(
          onPressed: () => openCurrentPodcastEpisodeList(context),
          icon: const Icon(FluentIcons.headphones_24_regular, size: 16),
          label: Text(
            podcastTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          style: TextButton.styleFrom(
            foregroundColor: colorScheme.primary,
            visualDensity: VisualDensity.compact,
          ),
        ),
      );
    }

    return ValueListenableBuilder<Map?>(
      valueListenable: nowPlayingSource,
      builder: (context, source, _) {
        final sourceTitle = source?['title']?.toString().trim() ?? '';
        final sourceId = source?['ytid']?.toString().trim() ?? '';
        final sourceRoute = source?['route']?.toString().trim() ?? '';
        // Las listas de la biblioteca (gustadas, recientes, descargadas) no
        // tienen ytid, pero si una ruta propia a la que volver.
        if (sourceTitle.isEmpty || (sourceId.isEmpty && sourceRoute.isEmpty)) {
          return const SizedBox.shrink();
        }
        // Si la lista vive en una carpeta, se enseña tambien: ubica mejor lo
        // que suena que el titulo solo.
        final folderName = findFolderForPlaylist(
          sourceId,
        )?['name']?.toString().trim();
        final label = folderName == null || folderName.isEmpty
            ? sourceTitle
            : '$folderName › $sourceTitle';
        final isLocalFolder = sourceRoute.startsWith(
          NavigationManager.localFilesPath,
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: TextButton.icon(
            onPressed: () => _openSource(context, source!),
            icon: Icon(
              isLocalFolder
                  ? FluentIcons.folder_24_regular
                  : source!['isArtist'] == true
                  ? FluentIcons.mic_24_regular
                  : source['isAlbum'] == true
                  ? FluentIcons.cd_16_regular
                  : FluentIcons.text_bullet_list_24_regular,
              size: 16,
            ),
            label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            style: TextButton.styleFrom(
              foregroundColor: colorScheme.primary,
              visualDensity: VisualDensity.compact,
            ),
          ),
        );
      },
    );
  }

  void _openSource(BuildContext context, Map source) {
    final id = source['ytid']?.toString() ?? '';
    final route = source['route']?.toString() ?? '';
    if (id.isEmpty && route.isEmpty) return;
    final router = GoRouter.of(context);
    final basePath = _artistRouteBasePath(context);
    final isArtist = source['isArtist'] == true;

    if (id.isEmpty) {
      Navigator.of(context).pop();
      // Los archivos locales viven en su propia pestana: se cambia de rama y
      // la pagina abre la carpeta guardada en la ruta.
      final uri = Uri.parse(route);
      if (uri.path == NavigationManager.localFilesPath) {
        localFilesPendingFolder.value = uri.queryParameters['path'];
        router.go(NavigationManager.localFilesPath);
        return;
      }
      unawaited(router.push(route));
      return;
    }

    Navigator.of(context).pop();
    unawaited(
      isArtist
          ? router.push(
              '$basePath/artist/${Uri.encodeComponent(id)}',
              extra: {...source, 'list': []},
            )
          : router.push('$basePath/playlist/${Uri.encodeComponent(id)}'),
    );
  }

  bool _canOpenArtist(MediaItem metadata) {
    final info = _extractArtistInfo(metadata);
    return !offlineMode.value &&
        (info.artist.isNotEmpty ||
            info.artistId.isNotEmpty ||
            info.sourceSongId.isNotEmpty);
  }

  void _openArtistPage(BuildContext context, MediaItem metadata) {
    final info = _extractArtistInfo(metadata);
    final lookup = info.artistId.isNotEmpty
        ? info.artistId
        : info.artist.isNotEmpty
        ? info.artist
        : info.sourceSongId;

    if (lookup.isEmpty) return;

    final router = GoRouter.of(context);
    final basePath = _artistRouteBasePath(context);
    final artistData = {
      'ytid': info.artistId.isNotEmpty ? info.artistId : lookup,
      if (info.artist.isNotEmpty) 'title': info.artist,
      if (info.sourceSongId.isNotEmpty) 'sourceSongId': info.sourceSongId,
      if (info.videoAuthor.isNotEmpty) 'videoAuthor': info.videoAuthor,
      'source': 'youtube-artist',
      'isArtist': true,
      'list': [],
    };

    Navigator.of(context).pop();
    unawaited(
      router.push(
        '$basePath/artist/${Uri.encodeComponent(lookup)}',
        extra: artistData,
      ),
    );
  }

  ({String artist, String artistId, String sourceSongId, String videoAuthor})
  _extractArtistInfo(MediaItem metadata) {
    return (
      artist: metadata.artist?.trim() ?? '',
      artistId: metadata.extras?['artistId']?.toString().trim() ?? '',
      sourceSongId: metadata.extras?['ytid']?.toString().trim() ?? '',
      videoAuthor: metadata.extras?['videoAuthor']?.toString().trim() ?? '',
    );
  }

  String _artistRouteBasePath(BuildContext context) {
    try {
      final currentPath = GoRouterState.of(context).uri.path;
      if (currentPath.startsWith(NavigationManager.searchPath)) {
        return NavigationManager.searchPath;
      }
      if (currentPath.startsWith(NavigationManager.libraryPath)) {
        return NavigationManager.libraryPath;
      }
    } catch (_) {}

    return NavigationManager.homePath;
  }
}

class PlayerControlButtons extends StatelessWidget {
  const PlayerControlButtons({
    super.key,
    required this.metadata,
    required this.iconSize,
    required this.miniIconSize,
  });
  final MediaItem metadata;
  final double iconSize;
  final double miniIconSize;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final responsiveIconSize = screenWidth < 360 ? iconSize * 0.85 : iconSize;
    final responsiveMiniIconSize = screenWidth < 360
        ? miniIconSize * 0.85
        : miniIconSize;
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final isTight = maxWidth < 360;
        final isUltraTight = maxWidth < 320;

        final horizontalPadding = isUltraTight
            ? 10.0
            : isTight
            ? 14.0
            : 20.0;
        final buttonSpacing = isUltraTight
            ? 6.0
            : isTight
            ? 10.0
            : screenWidth < 360
            ? 8.0
            : 16.0;
        final minButtonSize = isUltraTight
            ? 38.0
            : isTight
            ? 42.0
            : 46.0;
        final buttonPadding = EdgeInsets.all(
          isUltraTight
              ? 6.0
              : isTight
              ? 8.0
              : 10.0,
        );

        final buttonConstraints = BoxConstraints(
          minWidth: minButtonSize,
          minHeight: minButtonSize,
        );

        final controlIconSize =
            responsiveIconSize *
            (isUltraTight
                ? 0.75
                : isTight
                ? 0.85
                : 0.92);
        final miniControlSize =
            responsiveMiniIconSize *
            (isUltraTight
                ? 0.8
                : isTight
                ? 0.9
                : 1.0);
        final playPadding = EdgeInsets.all(
          responsiveIconSize *
              (isUltraTight
                  ? 0.30
                  : isTight
                  ? 0.36
                  : 0.45),
        );

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          child: Row(
            children: <Widget>[
              _buildShuffleButton(
                context,
                colorScheme,
                miniControlSize,
                buttonConstraints,
                buttonPadding,
              ),
              SizedBox(width: buttonSpacing),
              Expanded(
                child: Center(
                  child: _PlaybackControlsRow(
                    metadata: metadata,
                    colorScheme: colorScheme,
                    buttonConstraints: buttonConstraints,
                    buttonPadding: buttonPadding,
                    controlIconSize: controlIconSize,
                    buttonSpacing: buttonSpacing,
                    minButtonSize: minButtonSize,
                    playPadding: playPadding,
                  ),
                ),
              ),
              SizedBox(width: buttonSpacing),
              _buildRepeatButton(
                context,
                colorScheme,
                miniControlSize,
                buttonConstraints,
                buttonPadding,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildShuffleButton(
    BuildContext context,
    ColorScheme colorScheme,
    double size,
    BoxConstraints buttonConstraints,
    EdgeInsets buttonPadding,
  ) {
    return ValueListenableBuilder<bool>(
      valueListenable: shuffleNotifier,
      builder: (_, value, __) {
        return IconButton(
          icon: Icon(
            value
                ? FluentIcons.arrow_shuffle_24_filled
                : FluentIcons.arrow_shuffle_off_24_regular,
            color: value ? colorScheme.onPrimary : colorScheme.onSurfaceVariant,
          ),
          tooltip: context.l10n!.shuffle,
          iconSize: size,
          constraints: buttonConstraints,
          padding: buttonPadding,
          style: IconButton.styleFrom(
            backgroundColor: value
                ? colorScheme.primary
                : colorScheme.surfaceContainerHighest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: () {
            audioHandler.setShuffleMode(
              value
                  ? AudioServiceShuffleMode.none
                  : AudioServiceShuffleMode.all,
            );
          },
        );
      },
    );
  }

  Widget _buildRepeatButton(
    BuildContext context,
    ColorScheme colorScheme,
    double size,
    BoxConstraints buttonConstraints,
    EdgeInsets buttonPadding,
  ) {
    return StreamBuilder<List<MediaItem>>(
      stream: audioHandler.queue,
      builder: (context, snapshot) {
        final queue = snapshot.data ?? [];
        return ValueListenableBuilder<AudioServiceRepeatMode>(
          valueListenable: repeatNotifier,
          builder: (_, repeatMode, __) {
            final isActive = repeatMode != AudioServiceRepeatMode.none;

            return IconButton(
              icon: Icon(
                repeatMode == AudioServiceRepeatMode.one
                    ? FluentIcons.arrow_repeat_1_24_filled
                    : isActive
                    ? FluentIcons.arrow_repeat_all_24_filled
                    : FluentIcons.arrow_repeat_all_off_24_regular,
                color: isActive
                    ? colorScheme.onPrimary
                    : colorScheme.onSurfaceVariant,
              ),
              tooltip: context.l10n!.repeat,
              iconSize: size,
              constraints: buttonConstraints,
              padding: buttonPadding,
              style: IconButton.styleFrom(
                backgroundColor: isActive
                    ? colorScheme.primary
                    : colorScheme.surfaceContainerHighest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: () {
                final AudioServiceRepeatMode newMode;
                if (repeatMode == AudioServiceRepeatMode.none) {
                  newMode = queue.length <= 1
                      ? AudioServiceRepeatMode.one
                      : AudioServiceRepeatMode.all;
                } else if (repeatMode == AudioServiceRepeatMode.all) {
                  newMode = AudioServiceRepeatMode.one;
                } else {
                  newMode = AudioServiceRepeatMode.none;
                }
                repeatNotifier.value = newMode;
                audioHandler.setRepeatMode(newMode);
              },
            );
          },
        );
      },
    );
  }
}

class _PlaybackControlsRow extends StatelessWidget {
  const _PlaybackControlsRow({
    required this.metadata,
    required this.colorScheme,
    required this.buttonConstraints,
    required this.buttonPadding,
    required this.controlIconSize,
    required this.buttonSpacing,
    required this.minButtonSize,
    required this.playPadding,
  });

  final MediaItem metadata;
  final ColorScheme colorScheme;
  final BoxConstraints buttonConstraints;
  final EdgeInsets buttonPadding;
  final double controlIconSize;
  final double buttonSpacing;
  final double minButtonSize;
  final EdgeInsets playPadding;

  static const _podcastSeekStep = Duration(minutes: 1);

  void _seekPodcastBy(Duration step) {
    final player = audioHandler.audioPlayer;
    final duration = player.duration ?? Duration.zero;
    var target = player.position + step;
    if (target < Duration.zero) target = Duration.zero;
    if (target > duration) target = duration;
    audioHandler.seek(target);
  }

  @override
  Widget build(BuildContext context) {
    final isPodcastEpisode = metadata.extras?['isPodcastEpisode'] == true;

    return StreamBuilder<List<MediaItem>>(
      stream: audioHandler.queue,
      builder: (context, snapshot) {
        return ValueListenableBuilder<AudioServiceRepeatMode>(
          valueListenable: repeatNotifier,
          builder: (_, repeatMode, __) {
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isPodcastEpisode)
                    _PlaybackControlButton(
                      icon: FluentIcons.rewind_24_regular,
                      isEnabled: true,
                      tooltip: context.l10n!.rewind1Minute,
                      onPressed: () => _seekPodcastBy(-_podcastSeekStep),
                      seekDirection: -1,
                      colorScheme: colorScheme,
                      buttonConstraints: buttonConstraints,
                      buttonPadding: buttonPadding,
                      controlIconSize: controlIconSize,
                      minButtonSize: minButtonSize,
                    )
                  else
                    _PlaybackControlButton(
                      icon: FluentIcons.previous_24_regular,
                      isEnabled:
                          audioHandler.hasPrevious ||
                          repeatMode != AudioServiceRepeatMode.none,
                      tooltip: context.l10n!.skipToPrevious,
                      onPressed: () => audioHandler.skipToPrevious(),
                      seekDirection: -1,
                      colorScheme: colorScheme,
                      buttonConstraints: buttonConstraints,
                      buttonPadding: buttonPadding,
                      controlIconSize: controlIconSize,
                      minButtonSize: minButtonSize,
                    ),
                  SizedBox(width: buttonSpacing),
                  PlaybackIconButton(
                    iconColor: colorScheme.onPrimary,
                    backgroundColor: colorScheme.primary,
                    iconSize: controlIconSize,
                    padding: playPadding,
                  ),
                  SizedBox(width: buttonSpacing),
                  if (isPodcastEpisode)
                    _PlaybackControlButton(
                      icon: FluentIcons.fast_forward_24_regular,
                      isEnabled: true,
                      tooltip: context.l10n!.fastForward1Minute,
                      onPressed: () => _seekPodcastBy(_podcastSeekStep),
                      seekDirection: 1,
                      colorScheme: colorScheme,
                      buttonConstraints: buttonConstraints,
                      buttonPadding: buttonPadding,
                      controlIconSize: controlIconSize,
                      minButtonSize: minButtonSize,
                    )
                  else
                    _PlaybackControlButton(
                      icon: FluentIcons.next_24_regular,
                      isEnabled:
                          audioHandler.hasNext ||
                          repeatMode == AudioServiceRepeatMode.one,
                      tooltip: context.l10n!.skipToNext,
                      onPressed: () => repeatMode == AudioServiceRepeatMode.one
                          ? audioHandler.playAgain()
                          : audioHandler.skipToNext(),
                      seekDirection: 1,
                      colorScheme: colorScheme,
                      buttonConstraints: buttonConstraints,
                      buttonPadding: buttonPadding,
                      controlIconSize: controlIconSize,
                      minButtonSize: minButtonSize,
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _PlaybackControlButton extends StatefulWidget {
  const _PlaybackControlButton({
    required this.icon,
    required this.isEnabled,
    required this.tooltip,
    required this.onPressed,
    required this.colorScheme,
    required this.buttonConstraints,
    required this.buttonPadding,
    required this.controlIconSize,
    required this.minButtonSize,
    this.seekDirection,
  });

  final IconData icon;
  final bool isEnabled;
  final String tooltip;
  final VoidCallback onPressed;
  final ColorScheme colorScheme;
  final BoxConstraints buttonConstraints;
  final EdgeInsets buttonPadding;
  final double controlIconSize;
  final double minButtonSize;

  /// -1 to rewind and +1 to fast-forward continuously while the button is
  /// held down (still playing); null disables press-and-hold seeking,
  /// leaving only the normal tap action.
  final int? seekDirection;

  @override
  State<_PlaybackControlButton> createState() => _PlaybackControlButtonState();
}

class _PlaybackControlButtonState extends State<_PlaybackControlButton> {
  static const _seekStep = Duration(seconds: 3);
  static const _seekInterval = Duration(milliseconds: 400);
  Timer? _seekTimer;

  void _seekOnce() {
    final direction = widget.seekDirection;
    if (direction == null) return;

    final player = audioHandler.audioPlayer;
    final duration = player.duration ?? Duration.zero;
    var target = player.position + _seekStep * direction;
    if (target < Duration.zero) target = Duration.zero;
    if (target > duration) target = duration;
    audioHandler.seek(target);
  }

  void _startSeeking() {
    if (widget.seekDirection == null) return;
    _seekOnce();
    _seekTimer = Timer.periodic(_seekInterval, (_) => _seekOnce());
  }

  void _stopSeeking() {
    _seekTimer?.cancel();
    _seekTimer = null;
  }

  @override
  void dispose() {
    _seekTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final button = IconButton(
      icon: Icon(
        widget.icon,
        color: widget.isEnabled
            ? widget.colorScheme.onSurface
            : widget.colorScheme.onSurface.withValues(alpha: 0.3),
      ),
      tooltip: widget.tooltip,
      constraints: widget.buttonConstraints,
      iconSize: widget.controlIconSize * 0.65,
      onPressed: widget.isEnabled ? widget.onPressed : null,
      style: IconButton.styleFrom(
        backgroundColor: widget.colorScheme.surfaceContainerHighest,
        disabledBackgroundColor: widget.colorScheme.surfaceContainerHighest,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        padding: widget.buttonPadding,
        minimumSize: Size(widget.minButtonSize, widget.minButtonSize),
      ),
    );

    if (widget.seekDirection == null || !widget.isEnabled) return button;

    return GestureDetector(
      onLongPressStart: (_) => _startSeeking(),
      onLongPressEnd: (_) => _stopSeeking(),
      onLongPressCancel: _stopSeeking,
      child: button,
    );
  }
}
