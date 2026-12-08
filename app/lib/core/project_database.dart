import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_environment/adele_environment.dart'
    show environmentInitialExpectedRowsLimit, environmentInitialInsertLimit;
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import 'execution_evidence.dart';
import 'execution_evidence_schema.dart';
import 'presentation_preference_key.dart';

const _preferenceOwner = 'dev.adele.presentation-preferences';
const _preferenceSchema = '''CREATE TABLE adele_presentation_preferences (
  session_id TEXT NOT NULL REFERENCES adele_product_sessions(id),
  owner_id TEXT NOT NULL,
  preference_key TEXT NOT NULL,
  value INTEGER NOT NULL CHECK (value IN (0, 1)),
  PRIMARY KEY (session_id, owner_id, preference_key)
)''';

/// Private application persistence for one Project. The connection stays here.
final class ProjectDatabase {
  ProjectDatabase._(
    this._database,
    this.path,
    this._root,
    this._relativePath,
    this._temporaryDirectory,
  );

  final Database _database;
  final String path;
  final String _root;
  final String _relativePath;
  final Directory? _temporaryDirectory;
  bool _closed = false;
  final Map<RunId, RunActivitySnapshot> _executionActivity = {};

  /// Whether the host-owned connection has no active transaction.
  bool get autocommit {
    _requireOpen();
    return _database.autocommit;
  }

  /// Validates the selected backing and initializes its core-owned schema.
  static ProjectDatabase open(ProjectBacking backing) {
    final String root = _sourceDirectory(
      backing.sourceLocation,
    ).resolveSymbolicLinksSync();
    return _open(root, backing.databaseRelativePath);
  }

  /// A lifecycle-owned on-disk store, unrelated to the Project's source path.
  /// It uses the current schema and published identities, not a new Project.
  static ProjectDatabase openTemporary({
    required Project project,
    required Iterable<Task> tasks,
    required Iterable<Environment> environments,
    required Iterable<Session> sessions,
    required Iterable<(SessionId, EnvironmentId)> authorities,
  }) {
    final directory = Directory.systemTemp.createTempSync(
      'adele-project-storage-',
    );
    ProjectDatabase? database;
    try {
      final opened = database = _open(
        directory.resolveSymbolicLinksSync(),
        'project.sqlite',
        temporaryDirectory: directory,
      );
      final connection = opened._database;
      _transaction(connection, () {
        connection.execute(
          'INSERT INTO adele_product_projects (id, source_location) VALUES (?, ?)',
          [project.id.value, project.sourceLocation.toString()],
        );
        for (final task in tasks) {
          opened._insertTask(task);
        }
        for (final environment in environments) {
          opened._insertEnvironment(environment);
        }
        for (final session in sessions) {
          opened._insertSession(session);
        }
        for (final (sessionId, environmentId) in authorities) {
          opened._insertSessionAuthority(sessionId, environmentId);
        }
      });
      return opened;
    } catch (_) {
      if (database != null) {
        database.close();
      } else {
        directory.deleteSync(recursive: true);
      }
      rethrow;
    }
  }

