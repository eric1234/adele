import 'dart:collection';
import 'dart:convert';

import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_product/adele_product.dart';

import 'activity.dart';
import 'model.dart';
import 'run.dart';
import 'tool.dart';

/// Aggregate limits on a complete logical read, independent of transport frames.
abstract final class HistoricalRunEvidenceLimits {
  /// Escaped compact JSON, measured in UTF-8 bytes.
  static const maxBytes = 8 * 1024 * 1024;

  /// Expanded value/container occurrences; object keys are not values.
  static const maxNodes = 250000;

  /// The root object has depth zero.
  static const maxDepth = 48;
}

/// A failed read never represents an empty or partially successful history.
final class HistoricalRunEvidenceFailure implements Exception {
  const HistoricalRunEvidenceFailure({
    required this.code,
    required this.message,
  });

  final String code;
  final String message;

  @override
  String toString() => 'HistoricalRunEvidenceFailure($code): $message';
}

/// Historical classification, distinct from the last observed [RunState].
enum HistoricalRunStatus { terminal, interrupted }

/// Data-only semantic projection of retained evidence, not continuation.
///
/// Reuses public activity values but excludes native-only outputs, all native
/// attachments/terminal metadata, provider details and outcome hostData. Original
/// Run-local sequences remain unchanged, including gaps left by excluded output.
/// Approval observations are facts, never approval tokens or executable handles.
final class HistoricalRunEvidence {
  HistoricalRunEvidence._(this.status, this.record, this.activity, this._json);

  factory HistoricalRunEvidence.fromActivity({
    HistoricalRunStatus status = HistoricalRunStatus.terminal,
    required RunRecord? record,
    required RunActivitySnapshot activity,
  }) {
    // Excluded payloads cost no bytes or nodes, but a filter must not scan an
    // unbounded number of native-only occurrences to produce an empty list.
    var remainingOutputs = HistoricalRunEvidenceLimits.maxNodes;
    Iterable<ModelOutputActivity> portableOutputs(
      ModelInvocationActivity model,
    ) {
      remainingOutputs -= model.outputs.length;
      if (remainingOutputs < 0) throw _tooLarge;
      return model.outputs.where((output) => output.item is! ModelNativeOutput);
    }

    // Project collections lazily: even building the intermediate list of maps
    // before checking the budget could dwarf the permitted read.
    return HistoricalRunEvidence._fromSnapshot(
      _Snapshot(projecting: true).map({
        'status': status.name,
        'record': record == null
            ? null
            : {
                'id': record.id.value,
                'sessionId': record.sessionId.value,
                'state': record.state.name,
              },
        'runId': activity.runId.value,
        'sessionId': activity.sessionId.value,
        'state': activity.state.name,
        'sequence': activity.sequence,
        'lifecycle': activity.lifecycle.map(
          (item) => {'sequence': item.sequence, 'state': item.state.name},
        ),
        'models': activity.models.map(
          (model) => {
            'id': model.id.value,
            'startSequence': model.startSequence,
            'terminalSequence': model.terminalSequence,
            'settlement': model.settlement?.name,
            'incompleteReason': model.incompleteReason?.name,
            'failure': _failureMap(model.failure),
            'outputs': portableOutputs(model).map(
              (output) => {
                'sequence': output.sequence,
                ...switch (output.item) {
                  ModelTextOutput(:final content, :final providerItemId) => {
                    'kind': 'text',
                    'providerItemId': providerItemId,
                    'content': content,
                  },
                  ModelToolProposalOutput(
                    :final proposal,
                    :final providerItemId,
                  ) =>
                    {
                      'kind': 'toolProposal',
                      'providerItemId': providerItemId,
                      'proposal': _proposalMap(proposal),
                    },
                  ModelNativeOutput() => throw StateError('Excluded output'),
                },
              },
            ),
          },
        ),
        'tools': activity.tools.map(
          (tool) => {
            'id': tool.id.value,
            'preparedSequence': tool.preparedSequence,
            'modelInvocationId': tool.modelInvocationId.value,
            'proposalSequence': tool.proposalSequence,
            'toolId': tool.toolId.value,
            'alias': tool.alias,
            'providerCallId': tool.providerCallId,
            'canonicalArguments': tool.canonicalArguments,
            'effects': _effectsMap(tool.effects),
            'outcome': _outcomeMap(tool.outcome),
            'changes': tool.changes.map(
              (change) => {
                'sequence': change.sequence,
                'kind': change.kind.name,
                'policyDecision': change.policyDecision?.name,
                'effects': _effectsMap(change.effects),
                'interruptionId': change.interruptionId?.value,
                'approved': change.approved,
                'progress': change.progress == null
                    ? null
                    : {
                        'kind': change.progress!.kind.name,
                        'content': change.progress!.content,
                      },
                'outcome': _outcomeMap(change.outcome),
              },
            ),
          },
        ),
        'rejectedProposals': activity.rejectedProposals.map(
          (item) => {
            'sequence': item.sequence,
            'modelInvocationId': item.modelInvocationId.value,
            'proposalSequence': item.proposalSequence,
            'proposal': _proposalMap(item.proposal),
            'kind': item.kind.name,
            'message': item.message,
          },
        ),
        'failure': _failureMap(activity.failure),
      }),
    );
  }

