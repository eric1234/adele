import 'dart:convert';

import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:test/test.dart';

void main() {
  test('wire and logical bounds use exact escaped UTF-8, including keys', () {
    const escaped =
        '"\\/\b\t\n\f\r\u0000\u001f\u007f\u0080\u07ff\u0800'
        '\uffff\u{10000}\ud800-\udc00[]{}:,';
    final arguments = <String, Object?>{
      escaped: escaped,
      'number': 1e18,
      'pad': '',
    };
    final json = _history(arguments);
    const limit = HistoricalRunEvidenceLimits.maxBytes;
    arguments['pad'] = 'x' * (limit - utf8.encode(jsonEncode(json)).length);
    final text = jsonEncode(json);
    final bytes = utf8.encode(text);
    expect(bytes.length, limit);
    final restored = HistoricalRunEvidence.fromBytes(bytes);
    expect(restored.activity.tools.single.canonicalArguments[escaped], escaped);
    expect(restored.toJson(), json);
    expect(
      () => HistoricalRunEvidence.fromBytes(utf8.encode(' $text')),
      _tooLarge,
    );

    // Shorter spelling on the wire, but the compact JSON value is one byte
    // over: checking only the assembled byte length would accept it.
    final shorter = utf8.encode(
      text
          .replaceFirst(1e18.toString(), '1e18')
          .replaceFirst('"pad":"', '"pad":"x'),
    );
    expect(shorter.length, lessThan(limit));
    expect(() => HistoricalRunEvidence.fromBytes(shorter), _tooLarge);
  });

  test('pre-decode node budget counts overwritten values, not object keys', () {
    final items = <Object?>[];
    final json = _history({'items': items});
    items.length = HistoricalRunEvidenceLimits.maxNodes - _nodes(json);
    final text = jsonEncode(json);
    expect(
      HistoricalRunEvidence.fromBytes(
        utf8.encode(text),
      ).activity.tools.single.canonicalArguments['items'],
      hasLength(items.length),
    );

    // A post-decode count alone cannot see the extra occurrence.
    final oneOver = text.replaceFirst('{', '{"record":null,');
    expect(
      () => HistoricalRunEvidence.fromBytes(utf8.encode(oneOver)),
      _tooLarge,
    );
  });

  test('pre-decode depth counts values, including empty containers', () {
    final arguments = <String, Object?>{};
    final json = _history(arguments);
    for (final leaf in <Object?>[
      r'"}]:,\[',
      null,
      <Object?>[],
      <String, Object?>{},
    ]) {
      // Root=0, tools=1, tool=2, arguments=3, deep=4.
      Object? nested = leaf;
      for (var d = 4; d < HistoricalRunEvidenceLimits.maxDepth; d++) {
        nested = [nested];
      }
      arguments['deep'] = nested;
      expect(
        HistoricalRunEvidence.fromBytes(utf8.encode(jsonEncode(json))).toJson(),
        json,
      );
      arguments['deep'] = [nested];
      expect(
        () => HistoricalRunEvidence.fromBytes(utf8.encode(jsonEncode(json))),
        _tooLarge,
      );
    }
    // Refuse a pathological, unfinished prefix before calling the JSON parser.
    expect(
      () => HistoricalRunEvidence.fromBytes(utf8.encode('[' * 100000)),
      _tooLarge,
    );
  });

  test('byte entrypoint retains strict UTF-8, JSON and schema validation', () {
    for (final invalid in [
      [0xc0, 0xaf],
      utf8.encode('{"bad":]'),
      utf8.encode('{"bad":"unterminated'),
      utf8.encode('[]'),
      utf8.encode('{}'),
      utf8.encode('${jsonEncode(_history({}))} trailing'),
    ]) {
      expect(
        () => HistoricalRunEvidence.fromBytes(invalid),
        throwsFormatException,
      );
    }
  });

  test('projection stops inside a visible collection once over budget', () {
    final target = EffectTarget(
      uri: Uri.parse('file:///${'x' * 4096}'),
      scope: null,
    );
    final activity = RunActivitySnapshot(
      runId: RunId('run'),
      sessionId: SessionId('session'),
      state: RunState.running,
      sequence: 1,
      tools: [
        ToolInvocationActivity(
          id: ToolInvocationId('tool'),
          preparedSequence: 1,
          modelInvocationId: ModelInvocationId('model'),
          proposalSequence: 0,
          toolId: ToolId('test.tool'),
          alias: 'alias',
          providerCallId: 'id',
          canonicalArguments: {},
          changes: [],
          effects: EffectDescription(
            effects: [],
            summary: 'test',
            targets: [
              ...List.filled(3000, target),
              EffectTarget(uri: _UnreachedUri(), scope: null),
            ],
          ),
        ),
      ],
    );
    expect(
      () => HistoricalRunEvidence.fromActivity(
        status: HistoricalRunStatus.interrupted,
        record: null,
        activity: activity,
      ),
      _tooLarge,
    );
  });

  test('excluded outputs cost a bounded scan but no payload bytes', () {
    final output = ModelOutputActivity(
      sequence: 1,
      item: ModelNativeOutput(
        providerNativeMetadata: ModelNativeEnvelope(
          kind: 'private',
          compatibility: {},
          data: {},
        ),
      ),
    );
    HistoricalRunEvidence project(int count) =>
        HistoricalRunEvidence.fromActivity(
          status: HistoricalRunStatus.interrupted,
          record: null,
          activity: RunActivitySnapshot(
            runId: RunId('run'),
            sessionId: SessionId('session'),
            state: RunState.running,
            sequence: count,
            models: [
              ModelInvocationActivity(
                id: ModelInvocationId('model'),
                startSequence: 0,
                outputs: List.filled(count, output),
              ),
            ],
          ),
        );
    expect(
      project(
        HistoricalRunEvidenceLimits.maxNodes,
      ).activity.models.single.outputs,
      isEmpty,
    );
    expect(() => project(HistoricalRunEvidenceLimits.maxNodes + 1), _tooLarge);
  });
}

final _tooLarge = throwsA(
  isA<HistoricalRunEvidenceFailure>().having(
    (e) => e.code,
    'code',
    'result_too_large',
  ),
);

class _UnreachedUri implements Uri {
  @override
  bool get hasScheme => true;

  @override
  String toString() => throw StateError('Projected past the read bound.');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

int _nodes(Object? value) =>
    1 +
    switch (value) {
      List<Object?>() => value.fold<int>(0, (sum, item) => sum + _nodes(item)),
      Map<String, Object?>() => value.values.fold<int>(
        0,
        (sum, item) => sum + _nodes(item),
      ),
      _ => 0,
    };

Map<String, Object?> _history(Map<String, Object?> arguments) => {
  'status': 'interrupted',
  'record': null,
  'runId': 'run',
  'sessionId': 'session',
  'state': 'running',
  'sequence': 1,
  'lifecycle': [],
  'models': [],
  'tools': [
    {
      'id': 'tool',
      'preparedSequence': 1,
      'modelInvocationId': 'model',
      'proposalSequence': 0,
      'toolId': 'test.tool',
      'alias': 'alias',
      'providerCallId': 'id',
      'canonicalArguments': arguments,
      'effects': null,
      'outcome': null,
      'changes': <Object?>[],
    },
  ],
  'rejectedProposals': [],
  'failure': null,
};
