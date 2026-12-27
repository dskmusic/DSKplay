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

import 'package:dskplay/constants/app_constants.dart';
import 'package:dskplay/database/radio_stations.db.dart';
import 'package:dskplay/extensions/l10n.dart';
import 'package:dskplay/main.dart';
import 'package:dskplay/models/radio_model.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/services/radio_search_service.dart';
import 'package:dskplay/utilities/artwork_provider.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/widgets/custom_bar.dart';
import 'package:dskplay/widgets/mini_player_bottom_space.dart';
import 'package:dskplay/widgets/radio_station_dialog.dart';
import 'package:dskplay/widgets/radio_station_card.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:dskplay/widgets/radio_history_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:share_plus/share_plus.dart';

class RadioStationsPage extends StatelessWidget {
  const RadioStationsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n!.radioStations),
        actions: [
          IconButton(
            icon: const Icon(FluentIcons.search_24_regular),
            tooltip: context.l10n!.search,
            onPressed: () => showSearch<void>(
              context: context,
              delegate: _StationSearch(context.l10n!.search),
            ),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          userHiddenRadioStationIds,
          userCustomRadioStations,
          userLikedRadioStations,
          userRadioStationOrder,
          userRadioStationOverrides,
        ]),
        builder: (context, _) {
          final likedStations = userLikedRadioStations.value;
          final allStations = _orderedStations();
          final orderedIds = [for (final s in allStations) s.id];

          return SingleChildScrollView(
            padding: commonSingleChildScrollViewPadding,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: CustomBar(
                    context.l10n!.addRadioStation,
                    FluentIcons.add_circle_24_regular,
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _showAddStationChoice(context),
                  ),
                ),
                if (allStations.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: Center(child: Text(context.l10n!.noRadioStations)),
                  )
                else
                  ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    buildDefaultDragHandles: false,
                    itemCount: allStations.length,
                    onReorderItem: (oldIndex, newIndex) {
                      final stationId = allStations[oldIndex].id;
                      reorderRadioStation(
                        stationId,
                        newIndex,
                        allStations.map((s) => s.id).toList(),
                      );
                    },
                    itemBuilder: (context, index) {
                      final station = allStations[index];
                      final isCustom = !radioStationsDB.contains(station);

                      final removeDismissible = DismissiblePane(
                        dismissThreshold: 0.28,
                        closeOnCancel: true,
                        confirmDismiss: () =>
                            _askRemoveConfirmation(context, station),
                        onDismissed: () =>
                            _removeStation(station, isCustom: isCustom),
                      );
                      final removeAction = SlidableAction(
                        onPressed: (_) => _confirmRemoveStation(
                          context,
                          station,
                          isCustom: isCustom,
                        ),
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.errorContainer,
                        foregroundColor: Theme.of(
                          context,
                        ).colorScheme.onErrorContainer,
                        icon: FluentIcons.delete_24_regular,
                        label: appL10n.delete,
                      );

                      final shareAction = SlidableAction(
                        onPressed: (_) => _shareStation(station),
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.primaryContainer,
                        foregroundColor: Theme.of(
                          context,
                        ).colorScheme.onPrimaryContainer,
                        icon: FluentIcons.share_24_regular,
                        label: context.l10n!.share,
                      );

                      return Padding(
                        key: ValueKey(station.id),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Slidable(
                          key: ValueKey('radio_${station.id}'),
                          startActionPane: ActionPane(
                            motion: const DrawerMotion(),
                            extentRatio: 0.28,
                            // El gesto completo comparte y la
                            // fila vuelve a su sitio.
                            dismissible: DismissiblePane(
                              dismissThreshold: 0.28,
                              closeOnCancel: true,
                              confirmDismiss: () async {
                                unawaited(_shareStation(station));
                                return false;
                              },
                              onDismissed: () {},
                            ),
                            children: [shareAction],
                          ),
                          endActionPane: ActionPane(
                            motion: const DrawerMotion(),
                            extentRatio: 0.28,
                            dismissible: removeDismissible,
                            children: [removeAction],
                          ),
                          child: GestureDetector(
                            onLongPress: () => _confirmRemoveStation(
                              context,
                              station,
                              isCustom: isCustom,
                            ),
                            child: RadioStationCard(
                              station: station,
                              isLiked: likedStations.contains(station.id),
                              onToggleLike: () => _toggleStationLike(
                                context,
                                station.id,
                                orderedIds,
                              ),
                              onEdit: () => showRadioStationDialog(
                                context,
                                stationId: station.id,
                              ),
                              onPressed: () => _playStation(context, station),
                              reorderHandle: ReorderableDragStartListener(
                                index: index,
                                child: Icon(
                                  FluentIcons.re_order_24_regular,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          );
        },
      ),
      bottomNavigationBar: const MiniPlayerBottomSpace(),
    );
  }
}

Future<bool> _askRemoveConfirmation(
  BuildContext context,
  RadioStation station,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n!.removeStationQuestion),
      content: Text(station.name),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.l10n!.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.l10n!.confirm),
        ),
      ],
    ),
  );
  return confirmed == true;
}

Future<void> _removeStation(RadioStation station, {required bool isCustom}) {
  return isCustom
      ? removeCustomRadioStation(station.id)
      : hideBuiltInRadioStation(station.id);
}

Future<void> _confirmRemoveStation(
  BuildContext context,
  RadioStation station, {
  required bool isCustom,
}) async {
  if (await _askRemoveConfirmation(context, station)) {
    await _removeStation(station, isCustom: isCustom);
  }
}

