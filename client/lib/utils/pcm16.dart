import 'dart:typed_data';

/// Converts 16-bit signed little-endian PCM to samples from -1.0 to 1.0.
Float32List pcm16ToFloat32(List<int> pcm) {
  final bytes = ByteData.sublistView(pcm is Uint8List ? pcm : Uint8List.fromList(pcm));
  final samples = Float32List(bytes.lengthInBytes ~/ 2);
  for (var i = 0; i < samples.length; i++) {
    samples[i] = bytes.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return samples;
}
