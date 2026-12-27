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
import 'package:dskplay/services/pin_shortcut_service.dart';
import 'package:dskplay/utilities/artwork_provider.dart';
import 'package:dskplay/widgets/overflow_menu_button.dart';
import 'package:dskplay/widgets/popup_menu_item.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';

class RadioStationCard extends StatelessWidget {
  const RadioStationCard({
    super.key,
    required this.station,
    required this.onPressed,
    this.reorderHandle,
    this.onEdit,
    this.isLiked = false,
    this.onToggleLike,
  });

  final bool isLiked;

  /// Null oculta el corazon.
  final VoidCallback? onToggleLike;

  final RadioStation station;
  final VoidCallback onPressed;

  /// Drag handle shown at the start of the row (e.g. a
  /// [ReorderableDragStartListener]-wrapped icon), for lists that support
  /// manual reordering. Null hides it.
  final Widget? reorderHandle;

  /// Null oculta la opcion de editar del menu.
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      elevation: 0,
      color: colorScheme.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      margin: EdgeInsets.zero,
      child: GestureDetector(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              if (reorderHandle != null) ...[
                reorderHandle!,
                const SizedBox(width: 10),
              ],
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image(
                  image: ArtworkProvider.get(station.image),
                  width: 56,
                  height: 56,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    width: 56,
                    height: 56,
                    color: colorScheme.primaryContainer,
                    child: Icon(
                      FluentIcons.sound_source_24_regular,
                      color: colorScheme.onPrimaryContainer,
                      size: 26,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      station.name,
                      style: textTheme.titleSmall?.copyWith(
                        color: colorScheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      station.genre ?? appL10n.uiRadioStationLabel,
                      style: textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 5),
              IconButton.filled(
                onPressed: onPressed,
                icon: const Icon(FluentIcons.play_24_filled, size: 18),
                style: IconButton.styleFrom(
                  backgroundColor: colorScheme.primary.withValues(alpha: 0.15),
                  foregroundColor: colorScheme.primary,
                  minimumSize: const Size(48, 48),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              OverflowMenuButton<String>(
                onSelected: (value) => switch (value) {
                  'like' => onToggleLike!(),
                  'edit' => onEdit!(),
                  _ => pinRadioShortcut(context, station),
                },
                itemBuilder: (context) => [
                  if (onToggleLike != null)
                    buildPopupMenuItem<String>(
                      value: 'like',
                      icon: isLiked
                          ? FluentIcons.heart_24_filled
                          : FluentIcons.heart_24_regular,
                      label: isLiked
                          ? appL10n.uiRemoveFromFavorites
                          : appL10n.uiAddToFavorites,
                      colorScheme: colorScheme,
                    ),
                  if (onEdit != null)
                    buildPopupMenuItem<String>(
                      value: 'edit',
                      icon: FluentIcons.edit_24_regular,
                      label: appL10n.uiEdit,
                      colorScheme: colorScheme,
                    ),
                  buildPopupMenuItem<String>(
                    value: 'pin_shortcut',
                    icon: FluentIcons.add_circle_24_regular,
                    label: appL10n.uiAddToHomeScreen,
                    colorScheme: colorScheme,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
