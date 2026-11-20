import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  test('a Patch Lab draft round-trips, and a broken one is ignored', () {
    final original = PatchDocument()
      ..assetDirectory = '/patches'
      ..previewPath = '/clips/riff.wav'
      ..positions[1] = const Offset(10, 20);
    final restored = PatchDocument();
    expect(restored.loadDraft(original.toDraft()), isTrue);
    expect(restored.assetDirectory, '/patches');
    expect(restored.previewPath, '/clips/riff.wav');
    expect(restored.positions[1], const Offset(10, 20));
    expect(restored.encode(), original.encode());

    final untouched = PatchDocument();
    expect(untouched.loadDraft({'document': 'nonsense'}), isFalse);
    expect(untouched.encode(), PatchDocument().encode());
  });
}
