import 'dart:async';

import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';

/// Project storage is authoritative; no selection or schema cache is retained.
final class AgentSelectionBackend implements AgentSelectionService {
  AgentSelectionBackend(this._storage, this._catalog);

  final ProjectStorageService _storage;
  final AgentCatalogService _catalog;
  final _resolutionTails = <String, Future<void>>{};

  static const _access = ProjectStorageAccessMode.durableOrTemporary;
  static const _schema =
      '''
CREATE TABLE adele_agent_selections (
  session_id TEXT NOT NULL PRIMARY KEY REFERENCES adele_product_sessions(id),
  selected_agent_id TEXT CHECK (
    selected_agent_id IS NULL OR typeof(selected_agent_id) = 'text'),
  revision INTEGER NOT NULL CHECK (
    typeof(revision) = 'integer' AND
    revision BETWEEN 1 AND ${AgentSelectionLimits.maxRevision})
);
''';

  @override
  Future<AgentSelectionSnapshot> readSessionSelection(String sessionId) async {
    final AgentSelectionSnapshot empty;
    try {
      empty = AgentSelectionSnapshot(
        sessionId: sessionId,
        selectedAgentId: null,
        revision: 0,
      );
    } on FormatException {
      throw _failure('invalid_request', 'Invalid Session identity.');
    }
    final List<RelationalRow> rows;
    try {
      await _storage.ensureSchemaForSession(sessionId, [_schema], _access);
      rows = await _storage.queryForSession(
        sessionId,
        '''SELECT session_id, selected_agent_id, revision
           FROM adele_agent_selections WHERE session_id = :session LIMIT 2''',
        {':session': sessionId},
        _access,
      );
    } on Object {
      throw _failure(
        'storage_unavailable',
        'Agent selection storage is unavailable.',
      );
    }
    if (rows.isEmpty) return empty;
    try {
      final row = rows.single.values;
      if (row.length != 3 ||
          !row.containsKey('selected_agent_id') ||
          row['session_id'] != sessionId ||
          row['revision'] is! int ||
          (row['revision']! as int) < 1) {
        throw const FormatException('Invalid stored selection.');
      }
      return AgentSelectionSnapshot(
        sessionId: sessionId,
        selectedAgentId: row['selected_agent_id'] as String?,
        revision: row['revision']! as int,
      );
    } on Object {
      throw _failure('corrupt_state', 'Stored Agent selection is invalid.');
    }
  }

  @override
  Future<AgentSelectionResolution> resolveSessionSelection(
    String sessionId,
  ) async {
    final result = await resolveSessionSelectionWithDefinition(sessionId);
    return result.resolution;
  }

  /// Keeps the exact observed definition available to native callers without
  /// sending instructions over the selection service or reading Agents twice.
  Future<
    ({AgentSelectionResolution resolution, AgentDefinition? selectedAgent})
  >
  resolveSessionSelectionWithDefinition(String sessionId) async {
    // Selection and Run capture have independent dispatchers. Queue only their
    // resolutions, never the result or error: every caller observes fresh state.
    final previous = _resolutionTails[sessionId];
    final done = Completer<void>();
    _resolutionTails[sessionId] = done.future;
    try {
      if (previous != null) await previous;
      return await _resolve(sessionId);
    } finally {
      if (_resolutionTails[sessionId] == done.future) {
        _resolutionTails.remove(sessionId);
      }
      done.complete();
    }
  }

  Future<
    ({AgentSelectionResolution resolution, AgentDefinition? selectedAgent})
  >
  _resolve(String sessionId) async {
    var selection = await readSessionSelection(sessionId);
    final catalog = await _readCatalog();
    final byId = <String, AgentDefinition>{};
    final choices = <AgentSelectionChoice>[];
    try {
      for (final agent in catalog.agents) {
        if (byId.containsKey(agent.id)) throw _catalogUnavailable;
        byId[agent.id] = agent;
        choices.add(AgentSelectionChoice(id: agent.id, name: agent.name));
      }
    } on FormatException {
      throw _catalogUnavailable;
    }
    choices.sort(_compareChoices);

    final selectedId = selection.selectedAgentId;
    final resolvedId = catalog.isComplete && !byId.containsKey(selectedId)
        ? choices.firstOrNull?.id
        : selectedId;
    if (resolvedId != selectedId) {
      final next = _proposeChange(sessionId, resolvedId, selection.revision);
      selection = await _write(selection, next, observedCatalog: catalog);
    }
    return (
      resolution: AgentSelectionResolution(
        selection: selection,
        isComplete: catalog.isComplete,
        choices: choices,
      ),
      selectedAgent: byId[selection.selectedAgentId],
    );
  }