  static ProjectDatabase _open(
    String root,
    String relativePath, {
    Directory? temporaryDirectory,
  }) {
    final String path = _backingPath(root, relativePath);
    final Database database = sqlite3.open(path);
    try {
      database.execute('PRAGMA foreign_keys = ON');
      MigrationCoordinator(database).migrate(
        ownerId: 'dev.adele.product',
        migrations: <void Function(Database)>[
          // The current pre-release v1 baseline, not product migration history.
          (Database database) => database.execute('''
            CREATE TABLE adele_product_projects (
              id TEXT PRIMARY KEY,
              source_location TEXT NOT NULL
            );
            CREATE TABLE adele_product_tasks (
              id TEXT PRIMARY KEY,
              project_id TEXT NOT NULL,
              title TEXT NOT NULL,
              FOREIGN KEY (project_id) REFERENCES adele_product_projects(id)
            );
            CREATE TABLE adele_product_environments (
              id TEXT PRIMARY KEY,
              task_id TEXT NOT NULL,
              role TEXT NOT NULL,
              provider_id TEXT NOT NULL,
              provider_state_json TEXT NOT NULL,
              FOREIGN KEY (task_id) REFERENCES adele_product_tasks(id)
            );
            CREATE UNIQUE INDEX adele_product_primary_environment
              ON adele_product_environments(task_id) WHERE role = 'primary';
            CREATE TABLE adele_product_sessions (
              id TEXT PRIMARY KEY,
              task_id TEXT NOT NULL,
              strategy_id TEXT NOT NULL,
              FOREIGN KEY (task_id) REFERENCES adele_product_tasks(id)
            );
            CREATE TABLE adele_product_session_environment_authority (
              session_id TEXT PRIMARY KEY,
              environment_id TEXT NOT NULL,
              FOREIGN KEY (session_id) REFERENCES adele_product_sessions(id),
              FOREIGN KEY (environment_id) REFERENCES adele_product_environments(id)
            );
            CREATE TABLE adele_product_runs (
              id TEXT PRIMARY KEY,
              session_id TEXT NOT NULL,
              terminal_state TEXT NOT NULL
                CHECK (terminal_state IN ('completed', 'failed', 'cancelled')),
              UNIQUE (id, session_id),
              FOREIGN KEY (session_id) REFERENCES adele_product_sessions(id)
            );
          '''),
        ],
      );
      // Reject an obsolete product baseline before creating execution tables.
      validateExecutionProductIdentity(database);
      MigrationCoordinator(database).migrate(
        ownerId: 'dev.adele.execution',
        migrations: [(database) => database.execute(executionEvidenceSchema)],
      );
      validateExecutionEvidenceSchema(database);
      MigrationCoordinator(database).migrate(
        ownerId: _preferenceOwner,
        migrations: [(database) => database.execute(_preferenceSchema)],
      );
      // A version row alone does not establish this host-owned table's constraints.
      final schema = database.select(
        "SELECT sql FROM sqlite_schema WHERE type = 'table' AND name = 'adele_presentation_preferences'",
      );
      String normalized(String sql) =>
          sql.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
      if (schema.isEmpty ||
          normalized(_text(schema.single, 'sql')) !=
              normalized(_preferenceSchema)) {
        throw const FormatException(
          'Unsupported presentation preference schema.',
        );
      }
      return ProjectDatabase._(
        database,
        path,
        root,
        relativePath,
        temporaryDirectory,
      );
    } catch (_) {
      database.close();
      rethrow;
    }
  }

  /// Loads or creates the identity, committing any source refresh before return.
  Project openProject({
    required Uri sourceLocation,
    required ProjectId Function() nextProjectId,
  }) {
    _requireOpen();
    if (_sourceDirectory(sourceLocation).resolveSymbolicLinksSync() != _root) {
      throw ArgumentError.value(
        sourceLocation,
        'sourceLocation',
        'The selected source must contain this Project database.',
      );
    }
    _backingPath(_root, _relativePath);
    return _transaction(_database, () {
      final ResultSet rows = _database.select(
        'SELECT id, source_location FROM adele_product_projects LIMIT 2',
      );
      if (rows.length > 1) {
        throw StateError('A Project database contains multiple Projects.');
      }
      final ProjectId id;
      if (rows.isEmpty) {
        id = nextProjectId();
        _database.execute(
          'INSERT INTO adele_product_projects (id, source_location) '
          'VALUES (?, ?)',
          <Object?>[id.value, sourceLocation.toString()],
        );
      } else {
        final Object? storedId = rows.single['id'];
        final Object? storedSource = rows.single['source_location'];
        if (storedId is! String || storedSource is! String) {
          throw const FormatException('Invalid persisted Project fields.');
        }
        id = ProjectId(storedId);
        final Uri persistedSource = Uri.parse(storedSource);
        if (persistedSource.toString() != storedSource) {
          throw const FormatException('Invalid persisted Project source URI.');
        }
        // A previous location may no longer exist or use this host's path syntax.
        _validateSourceUri(persistedSource);
        if (storedSource != sourceLocation.toString()) {
          _database.execute(
            'UPDATE adele_product_projects SET source_location = ? WHERE id = ?',
            <Object?>[sourceLocation.toString(), id.value],
          );
        }
      }
      return Project(id: id, sourceLocation: sourceLocation);
    });
  }

