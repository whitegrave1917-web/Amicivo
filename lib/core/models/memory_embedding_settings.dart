/// Device-local model choice and the dimension learned for its request identity.
typedef MemoryEmbeddingSettings = ({
  String provider,
  String model,
  String? revision,
  int? dimensions,
  String? dimensionKey,
  bool legacyDimensions,
  bool enabled,
});

MemoryEmbeddingSettings? readMemoryEmbeddingSettings(Object? value) {
  if (value case [String provider, String model, String version, int dimensions]
      when provider.isNotEmpty &&
          model.isNotEmpty &&
          dimensions > 0 &&
          version.trim().isNotEmpty) {
    return (
      provider: provider,
      model: model,
      revision: version,
      dimensions: dimensions,
      dimensionKey: null,
      legacyDimensions: true,
      enabled: true,
    );
  }
  if (value case {
    'provider': final String provider,
    'model': final String model,
    'enabled': final bool enabled,
  } when provider.isNotEmpty && model.isNotEmpty) {
    final dimensions = value['dimensions'];
    final revision = value['revision'];
    final key = value['dimensionKey'];
    return (
      provider: provider,
      model: model,
      enabled: enabled,
      revision: revision is String && revision.trim().isNotEmpty
          ? revision
          : null,
      dimensions: dimensions is int && dimensions > 0 ? dimensions : null,
      dimensionKey: key is String ? key : null,
      legacyDimensions:
          value['legacyDimensions'] == true &&
          revision is String &&
          revision.trim().isNotEmpty &&
          dimensions is int &&
          dimensions > 0,
    );
  }
  return null;
}

Map<String, Object?> writeMemoryEmbeddingSettings(
  MemoryEmbeddingSettings value,
) => {
  'provider': value.provider,
  'model': value.model,
  'enabled': value.enabled,
  'revision': value.revision,
  'dimensions': value.dimensions,
  'dimensionKey': value.dimensionKey,
  'legacyDimensions': value.legacyDimensions,
};
