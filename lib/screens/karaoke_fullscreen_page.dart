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

import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/services/lyrics_export_service.dart';
import 'package:dskplay/services/lyrics_manager.dart';
import 'package:dskplay/services/lyrics_translation_service.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/widgets/now_playing/now_playing_artwork.dart'
    show exportLyricsToPdfFlow;
import 'package:dskplay/services/settings_manager.dart';
import 'package:dskplay/widgets/now_playing/karaoke_color_dialog.dart';
import 'package:dskplay/widgets/now_playing/karaoke_lyrics_view.dart';
import 'package:dskplay/widgets/playback_icon_button.dart';
import 'package:dskplay/widgets/position_slider.dart';
import 'package:dskplay/widgets/seasonal_decor.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

// Fullscreen lyrics view, mainly meant for karaoke mode: keeps the screen
// awake while open and exits (disabling the wakelock again) on the device's
// back button, same as any normal pushed route.
class KaraokeFullscreenPage extends StatefulWidget {
  const KaraokeFullscreenPage({
    super.key,
    required this.result,
    required this.karaokeEnabled,
    this.title = '',
    this.artist = '',
  });

  final LyricsResult result;
  final bool karaokeEnabled;
  final String title;
  final String artist;

  @override
  State<KaraokeFullscreenPage> createState() => _KaraokeFullscreenPageState();
}

class _KaraokeFullscreenPageState extends State<KaraokeFullscreenPage> {
  late bool _karaokeEnabled =
      widget.karaokeEnabled && widget.result.hasSyncedLyrics;

  double _previousDecor = 1;

  // Letra traducida (null = mostrando el original).
  LyricsResult? _translated;
  bool _translating = false;

  LyricsResult get _shown => _translated ?? widget.result;

  Future<void> _toggleTranslate() async {
    if (_translated != null) {
      setState(() => _translated = null);
      return;
    }
    if (_translating) return;
    setState(() => _translating = true);
    try {
      final synced = widget.result.syncedLines;
      final lines = synced != null
          ? [for (final l in synced) l.text]
          : widget.result.plainText.split('\n');
      final out = await translateLinesToSpanish(lines);
      if (!mounted) return;
      if (out == null) {
        showToast(context, appL10n.uiTranslateUnsupported);
      } else {
        setState(() {
          _translated = LyricsResult(
            plainText: out.join('\n'),
            source: widget.result.source,
            syncedLines: synced == null
                ? null
                : [
                    for (var i = 0; i < synced.length; i++)
                      LyricLine(synced[i].timestamp, out[i]),
                  ],
          );
        });
      }
    } on LyricsAlreadySpanish {
      if (mounted) showToast(context, appL10n.uiLyricsAlreadySpanish);
    } catch (_) {
      if (mounted) {
        showToast(context, appL10n.uiTranslateFailed);
      }
    } finally {
      if (mounted) setState(() => _translating = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(
      ClipboardData(text: '${_shown.plainText}\n\n$lyricsFooter'),
    );
    if (mounted) showToast(context, appL10n.uiLyricsCopied);
  }

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _previousDecor = decorIntensity.value;
    decorIntensity.value = 0;
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    decorIntensity.value = _previousDecor;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: _karaokeEnabled
          ? karaokeBackgroundColor.value
          : colorScheme.surface,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: _karaokeEnabled
                  ? KaraokeLyricsView(lines: _shown.syncedLines!)
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(32),
                      physics: const BouncingScrollPhysics(),
                      child: Center(
                        child: Text(
                          _shown.plainText,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w500,
                            height: 1.6,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
            ),
            Positioned(
              left: 8,
              top: 8,
              child: _CircleIconButton(
                icon: FluentIcons.dismiss_24_regular,
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 8,
                children: [
                  _translating
                      ? const SizedBox(
                          width: 42,
                          height: 42,
                          child: Padding(
                            padding: EdgeInsets.all(10),
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : _CircleIconButton(
                          icon: _translated != null
                              ? FluentIcons.translate_24_filled
                              : FluentIcons.translate_24_regular,
                          onTap: _toggleTranslate,
                        ),
                  _CircleIconButton(
                    icon: FluentIcons.copy_24_regular,
                    onTap: _copy,
                  ),
                  _CircleIconButton(
                    icon: FluentIcons.document_pdf_24_regular,
                    onTap: () => exportLyricsToPdfFlow(
                      context,
                      title: widget.title,
                      artist: widget.artist,
                      lyrics: _shown.plainText,
                    ),
                  ),
                ],
              ),
            ),
            if (widget.result.hasSyncedLyrics)
              Positioned(
                right: 8,
                top: 8,
                child: Column(
                  spacing: 8,
                  children: [
                    _CircleIconButton(
                      icon: _karaokeEnabled
                          ? FluentIcons.mic_sparkle_24_filled
                          : FluentIcons.mic_sparkle_24_regular,
                      onTap: () =>
                          setState(() => _karaokeEnabled = !_karaokeEnabled),
                    ),
                    if (_karaokeEnabled)
                      _CircleIconButton(
                        icon: FluentIcons.options_24_regular,
                        onTap: () => showKaraokeColorSettingsDialog(context),
                      ),
                  ],
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _FullscreenTransportBar(colorScheme: colorScheme),
            ),
          ],
        ),
      ),
    );
  }
}

class _FullscreenTransportBar extends StatelessWidget {
  const _FullscreenTransportBar({required this.colorScheme});
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0),
            Colors.black.withValues(alpha: 0.35),
          ],
        ),
      ),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Colors.white),
        child: Theme(
          data: theme.copyWith(
            sliderTheme: theme.sliderTheme.copyWith(
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
              overlayColor: Colors.white24,
            ),
          ),
          child: Row(
            children: [
              PlaybackIconButton(
                iconSize: 24,
                iconColor: Colors.white,
                backgroundColor: Colors.white.withValues(alpha: 0.2),
              ),
              const SizedBox(width: 12),
              const Expanded(child: PositionSlider()),
            ],
          ),
        ),
      ),
    );
  }
}

class _CircleIconButton extends StatelessWidget {
  const _CircleIconButton({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.35),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