  /// Parses a complete semantic snapshot without consulting providers or strategies.
  /// The store validates graph relationships and conflicts before publication.
  ({
    List<Task> tasks,
    List<Environment> environments,
    List<Session> sessions,
    List<(SessionId, EnvironmentId)> authorities,
    List<RunRecord> runRecords,
  })
  loadProductGraph() {
    _requireOpen();
    return _transaction(_database, () {
      final tasks = <Task>[
        for (final row in _database.select('SELECT * FROM adele_product_tasks'))
          Task(
            id: TaskId(_text(row, 'id')),
            projectId: ProjectId(_text(row, 'project_id')),
            title: _text(row, 'title'),
          ),
      ];
      final environments = <Environment>[];
      for (final row in _database.select(
        'SELECT * FROM adele_product_environments',
      )) {
        final Object? state = jsonDecode(_text(row, 'provider_state_json'));
        if (state is! Map<String, Object?>) {
          throw const FormatException(
            'Environment provider state must be a JSON object.',
          );
        }
        environments.add(
          Environment(
            id: EnvironmentId(_text(row, 'id')),
            taskId: TaskId(_text(row, 'task_id')),
            role: EnvironmentRole.values.byName(_text(row, 'role')),
            providerId: ProviderId(_text(row, 'provider_id')),
            providerState: state,
          ),
        );
      }
      final sessions = <Session>[
        for (final row in _database.select(
          'SELECT * FROM adele_product_sessions',
        ))
          Session(
            id: SessionId(_text(row, 'id')),
            taskId: TaskId(_text(row, 'task_id')),
            strategyId: OrchestrationStrategyId(_text(row, 'strategy_id')),
          ),
      ];
      final authorities = <(SessionId, EnvironmentId)>[
        for (final row in _database.select(
          'SELECT * FROM adele_product_session_environment_authority',
        ))
          (
            SessionId(_text(row, 'session_id')),
            EnvironmentId(_text(row, 'environment_id')),
          ),
      ];
      final runRecords = <RunRecord>[
        for (final row in _database.select('SELECT * FROM adele_product_runs'))
          RunRecord(
            id: RunId(_text(row, 'id')),
            sessionId: SessionId(_text(row, 'session_id')),
            state: RunTerminalState.values.byName(_text(row, 'terminal_state')),
          ),
      ];
      return (
        tasks: tasks,
        environments: environments,
        sessions: sessions,
        authorities: authorities,
        runRecords: runRecords,
      );
    });
  }

  /// Task, finalized primary Environment, and required initial plugin rows form
  /// one durable publication unit. Schema preparation remains a separate call.
  void insertTaskWithPrimaryEnvironment(
    Task task,
    Environment environment, {
    List<RelationalStatement> initialInserts = const [],
  }) {
    _requireOpen();
    if (environment.taskId != task.id ||
        environment.role != EnvironmentRole.primary ||
        environment.providerState == null) {
      throw StateError(
        'A durable Task requires its finalized primary Environment.',
      );
    }
    if (initialInserts.length > environmentInitialInsertLimit) {
      throw ArgumentError('Task initialization exceeds its insert limit.');
    }
    _backingPath(_root, _relativePath);
    _transaction(_database, () {
      _insertTask(task);
      _insertEnvironment(environment);
      for (final operation in initialInserts) {
        _validateInitialInsert(operation);
        _executePluginStatement(operation);
      }
    });
  }

