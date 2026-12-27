import 'dart:io';

import 'package:dskplay/services/radio_song_info.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

void main() {
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('radio_fav');
    Hive.init(dir.path);
    await Hive.openBox('user');
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('una favorita sobrevive al recorte del historial', () async {
    addRadioSongToHistory('s', 'A', 'vieja');
    setRadioSongFavorite('s', 'A', 'vieja', favorite: true);
    setRadioSongFavorite('s', 'A', 'vieja', favorite: true);
    await pumpEventQueue();
    for (var i = 0; i < 60; i++) {
      addRadioSongToHistory('s', 'A', 'cancion $i');
      await pumpEventQueue();
    }

    expect(radioSongHistory('s').length, 50);
    expect(radioSongHistory('s').any((s) => s['title'] == 'vieja'), isFalse);
    expect(radioSongFavorites('s').length, 1);

    setRadioSongFavorite('s', 'A', 'vieja', favorite: false);
    await pumpEventQueue();
    expect(isRadioSongFavorite('s', 'A', 'vieja'), isFalse);
  });
}