  /// Strict transport projection, not a durable storage or execution replay codec.
  factory HistoricalRunEvidence.fromJson(Map<String, Object?> json) =>
      HistoricalRunEvidence._fromSnapshot(_Snapshot().map(json));

  /// Decode a complete untrusted UTF-8 payload. Bound the parser's input and
  /// its possible allocations before decoding, then check the logical value.
  factory HistoricalRunEvidence.fromBytes(List<int> bytes) {
    if (bytes.length > HistoricalRunEvidenceLimits.maxBytes) throw _tooLarge;
    final text = utf8.decode(bytes);
    _checkJsonStructure(text);
    return HistoricalRunEvidence.fromJson(_typed(jsonDecode(text)));
  }

  factory HistoricalRunEvidence._fromSnapshot(Map<String, Object?> value) {
    _fields(value, {
      'status',
      'record',
      'runId',
      'sessionId',
      'state',
      'sequence',
      'lifecycle',
      'models',
      'tools',
      'rejectedProposals',
      'failure',
    });
    final status = _enum(HistoricalRunStatus.values, value['status']);
    final recordValue = _optionalMap(value['record']);
    RunRecord? record;
    if (recordValue != null) {
      _fields(recordValue, {'id', 'sessionId', 'state'});
      record = RunRecord(
        id: RunId(_read(recordValue, 'id')),
        sessionId: SessionId(_read(recordValue, 'sessionId')),
        state: _enum(RunTerminalState.values, recordValue['state']),
      );
    }
    final runId = RunId(_read(value, 'runId'));
    final sessionId = SessionId(_read(value, 'sessionId'));
    final state = _enum(RunState.values, value['state']);
    switch (status) {
      case HistoricalRunStatus.terminal:
        if (record == null ||
            record.id != runId ||
            record.sessionId != sessionId ||
            record.state.name != state.name) {
          throw const FormatException(
            'Terminal historical record and activity must agree.',
          );
        }
      case HistoricalRunStatus.interrupted:
        if (record != null ||
            (state != RunState.created &&
                state != RunState.running &&
                state != RunState.waiting)) {
          throw const FormatException(
            'Interrupted history requires nonterminal activity and no record.',
          );
        }
    }
    final activity = RunActivitySnapshot(
      runId: runId,
      sessionId: sessionId,
      state: state,
      sequence: _read(value, 'sequence'),
      lifecycle: _list(value, 'lifecycle').map((item) {
        _fields(item, {'sequence', 'state'});
        return RunLifecycleActivity(
          sequence: _read(item, 'sequence'),
          state: _enum(RunState.values, item['state']),
        );
      }),
      models: _list(value, 'models').map((item) {
        _fields(item, {
          'id',
          'startSequence',
          'terminalSequence',
          'settlement',
          'incompleteReason',
          'failure',
          'outputs',
        });
        return ModelInvocationActivity(
          id: ModelInvocationId(_read(item, 'id')),
          startSequence: _read(item, 'startSequence'),
          terminalSequence: _read<int?>(item, 'terminalSequence'),
          settlement: item['settlement'] == null
              ? null
              : _enum(ModelSettlement.values, item['settlement']),
          incompleteReason: item['incompleteReason'] == null
              ? null
              : _enum(ModelIncompleteReason.values, item['incompleteReason']),
          failure: _failure(item['failure']),
          outputs: _list(item, 'outputs').map((output) {
            final kind = _read<String>(output, 'kind');
            _fields(output, {
              'sequence',
              'kind',
              'providerItemId',
              if (kind == 'text')
                'content'
              else if (kind == 'toolProposal')
                'proposal'
              else
                throw const FormatException('Unknown output kind.'),
            });
            return ModelOutputActivity(
              sequence: _read(output, 'sequence'),
              item: kind == 'text'
                  ? ModelTextOutput(
                      _read(output, 'content'),
                      providerItemId: _read<String?>(output, 'providerItemId'),
                    )
                  : ModelToolProposalOutput(
                      _proposal(_read(output, 'proposal')),
                      providerItemId: _read<String?>(output, 'providerItemId'),
                    ),
            );
          }),
        );
      }),
      tools: _list(value, 'tools').map((item) {
        _fields(item, {
          'id',
          'preparedSequence',
          'modelInvocationId',
          'proposalSequence',
          'toolId',
          'alias',
          'providerCallId',
          'canonicalArguments',
          'effects',
          'outcome',
          'changes',
        });
        return ToolInvocationActivity(
          id: ToolInvocationId(_read(item, 'id')),
          preparedSequence: _read(item, 'preparedSequence'),
          modelInvocationId: ModelInvocationId(
            _read(item, 'modelInvocationId'),
          ),
          proposalSequence: _read(item, 'proposalSequence'),
          toolId: ToolId(_read(item, 'toolId')),
          alias: _read(item, 'alias'),
          providerCallId: _read(item, 'providerCallId'),
          canonicalArguments: _read(item, 'canonicalArguments'),
          effects: _effects(item['effects']),
          outcome: _outcome(item['outcome']),
          changes: _list(item, 'changes').map((change) {
            _fields(change, {
              'sequence',
              'kind',
              'policyDecision',
              'effects',
              'interruptionId',
              'approved',
              'progress',
              'outcome',
            });
            final progress = _optionalMap(change['progress']);
            if (progress != null) _fields(progress, {'kind', 'content'});
            return ToolActivityChange(
              sequence: _read(change, 'sequence'),
              kind: _enum(ToolActivityKind.values, change['kind']),
              policyDecision: change['policyDecision'] == null
                  ? null
                  : _enum(
                      ToolActivityPolicyDecision.values,
                      change['policyDecision'],
                    ),
              effects: _effects(change['effects']),
              interruptionId: change['interruptionId'] == null
                  ? null
                  : RunInterruptionId(_read(change, 'interruptionId')),
              approved: _read<bool?>(change, 'approved'),
              progress: progress == null
                  ? null
                  : ToolProgress(
                      kind: _enum(ToolProgressKind.values, progress['kind']),
                      content: _read(progress, 'content'),
                    ),
              outcome: _outcome(change['outcome']),
            );
          }),
        );
      }),
      rejectedProposals: _list(value, 'rejectedProposals').map((item) {
        _fields(item, {
          'sequence',
          'modelInvocationId',
          'proposalSequence',
          'proposal',
          'kind',
          'message',
        });
        return RejectedToolProposalActivity(
          sequence: _read(item, 'sequence'),
          modelInvocationId: ModelInvocationId(
            _read(item, 'modelInvocationId'),
          ),
          proposalSequence: _read(item, 'proposalSequence'),
          proposal: _proposal(_read(item, 'proposal')),
          kind: _enum(ToolProposalFailureKind.values, item['kind']),
          message: _read(item, 'message'),
        );
      }),
      failure: _failure(value['failure']),
    );
    if (status == HistoricalRunStatus.interrupted) {
      RunLifecycleActivity? latestLifecycle;
      for (final item in activity.lifecycle) {
        if (item.state == RunState.completed ||
            item.state == RunState.failed ||
            item.state == RunState.cancelled) {
          throw const FormatException(
            'Interrupted history cannot contain terminal lifecycle observations.',
          );
        }
        if (latestLifecycle == null ||
            item.sequence > latestLifecycle.sequence) {
          latestLifecycle = item;
        }
      }
      if (activity.failure != null ||
          (latestLifecycle != null && latestLifecycle.state != state)) {
        throw const FormatException(
          'Interrupted history must retain consistent nonterminal observations.',
        );
      }
      if (state == RunState.created &&
          (activity.sequence != 0 ||
              activity.lifecycle.isNotEmpty ||
              activity.models.isNotEmpty ||
              activity.tools.isNotEmpty ||
              activity.rejectedProposals.isNotEmpty)) {
        throw const FormatException(
          'Created interrupted history must have no observed activity.',
        );
      }
    }
    return HistoricalRunEvidence._(status, record, activity, value);
  }

