/// A Tanzanian radio station sourced from https://radio-tanzania.com/.
class RadioStation {
  final String id;
  final String name;
  final String logoUrl;
  final String streamUrl;
  final String meta;
  final String pageUrl;

  const RadioStation({
    required this.id,
    required this.name,
    required this.logoUrl,
    required this.streamUrl,
    this.meta = '',
    this.pageUrl = '',
  });

  /// City extracted from [meta] (e.g. "Dar es Salaam · 88.5 FM" -> "Dar es Salaam").
  String get city {
    if (meta.isEmpty) return '';
    final parts = meta.split('·').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return '';
    final first = parts.first;
    if (RegExp(r'^\d+(\.\d+)?\s*(FM|AM)$', caseSensitive: false).hasMatch(first)) {
      return '';
    }
    return first;
  }

  /// Frequency extracted from [meta] (e.g. "Dar es Salaam · 88.5 FM" -> "88.5 FM").
  String get frequency {
    if (meta.isEmpty) return '';
    final match = RegExp(r'\d+(?:\.\d+)?\s*(?:FM|AM)', caseSensitive: false).firstMatch(meta);
    return match?.group(0) ?? '';
  }

  /// Short subtitle suitable for compact 3-column radio cards.
  String get shortSubtitle {
    if (frequency.isNotEmpty && city.isNotEmpty) return '$frequency · $city';
    if (frequency.isNotEmpty) return frequency;
    if (city.isNotEmpty) return city;
    return 'Tanzania Live';
  }
}
