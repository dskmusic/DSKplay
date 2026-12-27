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

import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/services/playlists_manager.dart';
import 'package:dskplay/services/spotify_csv_import.dart';
import 'package:dskplay/services/spotify_import_service.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/utilities/url_launcher.dart';
import 'package:dskplay/widgets/confirmation_dialog.dart';
import 'package:dskplay/widgets/mini_player_bottom_space.dart';
import 'package:file_picker/file_picker.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

/// Los tres exportadores de Spotify a CSV que entiende el parser. Los dos
/// primeros sacan una lista cada vez; TuneMyMusic puede volcar la biblioteca
/// entera (varias listas en un mismo archivo).
get _exporters => [
  (
    name: 'Chosic',
    url: 'https://www.chosic.com/spotify-playlist-exporter/',
    description:
        appL10n.uiChosicHelp,
  ),
  (
    name: 'Exportify',
    url: 'https://exportify.net/',
    description:
        appL10n.uiExportifyHelp,
  ),
  (
    name: 'TuneMyMusic',
    url: 'https://www.tunemymusic.com/',
    description:
        appL10n.uiTuneMyMusicHelp,
  ),
];

/// Importa listas de Spotify a partir del CSV de Chosic, Exportify o
/// TuneMyMusic: busca cada canción en YouTube y crea listas propias.
///
/// El trabajo lo lleva [SpotifyImportService], no esta pantalla, así que se
/// puede salir de aquí (o de la app) sin cortar la importación.
class SpotifyImportPage extends StatefulWidget {
  const SpotifyImportPage({super.key});

  @override
  State<SpotifyImportPage> createState() => _SpotifyImportPageState();
}

class _SpotifyImportPageState extends State<SpotifyImportPage> {
  final _nameController = TextEditingController();
  final _csvController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _csvController.dispose();
    super.dispose();
  }

  Future<void> _openExporter() async {
    final url = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(appL10n.uiWhichExportService),
            ),
            for (final exporter in _exporters)
              ListTile(
                leading: const Icon(FluentIcons.open_24_regular),
                title: Text(exporter.name),
                subtitle: Text(exporter.description),
                isThreeLine: true,
                onTap: () => Navigator.of(sheetContext).pop(exporter.url),
              ),
          ],
        ),
      ),
    );
    if (url != null) await launchURL(Uri.parse(url));
  }

  Future<void> _pickCsv() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['csv', 'txt'],
    );
    final file = result?.files.firstOrNull;
    final path = file?.path;
    if (path == null) return;

    String content;
    try {
      content = await File(path).readAsString();
    } catch (_) {
      // TuneMyMusic exporta en latin-1 y readAsString revienta con UTF-8.
      content = latin1.decode(await File(path).readAsBytes());
    }
    if (!mounted) return;
    setState(() {
      _csvController.text = content;
      if (_nameController.text.trim().isEmpty) {
        _nameController.text = file!.name.replaceAll(
          RegExp(r'\.(csv|txt)$', caseSensitive: false),
          '',
        );
      }
    });
  }

  Future<void> _import() async {
    final library = parseSpotifyCsv(_csvController.text);
    final playlists = library.playlists;
    final total = countSpotifyLibrary(library);
    if (total == 0) {
      showToast(
        context,
        appL10n.uiNoSongsInCsv,
        icon: FluentIcons.error_circle_24_regular,
      );
      return;
    }

    final typedName = _nameController.text.trim();
    // Con una sola lista manda el nombre que haya escrito el usuario; con
    // varias mandan los del CSV, que es lo que las distingue.
    if (playlists.length == 1 &&
        typedName.isEmpty &&
        (playlists.single.name ?? '').isEmpty) {
      showToast(context, appL10n.uiNameTheList);
      return;
    }

    final extras = [
      if (playlists.isNotEmpty) appL10n.uiListsCount(playlists.length),
      if (library.likedSongs.isNotEmpty)
        appL10n.uiLikedSongsCount(library.likedSongs.length),
      if (library.albums.isNotEmpty) appL10n.uiAlbumsCount(library.albums.length),
      if (library.artists.isNotEmpty) appL10n.uiArtistsCount(library.artists.length),
    ];
    final isLibrary =
        library.likedSongs.isNotEmpty ||
        library.albums.isNotEmpty ||
        library.artists.isNotEmpty;

    if (playlists.length > 1 || isLibrary) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => ConfirmationDialog(
          confirmationMessage:
              appL10n.uiCsvSummary(extras.join(', '), total),
          submitMessage: dialogContext.l10n!.confirm,
          onCancel: () => Navigator.of(dialogContext).pop(false),
          onSubmit: () => Navigator.of(dialogContext).pop(true),
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    final jobs = <SpotifyImportJob>[];
    for (final playlist in playlists) {
      var name = playlists.length == 1 && typedName.isNotEmpty
          ? typedName
          : (playlist.name ?? typedName);
      if (name.isEmpty) name = appL10n.uiImportedList;
      final (_, playlistId) = createCustomPlaylist(name, null, context);
      jobs.add((playlistId: playlistId, name: name, tracks: playlist.tracks));
    }

    unawaited(
      spotifyImportService.run(
        jobs,
        likedSongs: library.likedSongs,
        albums: library.albums,
        artists: library.artists,
      ),
    );
    showToast(
      context,
      appL10n.uiImportingItems(total),
      duration: const Duration(seconds: 5),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(appL10n.uiImportSpotify)),
      body: ValueListenableBuilder<SpotifyImportProgress?>(
        valueListenable: spotifyImportService.progress,
        builder: (context, progress, _) {
          final running = progress?.running ?? false;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(
                appL10n.uiSpotifyIntro,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: running ? null : _openExporter,
                icon: const Icon(FluentIcons.open_24_regular),
                label: Text(appL10n.uiOpenExporter),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: running ? null : _pickCsv,
                icon: const Icon(FluentIcons.document_add_24_regular),
                label: Text(appL10n.uiChooseCsv),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _nameController,
                enabled: !running,
                decoration: InputDecoration(
                  labelText: appL10n.uiListName,
                  helperText:
                      appL10n.uiSeveralListsHint,
                  filled: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _csvController,
                enabled: !running,
                minLines: 6,
                maxLines: 12,
                decoration: InputDecoration(
                  labelText: appL10n.uiPasteCsv,
                  alignLabelWithHint: true,
                  filled: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              if (running)
                _RunningSection(progress: progress!)
              else ...[
                if (progress != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      appL10n.uiImportedCount(progress.added, progress.total, progress.playlistName),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                FilledButton.icon(
                  onPressed: _import,
                  icon: const Icon(FluentIcons.arrow_import_24_regular),
                  label: Text(appL10n.uiImport),
                ),
              ],
              const MiniPlayerBottomSpace(),
            ],
          );
        },
      ),
    );
  }
}

class _RunningSection extends StatelessWidget {
  const _RunningSection({required this.progress});

  final SpotifyImportProgress progress;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        LinearProgressIndicator(value: progress.fraction),
        const SizedBox(height: 8),
        Text(
          appL10n.uiSearchingProgress(progress.done, progress.total, progress.added),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: spotifyImportService.cancel,
          child: Text(appL10n.cancel),
        ),
      ],
    );
  }
}