Future<void> _shareStation(RadioStation station) => SharePlus.instance.share(
  ShareParams(text: '${station.name}\n${station.streamUrl}'),
);

Future<void> _showAddStationChoice(BuildContext context) async {
  final choice = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(context.l10n!.addRadioStation),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.of(context).pop('search'),
          child: Row(
            children: [
              const Icon(FluentIcons.search_24_regular),
              const SizedBox(width: 12),
              Text(context.l10n!.searchStations),
            ],
          ),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.of(context).pop('manual'),
          child: Row(
            children: [
              const Icon(FluentIcons.edit_24_regular),
              const SizedBox(width: 12),
              Text(context.l10n!.addManually),
            ],
          ),
        ),
      ],
    ),
  );

  if (!context.mounted || choice == null) return;

  if (choice == 'search') {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => const _RadioSearchSheet(),
    );
  } else {
    await showRadioStationDialog(context);
  }
}

class _RadioSearchSheet extends StatefulWidget {
  const _RadioSearchSheet();

  @override
  State<_RadioSearchSheet> createState() => _RadioSearchSheetState();
}

class _RadioSearchSheetState extends State<_RadioSearchSheet> {
  final _controller = TextEditingController();
  List<RadioStation> _results = [];
  bool _loading = false;
  Timer? _debounce;

  @override
  void dispose() {
    _controller.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();

    if (value.trim().isEmpty) {
      setState(() => _results = []);
      return;
    }

    _debounce = Timer(const Duration(milliseconds: 500), () async {
      setState(() => _loading = true);
      final results = await searchRadioBrowserStations(value);
      if (!mounted) return;
      setState(() {
        _results = results;
        _loading = false;
      });
    });
  }

  Future<void> _addStation(RadioStation station) async {
    await addCustomRadioStation(station);
    if (!mounted) return;
    showToast(context, context.l10n!.stationAdded);
  }

  Future<void> _previewStation(RadioStation station) async {
    final success = await audioHandler.playRadioStream(
      id: station.id,
      name: station.name,
      streamUrl: station.streamUrl,
      image: station.image,
      genre: station.genre,
    );
    if (!success && mounted) {
      showToast(context, appL10n.failedPlayingRadio);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                labelText: context.l10n!.searchStations,
                prefixIcon: const Icon(FluentIcons.search_24_regular),
                border: const OutlineInputBorder(),
              ),
              onChanged: _onChanged,
            ),
            const SizedBox(height: 12),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _results.isEmpty
                  ? Center(child: Text(context.l10n!.noStationsFound))
                  : ListView.separated(
                      itemCount: _results.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 4),
                      itemBuilder: (context, index) {
                        final station = _results[index];
                        return ListTile(
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image(
                              image: ArtworkProvider.get(station.image),
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) =>
                                  Container(
                                    width: 48,
                                    height: 48,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primaryContainer,
                                    child: const Icon(
                                      FluentIcons.sound_source_24_regular,
                                    ),
                                  ),
                            ),
                          ),
                          title: Text(station.name, maxLines: 1),
                          subtitle: station.genre != null
                              ? Text(station.genre!, maxLines: 1)
                              : null,
                          trailing: IconButton(
                            icon: const Icon(FluentIcons.add_circle_24_regular),
                            onPressed: () => _addStation(station),
                          ),
                          onTap: () => _previewStation(station),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Al marcarla como favorita sube al principio; despues se puede reordenar a
/// mano como cualquier otra.
Future<void> _toggleStationLike(
  BuildContext context,
  String stationId,
  List<String> displayedOrderIds,
) async {
  if (!isRadioStationLiked(stationId)) {
    reorderRadioStation(stationId, 0, displayedOrderIds);
    await addRadioStationToLiked(stationId);
  } else if (await confirmRemoveFavorite(context)) {
    await removeRadioStationFromLiked(stationId);
  }
}

/// Las emisoras visibles, en el orden que ha dejado el usuario.
List<RadioStation> _orderedStations() {
  final byId = {
    for (final s in [
      ...userCustomRadioStations.value,
      ...radioStationsDB.where(
        (s) => !userHiddenRadioStationIds.value.contains(s.id),
      ),
    ].map(withRadioOverride))
      s.id: s,
  };
  return [for (final id in applyRadioStationOrder(byId.keys.toList())) byId[id]!];
}

Future<void> _playStation(BuildContext context, RadioStation station) async {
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
}

/// Filtra las emisoras por nombre o genero.
class _StationSearch extends SearchDelegate<void> {
  _StationSearch(String hint) : super(searchFieldLabel: hint);

  @override
  List<Widget> buildActions(BuildContext context) => [
    if (query.isNotEmpty)
      IconButton(
        icon: const Icon(FluentIcons.dismiss_24_regular),
        onPressed: () => query = '',
      ),
  ];

  @override
  Widget buildLeading(BuildContext context) =>
      BackButton(onPressed: () => close(context, null));

  @override
  Widget buildResults(BuildContext context) => buildSuggestions(context);

  @override
  Widget buildSuggestions(BuildContext context) {
    final text = query.trim().toLowerCase();
    final found = [
      for (final s in _orderedStations())
        if ('${s.name} ${s.genre ?? ''}'.toLowerCase().contains(text)) s,
    ];
    return ListView.separated(
      padding: commonSingleChildScrollViewPadding,
      itemCount: found.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) => RadioStationCard(
        station: found[index],
        onPressed: () => _playStation(context, found[index]),
      ),
    );
  }
}
