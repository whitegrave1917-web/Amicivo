import 'package:Cuplivo/core/models/memory_embedding_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'legacy selection keeps request dimensions and marker across serialization',
    () {
      final old = readMemoryEmbeddingSettings([
        'provider',
        'embedding',
        'v1',
        256,
      ])!;
      expect(old.revision, 'v1');
      expect(old.dimensions, 256);
      expect(old.legacyDimensions, isTrue);
      expect(old.enabled, isTrue);
      expect(
        readMemoryEmbeddingSettings(writeMemoryEmbeddingSettings(old)),
        old,
      );
    },
  );

  test('automatic selection can be saved before dimension detection', () {
    final value = readMemoryEmbeddingSettings({
      'provider': 'provider',
      'model': 'arbitrary-model-id',
      'enabled': false,
    })!;
    expect(value.revision, isNull);
    expect(value.dimensions, isNull);
    expect(value.legacyDimensions, isFalse);
    expect(value.enabled, isFalse);
    expect(
      readMemoryEmbeddingSettings(writeMemoryEmbeddingSettings(value)),
      value,
    );
  });
}
