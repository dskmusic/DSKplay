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
import 'package:dskplay/models/radio_model.dart';
import 'package:dskplay/services/common_services.dart';
import 'package:dskplay/utilities/artwork_provider.dart';
import 'package:dskplay/utilities/flutter_toast.dart';
import 'package:dskplay/utilities/playlist_image_picker.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

// Stations without a real image can't use an empty string (ArtworkProvider
// throws on that), so they fall back to the app logo.
const _fallbackStationImage = 'assets/logo.png';

/// Alta de una emisora, o edicion de la que tenga [stationId].
Future<void> showRadioStationDialog(
  BuildContext context, {
  String? stationId,
}) async {
  final message = await showDialog<String>(
    context: context,
    builder: (_) => _RadioStationDialog(
      original: stationId == null ? null : originalRadioStation(stationId),
    ),
  );
  if (message != null && context.mounted) showToast(context, message);
}

class _RadioStationDialog extends StatefulWidget {
  const _RadioStationDialog({this.original});

  /// La emisora sin ediciones; null al crear una nueva.
  final RadioStation? original;

  @override
  State<_RadioStationDialog> createState() => _RadioStationDialogState();
}

class _RadioStationDialogState extends State<_RadioStationDialog> {
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _imageUrl = TextEditingController();
  final _genre = TextEditingController();

  // Imagen que no es una URL (elegida del movil/Pixabay, o un asset). Si hay
  // texto en el campo de URL, manda el campo.
  String _image = _fallbackStationImage;

  @override
  void initState() {
    super.initState();
    final original = widget.original;
    if (original != null) _fill(withRadioOverride(original));
  }

  void _fill(RadioStation station) {
    _name.text = station.name;
    _url.text = station.streamUrl;
    _genre.text = station.genre ?? '';
    final isUrl = station.image.startsWith('http');
    _imageUrl.text = isUrl ? station.image : '';
    _image = isUrl ? _fallbackStationImage : station.image;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _imageUrl.dispose();
    _genre.dispose();
    super.dispose();
  }

  String get _effectiveImage {
    final url = _imageUrl.text.trim();
    return url.isNotEmpty ? url : _image;
  }

  Future<void> _pickImage() async {
    final picked = await pickImage(context);
    if (picked == null || !mounted) return;
    setState(() {
      _image = picked;
      _imageUrl.clear();
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final url = _url.text.trim();
    if (name.isEmpty || url.isEmpty) {
      showToast(context, context.l10n!.stationDetailsInvalid);
      return;
    }

    final genre = _genre.text.trim();
    final original = widget.original;
    final station = RadioStation(
      id: original?.id ?? 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      image: _effectiveImage,
      streamUrl: url,
      genre: genre.isNotEmpty ? genre : null,
      description: original?.description,
    );

    final navigator = Navigator.of(context);
    final message = original == null ? context.l10n!.stationAdded : null;
    if (original == null) {
      await addCustomRadioStation(station);
    } else if (station.name == original.name &&
        station.image == original.image &&
        station.streamUrl == original.streamUrl &&
        station.genre == original.genre) {
      await resetRadioOverride(station.id);
    } else {
      await saveRadioOverride(station);
    }
    navigator.pop(message);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final original = widget.original;

    return AlertDialog(
      title: Text(
        original == null ? context.l10n!.addRadioStation : appL10n.uiEditStation,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image(
                image: ArtworkProvider.get(_effectiveImage),
                width: 80,
                height: 80,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(
                  FluentIcons.image_off_20_regular,
                  size: 80,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextField(
              controller: _name,
              decoration: InputDecoration(
                labelText: context.l10n!.stationNameLabel,
              ),
            ),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.l10n!.stationStreamUrl,
              ),
            ),
            TextField(
              controller: _genre,
              decoration: InputDecoration(
                labelText: context.l10n!.stationGenreOptional,
              ),
            ),
            TextField(
              controller: _imageUrl,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: context.l10n!.stationImageUrlOptional,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            buildImagePickerRow(
              context,
              _pickImage,
              _imageUrl.text.isEmpty && _image.startsWith('data:'),
            ),
            if (_effectiveImage != _fallbackStationImage)
              TextButton.icon(
                onPressed: () => setState(() {
                  _image = _fallbackStationImage;
                  _imageUrl.clear();
                }),
                icon: const Icon(FluentIcons.delete_24_regular, size: 18),
                label: Text(appL10n.uiRemoveImage),
              ),
            if (original != null)
              TextButton.icon(
                // Rellena con los datos originales; se aplica al guardar.
                onPressed: () => setState(() => _fill(original)),
                icon: const Icon(FluentIcons.arrow_undo_20_regular, size: 18),
                label: Text(context.l10n!.resetToDefaults),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.l10n!.cancel),
        ),
        FilledButton(
          onPressed: _save,
          child: Text(
            original == null ? context.l10n!.add : context.l10n!.update,
          ),
        ),
      ],
    );
  }
}
