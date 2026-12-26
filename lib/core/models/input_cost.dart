/// A local estimate of the first request. Never stores prompts or arguments.
class InputCost {
  const InputCost(this.parts, this.tools);
  final Map<String, int> parts;
  final Map<String, int> tools;
  int get total => parts.values.fold(0, (a, b) => a + b);
  Map<String, dynamic> toJson() => {'parts': parts, 'tools': tools};

  static InputCost? read(Object? value) {
    if (value is! Map || value['parts'] is! Map || value['tools'] is! Map) {
      return null;
    }
    Map<String, int> counts(Map data) => {
      for (final e in data.entries)
        if (e.key is String && e.value is int && e.value > 0)
          e.key as String: e.value as int,
    };
    final parts = counts(value['parts']);
    if (parts.isEmpty) return null;
    return InputCost(parts, counts(value['tools']));
  }
}