  void _insertTask(Task task) => _database.execute(
    'INSERT INTO adele_product_tasks (id, project_id, title) VALUES (?, ?, ?)',
    [task.id.value, task.projectId.value, task.title],
  );

  void _insertEnvironment(Environment environment) {
    if (environment.providerState == null) {
      throw StateError('A stored Environment requires provider state.');
    }
    _database.execute(
      'INSERT INTO adele_product_environments '
      '(id, task_id, role, provider_id, provider_state_json) VALUES (?, ?, ?, ?, ?)',
      [
        environment.id.value,
        environment.taskId.value,
        environment.role.name,
        environment.providerId.value,
        jsonEncode(environment.providerState),
      ],
    );
  }

  /// Session identity and its same-Task Environment association commit together.
  void insertSessionWithAuthority(
    Session session,
    EnvironmentId environmentId,
  ) {
    _requireOpen();
    _backingPath(_root, _relativePath);
    _transaction(_database, () {
      final environments = _database.select(
        'SELECT task_id FROM adele_product_environments WHERE id = ?',
        [environmentId.value],
      );
      if (environments.isEmpty ||
          environments.single['task_id'] != session.taskId.value) {
        throw StateError('A durable Session requires a same-Task Environment.');
      }
      _insertSession(session);
      _insertSessionAuthority(session.id, environmentId);
    });
  }

  void _insertSession(Session session) => _database.execute(
    'INSERT INTO adele_product_sessions (id, task_id, strategy_id) '
    'VALUES (?, ?, ?)',
    [session.id.value, session.taskId.value, session.strategyId.value],
  );

  void _insertSessionAuthority(
    SessionId sessionId,
    EnvironmentId environmentId,
  ) => _database.execute(
    'INSERT INTO adele_product_session_environment_authority '
    '(session_id, environment_id) VALUES (?, ?)',
    [sessionId.value, environmentId.value],
  );

  /// The terminal-only view still validates every unsealed root and child row.
  List<RunActivitySnapshot> loadExecutionHistory(Iterable<RunRecord> records) =>
      loadExecutionRestoreSet(records).terminal;

  /// Returns both immutable sets only after complete product/evidence validation.
  ({List<RunActivitySnapshot> terminal, List<RunActivitySnapshot> unsealed})
  loadExecutionRestoreSet(Iterable<RunRecord> records) {
    _requireOpen();
    final restored = _transaction(
      _database,
      () => loadExecutionEvidence(_database, records),
    );
    _executionActivity
      ..clear()
      ..addEntries([
        for (final activity in [...restored.terminal, ...restored.unsealed])
          MapEntry(activity.runId, activity),
      ]);
    return restored;
  }

  RunActivitySnapshot? _previousActivity(RunId runId) {
    if (_executionActivity[runId] case final activity?) return activity;
    if (_database.select(
      'SELECT run_id FROM adele_execution_run_activity WHERE run_id = ?',
      [runId.value],
    ).isEmpty) {
      if (_database.select('SELECT id FROM adele_product_runs WHERE id = ?', [
        runId.value,
      ]).isNotEmpty) {
        throw const FormatException('Missing terminal Run activity root.');
      }
      return null;
    }
    loadExecutionRestoreSet(loadProductGraph().runRecords);
    return _executionActivity[runId];
  }

  /// Return acknowledges COMMIT, not admission or a pending background write.
  void checkpointRunActivity(RunActivitySnapshot activity) {
    _requireOpen();
    validatePartialRunActivity(activity);
    _backingPath(_root, _relativePath);
    final previous = _previousActivity(activity.runId);
    if (previous != null) validateRunActivityExtension(previous, activity);
    _transaction(_database, () {
      insertExecutionEvidence(_database, activity, previous: previous);
    });
    _executionActivity[activity.runId] = activity;
  }

