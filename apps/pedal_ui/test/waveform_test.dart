import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_ui/main.dart';

void main() {
  test('waveform heights use a decibel scale', () {
    expect(waveformHeight(0), 0);
    expect(waveformHeight(1), 1);
    // A typical guitar take (−17 dB) fills about two thirds of the lane.
    expect(waveformHeight(.145), closeTo(.65, .01));
    expect(waveformHeight(.001), 0); // −60 dB: silence
    expect(waveformHeight(double.nan), 0);
  });

  test('columns keep the loudest peak and cover only the shown part', () {
    final peaks = [for (var i = 0; i < 100; i++) i == 42 ? 1.0 : .1];
    final whole = waveformColumns(peaks, 10);
    expect(whole, hasLength(10));
    expect(whole[4], 1.0); // the spike survives downsampling
    expect(whole.where((v) => v == 1.0), hasLength(1));
    final trimmed = waveformColumns(peaks, 10, from: .5, to: 1);
    expect(trimmed.every((v) => v == .1), isTrue);
  });

  test('fewer peaks than columns blend instead of making blocks', () {
    final columns = waveformColumns(const [0, 1], 4);
    expect(columns.first, 0);
    expect(columns.last, 1);
    expect(columns[1], greaterThan(0));
    expect(columns[1], lessThan(columns[2]));
  });
}
