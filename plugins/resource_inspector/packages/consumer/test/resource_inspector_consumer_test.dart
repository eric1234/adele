import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('interpreted consumer owns capability operation sequencing', () {
    final String source = File(
      'lib/resource_inspector_consumer.dart',
    ).readAsStringSync();
    expect(source, contains('resourceInspectorProviders()'));
    expect(source, contains('resolveResourceInspector()'));
    expect(source, contains('resolveResourceInspector('));
    expect(source, contains('inspectResource('));
    expect(source, isNot(contains('loadCapabilityDemo')));
  });
}