  /// Commits a terminal record and all evidence without replacing an identity.
  void insertTerminalRun(RunRecord record, RunActivitySnapshot activity) {
    _requireOpen();
    validateTerminalRunActivity(record, activity);
    _backingPath(_root, _relativePath);
    final previous = _previousActivity(activity.runId);
    _transaction(_database, () {
      _database.execute(
        'INSERT INTO adele_product_runs (id, session_id, terminal_state) '
        'VALUES (?, ?, ?)',
        [record.id.value, record.sessionId.value, record.state.name],
      );
      if (previous != null) validateRunActivityExtension(previous, activity);
      insertExecutionEvidence(
        _database,
        activity,
        previous: previous,
        seal: true,
      );
    });
    _executionActivity[activity.runId] = activity;
  }

  /// Refreshes only opaque provider state, never semantic identity/relationships.
  void updateEnvironmentState(Environment environment) {
    _requireOpen();
    if (environment.providerState == null) {
      throw StateError('A durable Environment requires provider state.');
    }
    _backingPath(_root, _relativePath);
    _transaction(_database, () {
      _database.execute(
        'UPDATE adele_product_environments SET provider_state_json = ? '
        'WHERE id = ? AND task_id = ? AND role = ? AND provider_id = ?',
        [
          jsonEncode(environment.providerState),
          environment.id.value,
          environment.taskId.value,
          environment.role.name,
          environment.providerId.value,
        ],
      );
      if (_database.updatedRows != 1) {
        throw StateError('The durable Environment identity does not match.');
      }
    });
  }

  bool? readBooleanPreference(
    SessionId sessionId,
    PresentationPreferenceKey key,
  ) {
    _requireOpen();
    final rows = _database.select(
      'SELECT value FROM adele_presentation_preferences '
      'WHERE session_id = ? AND owner_id = ? AND preference_key = ?',
      [sessionId.value, key.owner, key.key],
    );
    if (rows.isEmpty) return null;
    final value = rows.single['value'];
    if (value is int && (value == 0 || value == 1)) return value == 1;
    throw const FormatException('Invalid stored Boolean preference.');
  }

  /// Returns true only after a change commits. Never repair malformed data.
  bool writeBooleanPreference(
    SessionId sessionId,
    PresentationPreferenceKey key,
    bool value,
  ) {
    _requireOpen();
    _backingPath(_root, _relativePath);
    return _transaction(_database, () {
      if (readBooleanPreference(sessionId, key) == value) return false;
      _database.execute(
        'INSERT INTO adele_presentation_preferences '
        '(session_id, owner_id, preference_key, value) VALUES (?, ?, ?, ?) '
        'ON CONFLICT (session_id, owner_id, preference_key) DO UPDATE SET value = excluded.value',
        [sessionId.value, key.owner, key.key, value ? 1 : 0],
      );
      if (_database.updatedRows != 1) {
        throw StateError('Preference was not written.');
      }
      return true;
    });
  }

