/// Frames decoded SSE lines. Only a blank line commits the pending data fields.
final class OpenAiSseRecordDecoder {
  final List<String> _data = <String>[];

  bool get hasPendingData => _data.isNotEmpty;

  Iterable<String> addLine(String line) sync* {
    if (line.isEmpty) {
      if (_data.isNotEmpty) {
        yield _data.join('\n');
        _data.clear();
      }
      return;
    }
    if (line.startsWith(':')) return;
    final int separator = line.indexOf(':');
    final String field = separator < 0 ? line : line.substring(0, separator);
    String value = separator < 0 ? '' : line.substring(separator + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'data') _data.add(value);
  }
}