  @override
  Future<AgentSelectionSnapshot> updateSessionSelection(
    String sessionId,
    String? selectedAgentId,
    int expectedRevision,
  ) async {
    final next = _proposeChange(sessionId, selectedAgentId, expectedRevision);
    final current = await readSessionSelection(sessionId);
    if (current.revision != expectedRevision) {
      throw _failure(
        'stale_revision',
        'Agent selection changed. Read it again.',
      );
    }
    return _write(current, next);
  }

  Future<AgentCatalogSnapshot> _readCatalog() async {
    try {
      return await _catalog.readAgents();
    } on Object {
      throw _catalogUnavailable;
    }
  }

  Future<AgentSelectionSnapshot> _write(
    AgentSelectionSnapshot current,
    AgentSelectionSnapshot next, {
    AgentCatalogSnapshot? observedCatalog,
  }) async {
    final sessionId = current.sessionId;
    final expectedRevision = current.revision;
    if (expectedRevision == AgentSelectionLimits.maxRevision) {
      throw _failure(
        'revision_exhausted',
        'Agent selection revision limit reached.',
      );
    }
    final selectedAgentId = next.selectedAgentId;
    if (selectedAgentId != null) {
      final catalog = observedCatalog ?? await _readCatalog();
      if (!catalog.agents.any((agent) => agent.id == selectedAgentId)) {
        throw catalog.isComplete
            ? _failure('agent_not_found', 'The requested Agent does not exist.')
            : _failure(
                'catalog_incomplete',
                'The Agent catalog observation is incomplete.',
              );
      }
    }
    final change = RelationalStatement(
      sql: expectedRevision == 0
          ? '''INSERT INTO adele_agent_selections
               (session_id, selected_agent_id, revision)
               VALUES (:session, :agent, :next)'''
          : '''UPDATE adele_agent_selections
               SET selected_agent_id = :agent, revision = :next
               WHERE session_id = :session AND revision = :expected''',
      parameters: {
        ':session': sessionId,
        ':agent': selectedAgentId,
        ':next': next.revision,
        if (expectedRevision != 0) ':expected': expectedRevision,
      },
      expectedRows: 1,
    );
    try {
      await _storage.transactionForSession(sessionId, [change], _access);
    } on Object {
      // Even a CAS loser is unconfirmed across this void transaction transport.
      // Never parse host errors, retry, or mistake a later read for this ack.
      throw _failure(
        'outcome_uncertain',
        'The selection write was not acknowledged. Read it before another change.',
      );
    }
    return next;
  }
}

int _compareChoices(AgentSelectionChoice a, AgentSelectionChoice b) {
  String key(AgentSelectionChoice choice) {
    final name = choice.name.trim();
    return name.isEmpty ? choice.id : name;
  }

  final order = key(a).compareTo(key(b));
  return order == 0 ? a.id.compareTo(b.id) : order;
}

// Validate explicit requests before storage access. At the limit, defer the
// exhaustion failure until _write so a stale baseline still fails first.
AgentSelectionSnapshot _proposeChange(
  String sessionId,
  String? selectedAgentId,
  int expectedRevision,
) {
  try {
    if (expectedRevision < 0 ||
        expectedRevision > AgentSelectionLimits.maxRevision) {
      throw const FormatException('Invalid expected revision.');
    }
    return AgentSelectionSnapshot(
      sessionId: sessionId,
      selectedAgentId: selectedAgentId,
      revision: expectedRevision == AgentSelectionLimits.maxRevision
          ? expectedRevision
          : expectedRevision + 1,
    );
  } on FormatException {
    throw _failure('invalid_request', 'Invalid Agent selection request.');
  }
}

const _catalogUnavailable = AgentSelectionFailure(
  code: 'catalog_unavailable',
  message: 'Agent configuration could not be read.',
);

AgentSelectionFailure _failure(String code, String message) =>
    AgentSelectionFailure(code: code, message: message);