  /// The calling host service supplies the connection-owned PluginId as owner.
  void ensurePluginSchema(
    String ownerId,
    List<String> migrations, {
    bool definitionsOnly = false,
  }) {
    _requireOpen();
    if (const {
      'dev.adele.product',
      'dev.adele.execution',
      _preferenceOwner,
    }.contains(ownerId)) {
      throw ArgumentError.value(
        ownerId,
        'ownerId',
        'Core schema owner is reserved.',
      );
    }
    if (migrations.isEmpty) {
      throw ArgumentError('A plugin schema requires its current baseline.');
    }
    final scripts = <List<String>>[];
    for (final sql in migrations) {
      // Deliberately not a SQL parser. Reject quoting/comment forms that could
      // hide separators, then validate every fragment before touching SQLite.
      if (RegExp(r'--|/\*|\*/|["`\[\]\x00]').hasMatch(sql)) {
        throw ArgumentError('Unsupported plugin migration SQL syntax.');
      }
      final statements = sql
          .split(';')
          .map((statement) => statement.trim())
          .where((statement) => statement.isNotEmpty)
          .toList();
      if (statements.isEmpty ||
          statements.any(
            (statement) =>
                !RegExp(
                  r'^CREATE\s+TABLE\b',
                  caseSensitive: false,
                ).hasMatch(statement) ||
                "'".allMatches(statement).length.isOdd,
          )) {
        throw ArgumentError(
          'Plugin migrations require CREATE TABLE statements without '
          'semicolons inside quoted literals.',
        );
      }
      // Establishment prepares schema separately from its semantic record
      // transaction. CREATE TABLE AS SELECT would commit data too early.
      if (definitionsOnly &&
          statements.any(
            (statement) => !RegExp(
              r'^CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?'
              r'[A-Za-z_][A-Za-z0-9_]*\s*\(',
              caseSensitive: false,
            ).hasMatch(statement),
          )) {
        throw ArgumentError(
          'Initial schema requires table definitions, not CREATE TABLE AS.',
        );
      }
      scripts.add(statements);
    }
    _backingPath(_root, _relativePath);
    MigrationCoordinator(_database).migrate(
      ownerId: ownerId,
      migrations: [
        for (final statements in scripts)
          (database) {
            for (final sql in statements) {
              final statement = database.prepare(sql, checkNoTail: true);
              try {
                statement.execute();
              } finally {
                statement.close();
              }
            }
          },
      ],
    );
  }

  List<RelationalRow> queryPluginRows(
    String sql,
    Map<String, Object?> parameters,
  ) {
    _requireOpen();
    if (_statementClass(sql) != 'SELECT') {
      throw ArgumentError('Storage queries require a SELECT statement.');
    }
    validateRelationalParameters(parameters.values);
    final statement = _database.prepare(sql, checkNoTail: true);
    try {
      if (!statement.isReadOnly) {
        throw ArgumentError('Storage queries must be read-only.');
      }
      final cursor = statement.iterateWith(
        StatementParameters.named(parameters),
      );
      if (cursor.columnNames.toSet().length != cursor.columnNames.length) {
        throw const FormatException(
          'Relational query column names must be unique.',
        );
      }
      final rows = <RelationalRow>[];
      var bytes = 2;
      while (cursor.moveNext()) {
        if (rows.length == relationalQueryRowLimit) {
          throw StateError('Relational query exceeds its row limit.');
        }
        final row = RelationalRow(
          values: Map<String, Object?>.of(cursor.current),
        );
        bytes += utf8.encode(jsonEncode({'values': row.values})).length + 1;
        if (bytes > relationalQueryByteLimit) {
          throw StateError('Relational query exceeds its byte limit.');
        }
        rows.add(row);
      }
      return List<RelationalRow>.unmodifiable(rows);
    } finally {
      statement.close();
    }
  }

  void executePluginTransaction(List<RelationalStatement> statements) {
    _requireOpen();
    _backingPath(_root, _relativePath);
    _transaction(_database, () {
      for (final operation in statements) {
        _executePluginStatement(operation);
      }
    });
  }

  // Executes inside the caller's existing host-owned transaction.
  void _executePluginStatement(RelationalStatement operation) {
    if (!const {
      'INSERT',
      'UPDATE',
      'DELETE',
    }.contains(_statementClass(operation.sql))) {
      throw ArgumentError(
        'Storage transactions require INSERT, UPDATE, or DELETE statements.',
      );
    }
    final statement = _database.prepare(operation.sql, checkNoTail: true);
    try {
      statement.executeWith(StatementParameters.named(operation.parameters));
      if (operation.expectedRows case final expected?) {
        if (_database.updatedRows != expected) {
          throw StateError(
            'Relational mutation affected an unexpected row count.',
          );
        }
      }
    } finally {
      statement.close();
    }
  }

