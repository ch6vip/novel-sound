import 'dart:typed_data';

/// A mono 16 kHz PCM16 WAV with optional padded metadata.
Uint8List ttsWave({bool metadata = false}) {
  const payload = 64;
  final dataAt = metadata ? 46 : 36;
  final bytes = Uint8List(dataAt + 8 + payload);
  final data = ByteData.sublistView(bytes);
  void tag(int at, String name) => bytes.setRange(at, at + 4, name.codeUnits);
  tag(0, 'RIFF');
  data.setUint32(4, bytes.length - 8, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, 16000, Endian.little);
  data.setUint32(28, 32000, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  if (metadata) {
    tag(36, 'JUNK');
    data.setUint32(40, 1, Endian.little);
  }
  tag(dataAt, 'data');
  data.setUint32(dataAt + 4, payload, Endian.little);
  bytes.fillRange(dataAt + 8, bytes.length, 1);
  return bytes;
}
