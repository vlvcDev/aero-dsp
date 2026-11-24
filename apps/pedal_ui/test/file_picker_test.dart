import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  test('file filters become chooser groups', () {
    final wav = fileFilterGroup('Wave audio | *.wav *.WAV');
    expect(wav.label, 'Wave audio');
    expect(wav.extensions, ['wav']);
    final nam = fileFilterGroup('*.nam');
    expect(nam.label, isNull);
    expect(nam.extensions, ['nam']);
  });
}