  void _requireOpen() {
    if (_closed) throw StateError('The Project database is closed.');
  }

  void close() {
    if (_closed) return;
    _database.close();
    _closed = true;
    _temporaryDirectory?.deleteSync(recursive: true);
  }
}

void _validateInitialInsert(RelationalStatement operation) {
  final expected = operation.expectedRows;
  if (expected == null ||
      expected < 1 ||
      expected > environmentInitialExpectedRowsLimit) {
    throw ArgumentError(
      'Initial inserts require a positive bounded row count.',
    );
  }
  // Deliberately a small accepted shape, not a SQL parser or schema sandbox.
  // Only unquoted ASCII identifiers and named scalar binds are supported: no
  // literals, expressions, comments, qualified tables, or conflict/return clauses.
  // Multiple VALUES tuples are allowed; SQLite validates their column counts.
  const identifier = r'[A-Za-z_][A-Za-z0-9_]*';
  const parameter = '[:@\$]$identifier';
  const tuple =
      r'\(\s*'
      '$parameter(?:\\s*,\\s*$parameter)*'
      r'\s*\)';
  final match = RegExp(
    r'^\s*INSERT\s+INTO\s+'
    '($identifier)'
    r'\s*\(\s*'
    '$identifier(?:\\s*,\\s*$identifier)*'
    r'\s*\)\s*VALUES\s*'
    '$tuple(?:\\s*,\\s*$tuple)*'
    r'\s*;?\s*$',
    caseSensitive: false,
  ).firstMatch(operation.sql);
  if (_statementClass(operation.sql) != 'INSERT' || match == null) {
    throw ArgumentError(
      'Initial state requires INSERT INTO table (columns) VALUES (named binds).',
    );
  }
  final table = match.group(1)!.toLowerCase();
  if (table.startsWith('adele_product_') ||
      table.startsWith('adele_execution_') ||
      table == 'adele_presentation_preferences' ||
      table == 'adele_schema_versions' ||
      table.startsWith('sqlite_')) {
    throw ArgumentError('Initial inserts cannot target core or SQLite tables.');
  }
}

// checkNoTail prepares trailing SQL, and preparing some PRAGMAs changes state.
// Reject embedded separators without parsing literals/comments; values use binds.
String? _statementClass(String sql) {
  var body = sql.trimRight();
  if (body.endsWith(';')) body = body.substring(0, body.length - 1);
  if (body.contains(';')) return null;
  return RegExp(r'^\s*([A-Za-z]+)\b').firstMatch(body)?.group(1)?.toUpperCase();
}

String _text(Row row, String column) {
  final value = row[column];
  if (value is! String) throw FormatException('Invalid persisted $column.');
  return value;
}

/// App-internal schema coordination. Callbacks and connections never reach plugins.
/// Each list entry upgrades its owner's schema by one version, starting at one.
final class MigrationCoordinator {
  MigrationCoordinator(this._database);

  final Database _database;

  void migrate({
    required String ownerId,
    required List<void Function(Database)> migrations,
  }) {
    _transaction(_database, () {
      _database.execute('''
        CREATE TABLE IF NOT EXISTS adele_schema_versions (
          owner_id TEXT PRIMARY KEY,
          version INTEGER NOT NULL
        )
      ''');
      final ResultSet rows = _database.select(
        'SELECT version FROM adele_schema_versions WHERE owner_id = ?',
        <Object?>[ownerId],
      );
      final Object? storedVersion = rows.isEmpty ? 0 : rows.single['version'];
      if (storedVersion is! int || storedVersion < 0) {
        throw FormatException('Invalid schema version for $ownerId.');
      }
      if (storedVersion > migrations.length) {
        throw StateError(
          'The $ownerId schema is newer than this host supports.',
        );
      }
      for (
        int version = storedVersion;
        version < migrations.length;
        version++
      ) {
        migrations[version](_database);
        _database.execute(
          'INSERT INTO adele_schema_versions (owner_id, version) VALUES (?, ?) '
          'ON CONFLICT (owner_id) DO UPDATE SET version = excluded.version',
          <Object?>[ownerId, version + 1],
        );
      }
    });
  }
}