  final HistoricalRunStatus status;

  /// Authoritative terminal product record; absent for interrupted history.
  final RunRecord? record;

  /// Last retained observations, without synthesized settlement or authority.
  final RunActivitySnapshot activity;
  final Map<String, Object?> _json;

  Map<String, Object?> toJson() => _json;
}

Map<String, Object?>? _failureMap(ActivityFailure? failure) => failure == null
    ? null
    : {
        'kind': failure.kind,
        'message': failure.message,
        'providerCode': failure.providerCode,
      };

ActivityFailure? _failure(Object? value) {
  final map = _optionalMap(value);
  if (map == null) return null;
  _fields(map, {'kind', 'message', 'providerCode'});
  return ActivityFailure(
    kind: _read(map, 'kind'),
    message: _read(map, 'message'),
    providerCode: _read<String?>(map, 'providerCode'),
  );
}

Map<String, Object?> _proposalMap(ProviderToolProposal proposal) => {
  'providerCallId': proposal.providerCallId,
  'alias': proposal.alias,
  'arguments': proposal.arguments,
};

ProviderToolProposal _proposal(Map<String, Object?> map) {
  _fields(map, {'providerCallId', 'alias', 'arguments'});
  return ProviderToolProposal(
    providerCallId: _read(map, 'providerCallId'),
    alias: _read(map, 'alias'),
    arguments: _read(map, 'arguments'),
  );
}

