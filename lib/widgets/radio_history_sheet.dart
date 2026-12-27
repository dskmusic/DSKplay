import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/screens/search_page.dart';
import 'package:dskplay/services/radio_song_info.dart';
import 'package:dskplay/services/router_service.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/widgets/confirmation_dialog.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

/// Cierra lo que haya encima y lanza [query] en el buscador.
void searchInApp(BuildContext context, String query) {
  pendingSearchQuery.value = query.trim();
  Navigator.of(context).pop();
  NavigationManager.router.go(NavigationManager.searchPath);
}

/// Pide confirmacion antes de quitar una cancion de favoritas.
Future<bool> confirmRemoveFavorite(BuildContext context) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => ConfirmationDialog(
      confirmationMessage: dialogContext.l10n!.removeFromFavoritesConfirm,
      submitMessage: dialogContext.l10n!.remove,
      isDangerous: true,
      onCancel: () => Navigator.of(dialogContext).pop(false),
      onSubmit: () => Navigator.of(dialogContext).pop(true),
    ),
  );
  return confirmed == true;
}

String _label(Map song) {
  final artist = song['artist'] as String?;
  final title = song['title'] as String;
  return artist == null ? title : '$artist - $title';
}

Widget _songList(
  BuildContext sheetContext,
  List<Map> songs,
  Widget Function(Map song) trailing,
) {
  return ListView.builder(
    itemCount: songs.length,
    itemBuilder: (context, index) {
      final song = songs[index];
      final artist = song['artist'] as String?;
      return ListTile(
        title: Text(song['title'] as String),
        subtitle: artist == null ? null : Text(artist),
        trailing: trailing(song),
        onTap: () => Navigator.of(sheetContext).pop(_label(song)),
      );
    },
  );
}

Future<void> showRadioHistory(BuildContext context, String stationId) async {
  final picked = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.7,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              TabBar(
                tabs: [
                  Tab(text: appL10n.uiHistory),
                  Tab(text: appL10n.uiFavorites),
                ],
              ),
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: radioFavoritesRevision,
                  builder: (context, _, __) => TabBarView(
                    children: [
                      _songList(
                        sheetContext,
                        radioSongHistory(stationId),
                        (song) => Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isRadioSongFavorite(
                              stationId,
                              song['artist'] as String?,
                              song['title'] as String,
                            ))
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Icon(
                                  FluentIcons.heart_24_filled,
                                  size: 16,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                            Text(
                              DateFormat.Hm().format(
                                DateTime.fromMillisecondsSinceEpoch(
                                  song['at'] as int,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      _songList(
                        sheetContext,
                        radioSongFavorites(stationId),
                        (song) => IconButton(
                          icon: const Icon(FluentIcons.heart_24_filled),
                          tooltip: appL10n.uiRemoveFromFavorites,
                          onPressed: () async {
                            if (!await confirmRemoveFavorite(context)) return;
                            setRadioSongFavorite(
                              stationId,
                              song['artist'] as String?,
                              song['title'] as String,
                              favorite: false,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;

  final search = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      content: Text(picked),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(appL10n.uiCopy),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(appL10n.search),
        ),
      ],
    ),
  );
  if (search == null || !context.mounted) return;

  if (search) {
    searchInApp(context, picked.replaceFirst(' - ', ' '));
  } else {
    await Clipboard.setData(ClipboardData(text: picked));
    if (context.mounted) showToast(context, appL10n.copiedToClipboard);
  }
}