T _transaction<T>(Database database, T Function() operation) {
  database.execute('BEGIN IMMEDIATE');
  try {
    final T result = operation();
    database.execute('COMMIT');
    return result;
  } catch (_) {
    if (!database.autocommit) database.execute('ROLLBACK');
    rethrow;
  }
}

void _validateSourceUri(Uri source) {
  if (source.scheme != 'file' ||
      source.authority.isNotEmpty ||
      source.hasQuery ||
      source.hasFragment ||
      !source.path.startsWith('/') ||
      source.path.startsWith('//') ||
      source.pathSegments.any(
        (String segment) => segment.contains(RegExp(r'[\x00-\x1f\x7f\\/]')),
      )) {
    throw ArgumentError.value(
      source,
      'sourceLocation',
      'A Project backing requires an absolute local file directory URI.',
    );
  }
}

Directory _sourceDirectory(Uri source) {
  _validateSourceUri(source);
  if (!Platform.isWindows && RegExp(r'^/[a-zA-Z]:').hasMatch(source.path)) {
    throw ArgumentError.value(
      source,
      'sourceLocation',
      'Not a local host path.',
    );
  }
  final Directory directory = Directory.fromUri(source);
  if (!directory.isAbsolute) {
    throw ArgumentError.value(
      source,
      'sourceLocation',
      'Not an absolute path.',
    );
  }
  if (!directory.existsSync()) {
    throw FileSystemException(
      'Project source directory does not exist.',
      directory.path,
    );
  }
  return directory;
}

String _backingPath(String root, String relativePath) {
  final List<String> segments = relativePath.split('/');
  if (segments.any(
    (String segment) =>
        segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.endsWith('.') ||
        segment.endsWith(' ') ||
        segment.contains(RegExp(r'[\\:%?#<>"|*\x00-\x1f\x7f]')) ||
        RegExp(
          r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)',
          caseSensitive: false,
        ).hasMatch(segment),
  )) {
    throw ArgumentError.value(
      relativePath,
      'databaseRelativePath',
      'Expected a confined relative forward-slash file path, not a URI.',
    );
  }

  // Resolve the source once, then reject links in every backing component and
  // SQLite sidecar. This is preflight confinement, not hostile filesystem-race safety.
  String parent = root;
  for (final String segment in segments.take(segments.length - 1)) {
    final Directory directory = Directory.fromUri(
      Directory(parent).uri.resolveUri(Uri(pathSegments: <String>[segment])),
    );
    _requireEntity(directory.path, FileSystemEntityType.directory);
    if (!directory.existsSync()) directory.createSync();
    _requireEntity(directory.path, FileSystemEntityType.directory);
    parent = directory.path;
    if (directory.resolveSymbolicLinksSync() != parent) {
      throw FileSystemException(
        'Project backing parent resolves through a link.',
        parent,
      );
    }
  }
  final String path = File.fromUri(
    Directory(
      parent,
    ).uri.resolveUri(Uri(pathSegments: <String>[segments.last])),
  ).path;
  for (final String suffix in <String>['', '-journal', '-wal', '-shm']) {
    _requireEntity('$path$suffix', FileSystemEntityType.file);
  }
  return path;
}

void _requireEntity(String path, FileSystemEntityType expected) {
  final FileSystemEntityType type = FileSystemEntity.typeSync(
    path,
    followLinks: false,
  );
  if (type != FileSystemEntityType.notFound && type != expected) {
    throw FileSystemException(
      'Project backing rejects links and non-$expected entries.',
      path,
    );
  }
}