Map<String, Object?>? _outcomeMap(ToolOutcomeActivity? outcome) =>
    outcome == null
    ? null
    : {
        'disposition': outcome.disposition.name,
        'failureKind': outcome.failureKind?.name,
        'effectCertainty': outcome.effectCertainty.name,
        'modelContent': outcome.modelContent,
      };

ToolOutcomeActivity? _outcome(Object? value) {
  final map = _optionalMap(value);
  if (map == null) return null;
  _fields(map, {
    'disposition',
    'failureKind',
    'effectCertainty',
    'modelContent',
  });
  return ToolOutcomeActivity(
    disposition: _enum(ToolOutcomeDisposition.values, map['disposition']),
    failureKind: map['failureKind'] == null
        ? null
        : _enum(ToolFailureKind.values, map['failureKind']),
    effectCertainty: _enum(EffectCertainty.values, map['effectCertainty']),
    modelContent: _read(map, 'modelContent'),
  );
}

Map<String, Object?>? _effectsMap(EffectDescription? effects) => effects == null
    ? null
    : {
        'effects': effects.effects.map((effect) => effect.name),
        'targets': effects.targets.map((target) => target.uri.toString()),
        'summary': effects.summary,
        'uncertainty': effects.uncertainty.name,
      };

EffectDescription? _effects(Object? value) {
  final map = _optionalMap(value);
  if (map == null) return null;
  _fields(map, {'effects', 'targets', 'summary', 'uncertainty'});
  return EffectDescription(
    effects: _read<List<Object?>>(
      map,
      'effects',
    ).map((item) => _enum(ToolEffect.values, item)),
    targets: _read<List<Object?>>(
      map,
      'targets',
    ).map((item) => EffectTarget(uri: Uri.parse(_typed<String>(item)))),
    summary: _read(map, 'summary'),
    uncertainty: _enum(EffectUncertainty.values, map['uncertainty']),
  );
}

Map<String, Object?>? _optionalMap(Object? value) =>
    value == null ? null : _typed<Map<String, Object?>>(value);

Iterable<Map<String, Object?>> _list(Map<String, Object?> map, String key) =>
    _read<List<Object?>>(map, key).map(_typed<Map<String, Object?>>);

T _read<T>(Map<String, Object?> map, String key) => _typed<T>(map[key]);

T _typed<T>(Object? value) {
  if (value is! T) {
    throw const FormatException('Invalid historical field type.');
  }
  return value;
}

T _enum<T extends Enum>(List<T> values, Object? name) {
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw const FormatException('Invalid historical enum value.');
}

void _fields(Map<String, Object?> map, Set<String> keys) {
  if (map.length != keys.length || !keys.every(map.containsKey)) {
    throw const FormatException('Unexpected or missing historical fields.');
  }
}

const _tooLarge = HistoricalRunEvidenceFailure(
  code: 'result_too_large',
  message: 'Historical evidence exceeds the bounded read limit.',
);

/// Charge each occurrence before retaining it. Never size an allocation from
/// an unchecked collection length or encode a whole string to measure it.
final class _Snapshot {
  _Snapshot({this.projecting = false});

