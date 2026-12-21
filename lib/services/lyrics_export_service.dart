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

import 'dart:io';

import 'package:dskplay/main.dart' show logger;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const lyricsFooter = 'DSK Play - Made with ❤️ by DSK';

// ponytail: corazon vectorial porque la fuente base del PDF no tiene el emoji.
const _heartSvg =
    '<svg viewBox="0 0 24 24"><path fill="#e53935" d="M12 21.35l-1.45-1.32C5.4 15.36 2 12.28 2 8.5 2 5.42 4.42 3 7.5 3c1.74 0 3.41.81 4.5 2.09C13.09 3.81 14.76 3 16.5 3 19.58 3 22 5.42 22 8.5c0 3.78-3.4 6.86-8.55 11.54L12 21.35z"/></svg>';

String sanitizeFileNameForExport(String name) {
  final sanitized = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return sanitized.isEmpty ? 'lyrics' : sanitized;
}

/// Builds a centered, single-column PDF (title, then artist, then lyrics)
/// and writes it to `$dirPath/$fileName.pdf`. Returns the saved path, or
/// null on failure.
Future<String?> exportLyricsAsPdf({
  required String title,
  required String artist,
  required String lyrics,
  required String dirPath,
  required String fileName,
}) async {
  try {
    final doc = pw.Document();

    // Each block is forced to the full content width via a
    // width:double.infinity Container before centering; otherwise pw.Text
    // only centers its wrapped lines within its own intrinsic (shortest-fit)
    // width, leaving the whole block flush against the left margin.
    pw.Widget centeredBlock(pw.Widget child) {
      return pw.Container(
        width: double.infinity,
        alignment: pw.Alignment.center,
        child: child,
      );
    }

    // Lyrics are laid out one line per widget (rather than one big
    // multi-line Text) so the page-break algorithm can start a new page
    // between lines instead of moving the whole lyrics block as one
    // indivisible unit — otherwise a long lyrics block that doesn't fit
    // under the title/artist gets pushed entirely to page 2, leaving
    // page 1 with just the title and artist.
    const lyricsStyle = pw.TextStyle(fontSize: 12);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        footer: (context) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 12),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Text(
                'DSK Play - Made with ',
                style: const pw.TextStyle(
                  fontSize: 9,
                  color: PdfColors.grey700,
                ),
              ),
              pw.SvgImage(svg: _heartSvg, width: 9, height: 9),
              pw.Text(
                ' by DSK',
                style: const pw.TextStyle(
                  fontSize: 9,
                  color: PdfColors.grey700,
                ),
              ),
            ],
          ),
        ),
        build: (context) => [
          centeredBlock(
            pw.Text(
              title,
              style: pw.TextStyle(
                fontSize: 20,
                fontWeight: pw.FontWeight.bold,
              ),
              textAlign: pw.TextAlign.center,
            ),
          ),
          pw.SizedBox(height: 6),
          centeredBlock(
            pw.Text(
              artist,
              style: const pw.TextStyle(fontSize: 13, color: PdfColors.grey700),
              textAlign: pw.TextAlign.center,
            ),
          ),
          pw.SizedBox(height: 28),
          for (final line in lyrics.split('\n')) ...[
            centeredBlock(
              pw.Text(
                line.trim().isEmpty ? ' ' : line,
                style: lyricsStyle,
                textAlign: pw.TextAlign.center,
              ),
            ),
            pw.SizedBox(height: 4),
          ],
        ],
      ),
    );

    final dir = Directory(dirPath);
    if (!await dir.exists()) await dir.create(recursive: true);

    final path = '$dirPath/${sanitizeFileNameForExport(fileName)}.pdf';
    await File(path).writeAsBytes(await doc.save());
    return path;
  } catch (e, stackTrace) {
    logger.log('Error exporting lyrics as PDF', error: e, stackTrace: stackTrace);
    return null;
  }
}
