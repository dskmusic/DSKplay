import 'package:dskplay/services/radio_song_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parseIcyTitle', () {
    expect(parseIcyTitle('A - B - C'), (artist: 'A', title: 'B - C'));
    expect(parseIcyTitle('Solo titulo'), (artist: null, title: 'Solo titulo'));
    expect(parseIcyTitle(' - '), isNull);
    expect(parseIcyTitle(null), isNull);
  });
}