  // Only the internal activity projection emits lazy arrays. External JSON
  // must actually contain lists, not arbitrary iterables.
  final bool projecting;
  int _nodes = HistoricalRunEvidenceLimits.maxNodes;
  int _bytes = HistoricalRunEvidenceLimits.maxBytes;

  Map<String, Object?> map(Map<String, Object?> source) =>
      _copy(source, 0)! as Map<String, Object?>;

  Object? _copy(Object? item, int depth) {
    if (--_nodes < 0 || depth > HistoricalRunEvidenceLimits.maxDepth) {
      throw _tooLarge;
    }
    if (item is Map<String, Object?>) {
      if (item.length > _nodes) throw _tooLarge;
      _use(2); // braces
      final result = <String, Object?>{};
      for (final entry in item.entries) {
        _use(result.isEmpty ? 1 : 2); // colon and, after first, comma
        _string(entry.key);
        result[entry.key] = _copy(entry.value, depth + 1);
      }
      return UnmodifiableMapView(result);
    }
    if (item is Iterable<Object?> && (projecting || item is List<Object?>)) {
      if (item is List<Object?> && item.length > _nodes) throw _tooLarge;
      _use(2); // brackets
      final result = <Object?>[];
      for (final child in item) {
        if (result.isNotEmpty) _use(1);
        result.add(_copy(child, depth + 1));
      }
      return UnmodifiableListView(result);
    }
    if (item is String) {
      _string(item);
    } else if (item == null || item is bool) {
      _use(item == false ? 5 : 4);
    } else if (item is num && item.isFinite) {
      _use(item.toString().length);
    } else {
      throw const FormatException('Invalid historical JSON value.');
    }
    return item;
  }

  void _use(int count) {
    _bytes -= count;
    if (_bytes < 0) throw _tooLarge;
  }

  void _string(String value) {
    // Two quotes and at least one byte per UTF-16 code unit. Charge just
    // the extra UTF-8/JSON escape bytes as we discover them.
    _use(2 + value.length);
    for (var i = 0; i < value.length; i++) {
      final unit = value.codeUnitAt(i);
      if (unit < 0x20) {
        // \b, \t, \n, \f, \r; all other control escapes are \u00XX.
        _use(switch (unit) {
          8 || 9 || 10 || 12 || 13 => 1,
          _ => 5,
        });
      } else if (unit == 0x22 || unit == 0x5c) {
        _use(1);
      } else if (unit >= 0xd800 && unit <= 0xdfff) {
        if (unit <= 0xdbff &&
            i + 1 < value.length &&
            (value.codeUnitAt(i + 1) & 0xfc00) == 0xdc00) {
          _use(2); // Four UTF-8 bytes for the pair.
          i++;
        } else {
          _use(5); // jsonEncode escapes an unpaired surrogate as \uXXXX.
        }
      } else if (unit >= 0x80) {
        _use(unit <= 0x7ff ? 1 : 2);
      }
    }
  }
}

/// Scan value starts and delimiters with at most maxDepth + 1 stack entries.
/// jsonDecode remains responsible for grammar, escapes and number parsing. A
/// reviver or post-decode walk would run too late to bound parser allocation
/// (and would miss values overwritten by duplicate object keys).
void _checkJsonStructure(String text) {
  var nodes = HistoricalRunEvidenceLimits.maxNodes;
  final closers = <int>[];
  var startsValue = true;
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    switch (c) {
      case 0x20 || 0x09 || 0x0a || 0x0d: // JSON whitespace
        continue;
      case 0x7d || 0x5d: // } ]
        if (closers.isEmpty || closers.removeLast() != c) {
          throw const FormatException('Unmatched historical JSON delimiter.');
        }
        startsValue = false;
      case 0x2c: // A comma starts an array value or an object key.
        startsValue = closers.isNotEmpty && closers.last == 0x5d;
      case 0x3a: // :
        startsValue = true;
      default:
        if (closers.length > HistoricalRunEvidenceLimits.maxDepth ||
            (startsValue && --nodes < 0)) {
          throw _tooLarge;
        }
        startsValue = false;
        if (c == 0x7b || c == 0x5b) {
          // { [
          startsValue = c == 0x5b;
          closers.add(startsValue ? 0x5d : 0x7d);
        } else if (c == 0x22) {
          // Skip a key or string value, including escapes.
          while (++i < text.length) {
            final unit = text.codeUnitAt(i);
            if (unit == 0x22) break;
            if (unit == 0x5c) i++;
          }
        }
    }
  }
}
