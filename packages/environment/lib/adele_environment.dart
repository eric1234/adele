/// Common ADELE Environment provider capability and contract.
library;

import 'dart:async' as async;
import 'dart:convert' as convert;

import 'package:adele_capabilities/adele_capabilities.dart' as capabilities;
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_product/adele_product.dart' as product;
import 'package:adele_project_storage/adele_project_storage.dart' as storage;

part 'adele_environment.g.dart';

/// Failure code for a create-new operation whose target already exists.
const String environmentFileAlreadyExistsCode = 'file_already_exists';

const String environmentExternalFileReadUnavailableCode =
    'external_file_read_unavailable';
const int environmentExternalFileByteLimit = 1024 * 1024;

const String environmentPathInspectionUnavailableCode =
    'path_inspection_unavailable';
const String environmentPathComponentExcludedCode = 'path_component_excluded';

/// Transport bounds, independent of discovery and native filesystem limits.
const int environmentPathInspectionLimit = 128;
const int environmentInspectionPathByteLimit = 8192;
const int environmentExcludedComponentByteLimit = 255;

const String environmentDirectoryNamesUnavailableCode =
    'directory_names_unavailable';
const String environmentDirectoryTooLargeCode = 'directory_too_large';
const int environmentDirectoryNamesBatchLimit = 256;
const int environmentDirectoryNamesBatchByteLimit = 64 * 1024;
const int environmentDirectoryNamesLimit = 4096;
const int environmentDirectoryNamesByteLimit = 128 * 1024;

/// Failure code for a rejected stale conditional text-file mutation.
const String environmentRevisionConflictCode = 'revision_conflict';

const String environmentTerminalUnavailableCode = 'terminal_unavailable';

/// Failure code when the selected Environment has no usable search support.
const String environmentSearchUnavailableCode = 'search_unavailable';

/// The provider supports baseline search but not the requested extension.
const String environmentScopedFileDiscoveryUnavailableCode =
    'scoped_file_discovery_unavailable';
const String environmentExternalContentSearchUnavailableCode =
    'external_content_search_unavailable';

const String environmentSearchProfileChangedCode = 'search_profile_changed';
const int environmentFileDiscoveryLimit = 100;
const int environmentDiscoveryPathByteLimit = 4096;
const int environmentContentSearchLimit = 100;
const int environmentSearchContextLimit = 5;
const int environmentSearchSnippetLimit = 500;

/// Shared UTF-16 display budget, independent of the requested hit limit.
const int environmentSearchSnippetBudget =
    environmentContentSearchLimit * environmentSearchSnippetLimit;

/// Failure code when the selected Environment has no usable shell support.
const String environmentShellUnavailableCode = 'shell_unavailable';

/// Failure code when execution no longer matches the expected shell selection.
const String environmentShellProfileChangedCode = 'shell_profile_changed';

const String environmentBufferedProcessUnavailableCode =
    'buffered_process_unavailable';

/// The provider or platform does not support trusted program observation.
const String environmentSystemProgramObservationUnavailableCode =
    'system_program_observation_unavailable';

const String environmentSystemProgramExecutionUnavailableCode =
    'system_program_execution_unavailable';

/// Execution is supported, but not the explicit directory selection.
const String environmentSystemProgramWorkingDirectoryUnavailableCode =
    'system_program_working_directory_unavailable';

/// Observation is supported, but no eligible installation was found.
const String environmentSystemProgramUnavailableCode =
    'system_program_unavailable';

/// Whole-operation byte bounds, before base64 encoding.
const int environmentBufferedProcessStdinLimit = 1024 * 1024;
const int environmentBufferedProcessStdoutLimit = 2 * 1024 * 1024;
const int environmentBufferedProcessStderrLimit = 256 * 1024;
const int environmentSystemProgramPipeLimit = 8192;

/// Per item, before base64 encoding. Not a whole-stream limit.
const int environmentSystemProgramChunkLimit = 32 * 1024;

/// Per-message bounds, independent of provider buffering and emulator scrollback.
const int environmentTerminalTextLimit = 8192;

/// Foreground output message bound in UTF-16 code units, not a transcript limit.
const int environmentProcessTextLimit = 16 * 1024;

/// Maximum foreground execution timeout, independent of buffered processes.
const int environmentForegroundProcessTimeoutLimitSeconds = 1800;

/// Establishment-only relational initialization bounds.
const int environmentInitialInsertLimit = 32;
const int environmentInitialExpectedRowsLimit = 1000;
const int environmentInitialParameterLimit = 64;

/// SQL and schema bounds in UTF-16 code units.
const int environmentInitialSqlLimit = 16 * 1024;
const int environmentInitialSchemaLimit = 64 * 1024;

/// Whole-plan JSON bound in UTF-8 bytes, including field names and escaping.
const int environmentInitialStateByteLimit = 256 * 1024;

final capabilities.CapabilityKey environmentProviderCapability =
    capabilities.CapabilityKey(
      id: capabilities.CapabilityId('dev.adele.environment.provider'),
      majorVersion: 1,
    );

enum EnvironmentDirectoryEntryKind { file, directory, other }

enum EnvironmentProcessEventKind { output, completed }

enum EnvironmentProcessOutputStream { stdout, stderr }

enum EnvironmentProcessTermination { exited, timedOut }

enum EnvironmentTerminalEventKind { opened, output, completed }

enum EnvironmentTerminalTermination { exited, closed }

enum EnvironmentTerminalLaunchKind { explicitProgram, defaultShell }

@AdeleValue('environment.terminalDimensions')
final class EnvironmentTerminalDimensions {
  EnvironmentTerminalDimensions({required this.columns, required this.rows}) {
    if (columns < 1 || columns > 1000 || rows < 1 || rows > 2000) {
      throw const FormatException(
        'Terminal dimensions must be 1..1000 columns and 1..2000 rows.',
      );
    }
  }

  final int columns;
  final int rows;
}

@AdeleValue('environment.terminalRequest')
final class EnvironmentTerminalRequest {
  EnvironmentTerminalRequest({
    required this.launchKind,
    required this.program,
    required List<String> arguments,
    required this.relativeWorkingDirectory,
    required this.dimensions,
  }) : arguments = List<String>.unmodifiable(arguments) {
    switch (launchKind) {
      case EnvironmentTerminalLaunchKind.explicitProgram:
        if (program == null || program!.isEmpty) {
          throw const FormatException('Terminal program must not be empty.');
        }
        _requireProcessText('Terminal program', program!);
      case EnvironmentTerminalLaunchKind.defaultShell:
        if (program != null ||
            this.arguments.isNotEmpty ||
            relativeWorkingDirectory.isNotEmpty) {
          throw const FormatException(
            'Default shell requires null program, empty arguments, and root cwd.',
          );
        }
    }
    for (final argument in this.arguments) {
      _requireProcessText('Terminal argument', argument);
    }
    _requireProcessText('Terminal working directory', relativeWorkingDirectory);
  }

  final EnvironmentTerminalLaunchKind launchKind;

  /// Non-empty for explicitProgram; null for provider-resolved defaultShell.
  final String? program;
  final List<String> arguments;

  /// Empty means the Environment root; defaultShell requires that root.
  final String relativeWorkingDirectory;
  final EnvironmentTerminalDimensions dimensions;
}

@AdeleValue('environment.terminalOpened')
final class EnvironmentTerminalOpened {
  EnvironmentTerminalOpened({required this.handle, required this.dimensions}) {
    if (handle.isEmpty || handle.length > 256) {
      throw const FormatException(
        'Terminal handle must contain 1..256 characters.',
      );
    }
    _requireProcessText('Terminal handle', handle);
  }

  /// Opaque provider-generation-local identity, never an OS process ID.
  final String handle;
  final EnvironmentTerminalDimensions dimensions;
}

@AdeleValue('environment.terminalCompleted')
final class EnvironmentTerminalCompleted {
  EnvironmentTerminalCompleted({
    required this.termination,
    required this.exitCode,
  }) {
    if (termination == EnvironmentTerminalTermination.exited &&
        exitCode == null) {
      throw const FormatException(
        'Normal terminal exit requires an exit status.',
      );
    }
  }

  final EnvironmentTerminalTermination termination;
  final int? exitCode;
}

@AdeleValue('environment.terminalEvent')
final class EnvironmentTerminalEvent {
  EnvironmentTerminalEvent({
    required this.kind,
    required this.opened,
    required this.output,
    required this.completed,
  }) {
    if ((kind == EnvironmentTerminalEventKind.opened) != (opened != null) ||
        (kind == EnvironmentTerminalEventKind.output) != (output != null) ||
        (kind == EnvironmentTerminalEventKind.completed) !=
            (completed != null)) {
      throw const FormatException(
        'Terminal event requires exactly its kind payload.',
      );
    }
    if (output case final text?) validateEnvironmentTerminalText(text);
  }

  final EnvironmentTerminalEventKind kind;
  final EnvironmentTerminalOpened? opened;
  final String? output;
  final EnvironmentTerminalCompleted? completed;
}

/// Input and output preserve control characters, including NUL and carriage return.
void validateEnvironmentTerminalText(String text) {
  if (text.isEmpty || text.length > environmentTerminalTextLimit) {
    throw const FormatException(
      'Terminal text must contain 1..8192 code units.',
    );
  }
  _requireWellFormedUnicode('Terminal text', text);
}

/// Closed transport snapshot used to reify one local product relationship graph.
@AdeleValue('environment.context')
final class EnvironmentTransportContext {
  EnvironmentTransportContext({
    required this.projectId,
    required this.projectSourceLocation,
    required this.taskId,
    required this.taskTitle,
    required this.environmentId,
    required this.environmentRole,
    required this.providerId,
    required this.providerStateInitialized,
    required Map<String, Object?> providerState,
  }) : providerState = adeleSnapshotJsonMap(providerState) {
    if (!providerStateInitialized && providerState.isNotEmpty) {
      throw const FormatException(
        'Uninitialized provider state must have an empty payload.',
      );
    }
  }

  final String projectId;
  final Uri projectSourceLocation;
  final String taskId;
  final String taskTitle;
  final String environmentId;
  final String environmentRole;
  final String providerId;
  final bool providerStateInitialized;
  final Map<String, Object?> providerState;
}

final class EnvironmentProviderResult {
  EnvironmentProviderResult({
    required Map<String, Object?> providerState,
    this.initialState,
  }) : providerState = adeleSnapshotJsonMap(providerState);

  final Map<String, Object?> providerState;

  /// Required relational initialization for establishment, never restoration.
  final EnvironmentInitialState? initialState;
}

/// Strict wire projection; native providers may omit [initialState].
@AdeleValue('environment.providerResult')
final class EnvironmentProviderTransportResult {
  EnvironmentProviderTransportResult({
    required Map<String, Object?> providerState,
    required this.initialState,
  }) : providerState = adeleSnapshotJsonMap(providerState);

  final Map<String, Object?> providerState;
  final EnvironmentInitialState? initialState;
}

/// Owner-free data to commit with a newly established Task and Environment.
/// The host validates SQL and supplies storage ownership and transaction scope.
@AdeleValue('environment.initialState')
final class EnvironmentInitialState {
  EnvironmentInitialState({
    required this.schema,
    required List<EnvironmentInitialInsert> inserts,
  }) : inserts = List<EnvironmentInitialInsert>.unmodifiable(inserts) {
    if (this.inserts.isEmpty ||
        this.inserts.length > environmentInitialInsertLimit) {
      throw const FormatException(
        'Environment initial state requires 1..32 inserts.',
      );
    }
    if (schema case final script?) {
      if (script.trim().isEmpty ||
          script.length > environmentInitialSchemaLimit) {
        throw const FormatException(
          'Environment initial schema requires 1..65536 UTF-16 code units.',
        );
      }
    }
    final encoded = convert.jsonEncode(<String, Object?>{
      'schema': schema,
      'inserts': [
        for (final insert in this.inserts)
          <String, Object?>{
            'sql': insert.sql,
            'parameters': insert.parameters,
            'expectedRows': insert.expectedRows,
          },
      ],
    });
    if (convert.utf8.encode(encoded).length >
        environmentInitialStateByteLimit) {
      throw const FormatException(
        'Encoded Environment initial state must not exceed 262144 UTF-8 bytes.',
      );
    }
  }

  /// One current v1 CREATE TABLE script, or null for an already prepared schema.
  final String? schema;
  final List<EnvironmentInitialInsert> inserts;
}

/// One required insert; scalar values use the shared relational storage subset.
@AdeleValue('environment.initialInsert')
final class EnvironmentInitialInsert {
  EnvironmentInitialInsert({
    required this.sql,
    required Map<String, Object?> parameters,
    required this.expectedRows,
  }) : parameters = adeleSnapshotJsonMap(parameters) {
    if (sql.trim().isEmpty || sql.length > environmentInitialSqlLimit) {
      throw const FormatException(
        'Environment initial SQL requires 1..16384 UTF-16 code units.',
      );
    }
    if (expectedRows < 1 ||
        expectedRows > environmentInitialExpectedRowsLimit) {
      throw const FormatException(
        'Environment initial inserts require 1..1000 expected rows.',
      );
    }
    if (this.parameters.length > environmentInitialParameterLimit) {
      throw const FormatException(
        'Environment initial inserts accept at most 64 parameters.',
      );
    }
    for (final name in this.parameters.keys) {
      if (!_initialParameterName.hasMatch(name)) {
        throw const FormatException(
          'Initial parameter names require a SQLite prefix and ASCII identifier.',
        );
      }
    }
    storage.validateRelationalParameters(this.parameters.values);
  }

  final String sql;
  final Map<String, Object?> parameters;
  final int expectedRows;

  storage.RelationalStatement toRelationalStatement() =>
      storage.RelationalStatement(
        sql: sql,
        parameters: parameters,
        expectedRows: expectedRows,
      );
}

final RegExp _initialParameterName = RegExp(r'^[:@$][A-Za-z_][A-Za-z0-9_]*$');

/// A lexical starting point in the selected Environment, not a permission or
/// a statement about where the file physically resides.
enum EnvironmentFileOrigin { workspace, filesystemRoot, home }

// Classify the input, not the normalized components: ./~/x is in the workspace.
(EnvironmentFileOrigin, String) _parseFilePath(String input) {
  final (origin, rest) = switch (input) {
    _ when input.startsWith('/') => (
      EnvironmentFileOrigin.filesystemRoot,
      input.substring(1),
    ),
    _ when input.startsWith('~/') => (
      EnvironmentFileOrigin.home,
      input.substring(2),
    ),
    _ => (EnvironmentFileOrigin.workspace, input),
  };
  final path = rest
      .split('/')
      .where((part) => part.isNotEmpty && part != '.')
      .join('/');
  return (origin, path);
}

String _renderFilePath(EnvironmentFileOrigin origin, String path) =>
    switch (origin) {
      EnvironmentFileOrigin.workspace =>
        path.startsWith('~/') ? './$path' : path,
      EnvironmentFileOrigin.filesystemRoot => '/$path',
      EnvironmentFileOrigin.home => '~/$path',
    };

void _requireCanonicalFilePath(String path) {
  _requireProcessText('File path', path);
  if (path
      .split('/')
      .any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw const FormatException('Expected a canonical path to a file.');
  }
}

@AdeleValue('environment.fileAddress')
final class EnvironmentFileAddress {
  EnvironmentFileAddress({required this.origin, required this.path}) {
    _requireCanonicalFilePath(path);
  }

  final EnvironmentFileOrigin origin;

  /// Canonical slash-separated components below [origin]. Never reparse this
  /// field alone: its first component can be a literal `~`.
  final String path;

  static EnvironmentFileAddress parse(String input) {
    final (origin, path) = _parseFilePath(input);
    return EnvironmentFileAddress(origin: origin, path: path);
  }

  String render() => _renderFilePath(origin, path);

  void _requireExternal() {
    if (origin == EnvironmentFileOrigin.workspace) {
      throw const FormatException('Workspace files require readFile.');
    }
  }
}

void _requireInspectionPath(String path) {
  if (path.isEmpty) return;
  if (path.length > environmentInspectionPathByteLimit ||
      convert.utf8.encode(path).length > environmentInspectionPathByteLimit) {
    throw const FormatException('Inspection path exceeds the byte limit.');
  }
  _requireCanonicalFilePath(path);
}

void _requireInspectionBatch(int count, Iterable<String> paths) {
  if (count < 1 ||
      count > environmentPathInspectionLimit ||
      paths.toSet().length != count) {
    throw const FormatException('Expected 1..128 distinct inspection paths.');
  }
}

void _requireExcludedComponent(String? component) {
  if (component == null) return;
  if (component.contains('/') ||
      convert.utf8.encode(component).length >
          environmentExcludedComponentByteLimit) {
    throw const FormatException('Expected one bounded path component.');
  }
  _requireCanonicalFilePath(component);
}

@AdeleValue('environment.pathInspectionRequest')
final class EnvironmentPathInspectionRequest {
  EnvironmentPathInspectionRequest({
    required this.origin,
    required List<String> paths,
    required this.excludedComponent,
  }) : paths = List<String>.unmodifiable(paths) {
    _requireInspectionBatch(this.paths.length, this.paths);
    for (final path in this.paths) {
      _requireInspectionPath(path);
    }
    _requireExcludedComponent(excludedComponent);
  }

  final EnvironmentFileOrigin origin;

  /// Ordered literal paths relative to [origin]. Empty names the origin itself.
  final List<String> paths;

  /// If non-null, reject a whole component equal after lowercasing, before
  /// lookup. Include the provider's HOME components only for the home origin,
  /// never private workspace ancestors. No default exclusion or pattern syntax.
  final String? excludedComponent;

  EnvironmentPathInspectionResult validateResult(
    EnvironmentPathInspectionResult result,
  ) {
    if (origin != result.origin || paths.length != result.entries.length) {
      throw const AdeleProtocolException('Path inspection batch mismatch.');
    }
    for (final (index, path) in paths.indexed) {
      if (result.entries[index].path != path) {
        throw const AdeleProtocolException('Path inspection echo mismatch.');
      }
    }
    return result;
  }
}

@AdeleValue('environment.pathInspectionEntry')
final class EnvironmentPathInspectionEntry {
  EnvironmentPathInspectionEntry({
    required this.path,
    required this.kind,
    required this.observationId,
  }) {
    _requireInspectionPath(path);
    _requireProfileId('Path observation', observationId);
  }

  final String path;

  /// Direct inspection reports only regular files as `file`, special entries
  /// as `other`. An alias in any component fails the batch.
  final EnvironmentDirectoryEntryKind kind;

  /// Compare unchanged evidence for this path on the same live binding.
  /// Not authority, a content revision, a pin or an atomic snapshot.
  final String observationId;
}

@AdeleValue('environment.pathInspectionResult')
final class EnvironmentPathInspectionResult {
  EnvironmentPathInspectionResult({
    required this.origin,
    required List<EnvironmentPathInspectionEntry> entries,
  }) : entries = List<EnvironmentPathInspectionEntry>.unmodifiable(entries) {
    _requireInspectionBatch(
      this.entries.length,
      this.entries.map((entry) => entry.path),
    );
  }

  final EnvironmentFileOrigin origin;
  final List<EnvironmentPathInspectionEntry> entries;
}

/// One directory at the stated origin. Never follow aliases or infer a parent.
@AdeleValue('environment.directDirectory')
final class EnvironmentDirectDirectory {
  EnvironmentDirectDirectory({
    required this.origin,
    required this.path,
    required this.excludedComponent,
  }) {
    _requireInspectionPath(path);
    _requireExcludedComponent(excludedComponent);
  }

  final EnvironmentFileOrigin origin;

  /// Literal directory relative to [origin], or empty for the origin itself.
  final String path;

  /// As for [EnvironmentPathInspectionRequest.excludedComponent], before
  /// directory lookup. Never a filter on the names returned.
  final String? excludedComponent;

  Stream<EnvironmentDirectoryNamesBatch> _validateNames(
    Stream<EnvironmentDirectoryNamesBatch> source,
  ) {
    final seen = <String>{};
    var bytes = 0;
    var completed = false;
    return source.transform(
      async.StreamTransformer.fromHandlers(
        handleData: (batch, sink) {
          bytes += batch._nameBytes();
          if (completed ||
              batch.origin != origin ||
              batch.path != path ||
              batch.offset != seen.length ||
              seen.length + batch.names.length >
                  environmentDirectoryNamesLimit ||
              bytes > environmentDirectoryNamesByteLimit ||
              !batch.names.every(seen.add)) {
            sink.addError(
              const AdeleProtocolException('Invalid directory names stream.'),
            );
            sink.close();
            return;
          }
          completed = batch.names.isEmpty;
          sink.add(batch);
        },
        handleError: (error, stack, sink) {
          sink.addError(error, stack);
          sink.close();
        },
        handleDone: (sink) {
          if (!completed) {
            sink.addError(
              const AdeleProtocolException(
                'Incomplete directory names stream.',
              ),
            );
          }
          sink.close();
        },
      ),
    );
  }
}

@AdeleValue('environment.directoryNamesBatch')
final class EnvironmentDirectoryNamesBatch {
  EnvironmentDirectoryNamesBatch({
    required this.origin,
    required this.path,
    required this.offset,
    required List<String> names,
  }) : names = List<String>.unmodifiable(names) {
    _requireInspectionPath(path);
    if (offset < 0 ||
        offset > environmentDirectoryNamesLimit ||
        this.names.length > environmentDirectoryNamesBatchLimit) {
      throw const FormatException('Invalid directory names batch.');
    }
    for (final name in this.names) {
      if (name.length > environmentDirectoryNamesBatchByteLimit ||
          name.contains('/')) {
        throw const FormatException('Expected a bounded basename.');
      }
      _requireCanonicalFilePath(name);
    }
    if (_nameBytes() > environmentDirectoryNamesBatchByteLimit) {
      throw const FormatException(
        'Directory names batch exceeds the byte limit.',
      );
    }
  }

  final EnvironmentFileOrigin origin;
  final String path;

  /// Number of names in preceding batches, not a byte position or cursor.
  final int offset;

  /// Literal basenames in enumeration order. Empty only for the final marker.
  final List<String> names;

  int _nameBytes() =>
      names.fold(0, (n, name) => n + convert.utf8.encode(name).length);
}

/// A literal search target, not a pattern or a host filesystem mapping.
/// Unlike [EnvironmentFileAddress], an empty [path] names the origin itself.
@AdeleValue('environment.searchScope')
final class EnvironmentSearchScope {
  EnvironmentSearchScope({required this.origin, required this.path}) {
    if (path.isNotEmpty) validateEnvironmentDiscoveryPath(path);
  }

  final EnvironmentFileOrigin origin;

  /// Canonical components only. The byte limit excludes rendering prefixes.
  final String path;

  /// An omitted caller scope means workspace root. Both fields are required
  /// on the wire, even for a root.
  static EnvironmentSearchScope parse([String input = '']) {
    final (origin, path) = _parseFilePath(input);
    return EnvironmentSearchScope(origin: origin, path: path);
  }

  String render() => _renderFilePath(origin, path);

  /// Use the origin-relative result path as-is, including the scope prefix.
  /// A leading `~` here is a literal filename, never an origin selector.
  EnvironmentFileAddress fileAddress(String filePath) {
    validateEnvironmentDiscoveryPath(filePath);
    if (filePath != path && !_isDescendant(filePath)) {
      throw const FormatException('File outside search scope.');
    }
    return EnvironmentFileAddress(origin: origin, path: filePath);
  }

  bool _isDescendant(String filePath) =>
      path.isEmpty || filePath.startsWith('$path/');

  void _requireExternal() {
    if (origin == EnvironmentFileOrigin.workspace) {
      throw const FormatException('Workspace scopes require searchContent.');
    }
  }

  void _validateEcho(EnvironmentSearchScope echo) {
    if (origin != echo.origin || path != echo.path) {
      throw const AdeleProtocolException('Search scope mismatch.');
    }
  }
}

@AdeleValue('environment.externalFileReadRequest')
final class EnvironmentExternalFileReadRequest {
  EnvironmentExternalFileReadRequest({required this.address}) {
    address._requireExternal();
  }

  final EnvironmentFileAddress address;

  EnvironmentExternalTextFile validateResult(
    EnvironmentExternalTextFile result,
  ) {
    if (address.origin != result.address.origin ||
        address.path != result.address.path) {
      throw const AdeleProtocolException('External file address mismatch.');
    }
    return result;
  }
}

/// Exact whole-file UTF-8 text (including any leading BOM). The address is
/// the request, not a resolved native path; the revision is provider-opaque.
@AdeleValue('environment.externalTextFile')
final class EnvironmentExternalTextFile {
  EnvironmentExternalTextFile({
    required this.address,
    required this.text,
    required this.sizeBytes,
    required this.revision,
  }) {
    address._requireExternal();
    if (sizeBytes < text.length ||
        sizeBytes > environmentExternalFileByteLimit ||
        convert.utf8.encode(text).length != sizeBytes) {
      throw const FormatException('Invalid external file byte count.');
    }
    _requireWellFormedUnicode('File text', text);
    if (revision.isEmpty) {
      throw const FormatException('File revision must not be empty.');
    }
    _requireWellFormedUnicode('File revision', revision);
  }

  final EnvironmentFileAddress address;
  final String text;
  final int sizeBytes;
  final String revision;
}

/// A file addressed relative to the Environment workspace only.
@AdeleValue('environment.textFile')
final class EnvironmentTextFile {
  const EnvironmentTextFile({
    required this.relativePath,
    required this.text,
    required this.sizeBytes,
    required this.revision,
  });

  final String relativePath;
  final String text;
  final int sizeBytes;

  /// Provider-produced opaque identity for this observed file state.
  final String revision;
}

@AdeleValue('environment.textFileReplacement')
final class EnvironmentTextFileReplacement {
  const EnvironmentTextFileReplacement({required this.revision});

  /// Provider-produced opaque identity for the replacement file state.
  final String revision;
}

@AdeleValue('environment.textFileCreation')
final class EnvironmentTextFileCreation {
  EnvironmentTextFileCreation({required this.revision}) {
    if (revision.isEmpty) {
      throw const FormatException('Created file revision must not be empty.');
    }
  }

  /// Provider-produced opaque identity for the newly created file state.
  final String revision;
}

@AdeleValue('environment.foregroundProcessRequest')
final class EnvironmentForegroundProcessRequest {
  EnvironmentForegroundProcessRequest({
    required this.program,
    required List<String> arguments,
    required this.relativeWorkingDirectory,
    required this.timeoutSeconds,
  }) : arguments = List<String>.unmodifiable(arguments) {
    if (program.isEmpty) {
      throw const FormatException('Process program must not be empty.');
    }
    _requireProcessText('Process program', program);
    for (final String argument in this.arguments) {
      _requireProcessText('Process argument', argument);
    }
    _requireProcessText(
      'Process relative working directory',
      relativeWorkingDirectory,
    );
    if (timeoutSeconds < 1 ||
        timeoutSeconds > environmentForegroundProcessTimeoutLimitSeconds) {
      throw const FormatException(
        'Process timeout must be between 1 and '
        '$environmentForegroundProcessTimeoutLimitSeconds seconds.',
      );
    }
  }

  /// Executable name or path passed directly to the provider process API.
  final String program;

  /// Ordered arguments passed verbatim without implicit shell interpretation.
  final List<String> arguments;

  /// Environment-relative directory, or empty for the Environment root.
  final String relativeWorkingDirectory;

  final int timeoutSeconds;
}

/// Observed search implementation, not an executable selector or authority.
@AdeleValue('environment.searchProfile')
final class EnvironmentSearchProfile {
  EnvironmentSearchProfile({
    required this.profileId,
    required this.engine,
    required this.version,
  }) {
    _requireProfileId('Search', profileId);
    if (engine.length > 64 || !_profileToken.hasMatch(engine)) {
      throw const FormatException(
        'Search engine must be a 1..64 character lower-case ASCII token.',
      );
    }
    if (version.length > 64 || !_searchVersion.hasMatch(version)) {
      throw const FormatException(
        'Search version must be a 1..64 character ASCII version token.',
      );
    }
  }

  /// Opaque identity scoped to this Environment and provider generation.
  final String profileId;

  /// Open implementation name, not a registry key.
  final String engine;

  /// Provider-observed version, not necessarily semantic versioning.
  final String version;
}

void _requireSearchLimit(int limit, int maximum) {
  if (limit < 1 || limit > maximum) {
    throw FormatException('Expected a search limit of 1..$maximum.');
  }
}

/// A case-sensitive POSIX pathname glob, never a traversal root. The generated
/// service carries all fields explicitly, including resolved defaults.
final class EnvironmentFileDiscoveryRequest {
  EnvironmentFileDiscoveryRequest({
    required this.expectedProfileId,
    required this.pattern,
    this.includeIgnored = false,
    this.limit = environmentFileDiscoveryLimit,
  }) {
    _validate(expectedProfileId, pattern, limit);
  }

  static void _validate(String expectedProfileId, String pattern, int limit) {
    _requireProfileId('Search', expectedProfileId);
    _requireSearchLimit(limit, environmentFileDiscoveryLimit);
    if (pattern.isEmpty ||
        pattern.length > 512 ||
        pattern.startsWith('/') ||
        pattern.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:[/\\]').hasMatch(pattern) ||
        pattern.split('/').contains('..')) {
      throw const FormatException(
        'Expected a relative pattern of 1..512 code units.',
      );
    }
    _requireProcessText('File discovery pattern', pattern);
  }

  final String expectedProfileId;
  final String pattern;
  final bool includeIgnored;
  final int limit;

  EnvironmentFileDiscoveryResult validateResult(
    EnvironmentFileDiscoveryResult result,
  ) {
    if (result.limit != limit) {
      throw const AdeleProtocolException('File discovery limit mismatch.');
    }
    return result;
  }
}

enum EnvironmentFileDiscoveryCoverage { complete, matchLimit }

/// Only an observed additional match permits [EnvironmentFileDiscoveryCoverage.matchLimit].
/// All other coverage failures fail the call rather than returning partial paths.
@AdeleValue('environment.fileDiscoveryResult')
final class EnvironmentFileDiscoveryResult {
  EnvironmentFileDiscoveryResult({
    required List<String> paths,
    required this.coverage,
    required this.limit,
  }) : paths = List<String>.unmodifiable(paths) {
    _requireSearchLimit(limit, environmentFileDiscoveryLimit);
    if (this.paths.length > limit ||
        (coverage == EnvironmentFileDiscoveryCoverage.matchLimit &&
            this.paths.length != limit)) {
      throw const FormatException('Inconsistent file discovery limit.');
    }
    String? previous;
    for (final path in this.paths) {
      validateEnvironmentDiscoveryPath(path);
      if (previous != null && previous.compareTo(path) >= 0) {
        throw const FormatException('Expected distinct, sorted file paths.');
      }
      previous = path;
    }
  }

  final List<String> paths;
  final EnvironmentFileDiscoveryCoverage coverage;
  final int limit;
}

extension EnvironmentFileDiscoveryStatus on EnvironmentFileDiscoveryResult {
  bool get truncated => coverage == EnvironmentFileDiscoveryCoverage.matchLimit;
  bool get complete => coverage == EnvironmentFileDiscoveryCoverage.complete;
}

/// Evaluate [pattern] against paths relative to the literal directory [scope],
/// using the same case-sensitive POSIX glob as [EnvironmentFileDiscoveryRequest].
@AdeleValue('environment.scopedFileDiscoveryRequest')
final class EnvironmentScopedFileDiscoveryRequest {
  EnvironmentScopedFileDiscoveryRequest({
    required this.expectedProfileId,
    required this.scope,
    required this.pattern,
    required this.includeIgnored,
    required this.limit,
  }) {
    EnvironmentFileDiscoveryRequest._validate(
      expectedProfileId,
      pattern,
      limit,
    );
  }

  final String expectedProfileId;
  final EnvironmentSearchScope scope;
  final String pattern;
  final bool includeIgnored;
  final int limit;

  EnvironmentScopedFileDiscoveryResult validateResult(
    EnvironmentScopedFileDiscoveryResult result,
  ) {
    scope._validateEcho(result.scope);
    if (result.files.limit != limit) {
      throw const AdeleProtocolException('File discovery limit mismatch.');
    }
    return result;
  }
}

/// Unlike the glob input, returned paths are relative to the scope's origin.
@AdeleValue('environment.scopedFileDiscoveryResult')
final class EnvironmentScopedFileDiscoveryResult {
  EnvironmentScopedFileDiscoveryResult({
    required this.scope,
    required this.files,
  }) {
    if (!files.paths.every(scope._isDescendant)) {
      throw const FormatException('Expected files below the scoped directory.');
    }
  }

  final EnvironmentSearchScope scope;
  final EnvironmentFileDiscoveryResult files;
}

void validateEnvironmentDiscoveryPath(String path) {
  if (path.length > environmentDiscoveryPathByteLimit ||
      convert.utf8.encode(path).length > environmentDiscoveryPathByteLimit ||
      path
          .split('/')
          .any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw const FormatException(
      'Expected a bounded canonical relative file path.',
    );
  }
  _requireProcessText('Discovered file path', path);
}

/// Case-sensitive, line-oriented regular expression over eligible files.
/// Syntax belongs to the described engine; preserve the pattern verbatim.
final class EnvironmentContentSearchRequest {
  EnvironmentContentSearchRequest({
    required this.expectedProfileId,
    required this.pattern,
    String relativePath = '',
    this.includeIgnored = false,
    this.limit = environmentContentSearchLimit,
    this.context = 0,
  }) : relativePath = _scope(relativePath) {
    _validate(expectedProfileId, pattern, limit, context);
  }

  static void _validate(
    String expectedProfileId,
    String pattern,
    int limit,
    int context,
  ) {
    _requireProfileId('Search', expectedProfileId);
    _requireSearchLimit(limit, environmentContentSearchLimit);
    _requireContext(context);
    if (pattern.isEmpty ||
        pattern.length > 512 ||
        pattern.contains('\r') ||
        pattern.contains('\n')) {
      throw const FormatException('Expected one line of 1..512 code units.');
    }
    _requireProcessText('Content search pattern', pattern);
  }

  final String expectedProfileId;
  final String pattern;

  /// Literal existing file or directory, not an inclusion override. Empty or
  /// dot means the root. Only '/' separates components; never trim filenames.
  final String relativePath;
  final bool includeIgnored;
  final int limit;

  /// Maximum nonmatching lines on each side of a retained match.
  final int context;

  EnvironmentContentSearchResult validateResult(
    EnvironmentContentSearchResult result,
  ) {
    result._validateBounds(limit, context);
    if (!result._withinScope(relativePath)) {
      throw const AdeleProtocolException('Content search scope mismatch.');
    }
    return result;
  }

  static String _scope(String path) {
    if (path.startsWith('/') ||
        path.length > environmentDiscoveryPathByteLimit ||
        convert.utf8.encode(path).length > environmentDiscoveryPathByteLimit) {
      throw const FormatException(
        'Expected a bounded Environment-relative path.',
      );
    }
    _requireProcessText('Content search path', path);
    final parts = path.split('/');
    if (parts.contains('..')) {
      throw const FormatException(
        'Content search paths cannot traverse parents.',
      );
    }
    return parts.where((part) => part.isNotEmpty && part != '.').join('/');
  }
}

void _requireContext(int context) {
  if (context < 0 || context > environmentSearchContextLimit) {
    throw const FormatException(
      'Expected a search context of 0..$environmentSearchContextLimit.',
    );
  }
}

void _requireContentLine(int lineNumber, String snippet) {
  if (lineNumber < 1 ||
      snippet.length > environmentSearchSnippetLimit ||
      snippet.contains('\n') ||
      snippet.contains('\r')) {
    throw const FormatException(
      'Expected a one-based line and bounded snippet.',
    );
  }
  _requireProcessText('Content search snippet', snippet);
}

@AdeleValue('environment.contentMatch')
final class EnvironmentContentMatch {
  EnvironmentContentMatch({
    required this.path,
    required this.lineNumber,
    required this.snippet,
  }) {
    validateEnvironmentDiscoveryPath(path);
    _requireContentLine(lineNumber, snippet);
  }

  final String path;
  final int lineNumber;

  /// Display context around the first match, possibly clipped or lossy.
  /// Read the file for exact source before editing.
  final String snippet;
}

/// A nonmatching row borrows its path from a nearby hit in the sorted result.
@AdeleValue('environment.contentContextLine')
final class EnvironmentContentContextLine {
  EnvironmentContentContextLine({
    required this.matchIndex,
    required this.lineNumber,
    required this.snippet,
  }) {
    if (matchIndex < 0 || matchIndex >= environmentContentSearchLimit) {
      throw const FormatException('Invalid content match index.');
    }
    _requireContentLine(lineNumber, snippet);
  }

  /// Zero-based index into [EnvironmentContentSearchResult.matches].
  final int matchIndex;
  final int lineNumber;
  final String snippet;
}

enum EnvironmentContentSearchCoverage { complete, matchLimit }

/// One entry per matching line. Only observing an additional line permits
/// [EnvironmentContentSearchCoverage.matchLimit].
@AdeleValue('environment.contentSearchResult')
final class EnvironmentContentSearchResult {
  EnvironmentContentSearchResult({
    required List<EnvironmentContentMatch> matches,
    required this.coverage,
    required this.limit,
    required this.context,
    required List<EnvironmentContentContextLine> contextLines,
    required this.contextIncomplete,
  }) : matches = List.unmodifiable(matches),
       contextLines = List.unmodifiable(contextLines) {
    _requireSearchLimit(limit, environmentContentSearchLimit);
    _requireContext(context);
    if (this.matches.length > limit ||
        (coverage == EnvironmentContentSearchCoverage.matchLimit &&
            this.matches.length != limit)) {
      throw const FormatException('Inconsistent content search limit.');
    }
    EnvironmentContentMatch? previous;
    for (final match in this.matches) {
      if (previous != null &&
          (previous.path.compareTo(match.path) > 0 ||
              (previous.path == match.path &&
                  previous.lineNumber >= match.lineNumber))) {
        throw const FormatException(
          'Expected distinct, sorted matching lines.',
        );
      }
      previous = match;
    }
    _validateContext();
  }

  final List<EnvironmentContentMatch> matches;
  final EnvironmentContentSearchCoverage coverage;
  final int limit;
  final int context;
  final List<EnvironmentContentContextLine> contextLines;

  /// Only the snippet budget or stopping at an extra hit can cut a window short.
  final bool contextIncomplete;

  void _validateBounds(int expectedLimit, int expectedContext) {
    if (limit != expectedLimit || context != expectedContext) {
      throw const AdeleProtocolException('Content search bounds mismatch.');
    }
  }

  bool _withinScope(String path) {
    if (path.isEmpty || matches.isEmpty) return true;
    final exact = matches.first.path == path;
    return matches.every(
      (m) => exact ? m.path == path : m.path.startsWith('$path/'),
    );
  }

  void _validateContext() {
    final maximum = matches.length * 2 * context;
    if (contextLines.length > maximum || (contextIncomplete && maximum == 0)) {
      throw const FormatException('Inconsistent context count.');
    }
    if (context == 0) return;

    var remaining = environmentSearchSnippetBudget;
    final locations = <(String, int)>{};
    final lastKnown = <String, int>{};
    for (final match in matches) {
      locations.add((match.path, match.lineNumber));
      lastKnown[match.path] = match.lineNumber;
      remaining -= match.snippet.length;
    }
    String? previousPath;
    var previousNumber = 0;
    for (final row in contextLines) {
      if (row.matchIndex >= matches.length) {
        throw const FormatException('Missing context reference.');
      }
      final hit = matches[row.matchIndex];
      final path = hit.path;
      final number = row.lineNumber;
      if ((number - hit.lineNumber).abs() > context ||
          !locations.add((path, number)) ||
          (previousPath != null &&
              (previousPath.compareTo(path) > 0 ||
                  (previousPath == path && previousNumber >= number)))) {
        throw const FormatException(
          'Expected distinct, sorted nearby context lines.',
        );
      }
      previousPath = path;
      previousNumber = number;
      if (number > lastKnown[path]!) lastKnown[path] = number;
      remaining -= row.snippet.length;
    }
    if (remaining < 0) {
      throw const FormatException('Content search snippet budget exceeded.');
    }
    if (!contextIncomplete) {
      for (final hit in matches) {
        // A returned row proves all earlier lines in this file exist. Bound
        // the offset before adding it, even at the maximum line number.
        final knownAfter = lastKnown[hit.path]! - hit.lineNumber;
        for (var delta = -context; delta <= context; delta++) {
          if (delta > knownAfter) break;
          final number = hit.lineNumber + delta;
          if (number > 0 && !locations.contains((hit.path, number))) {
            throw const FormatException('Missing line in complete context.');
          }
        }
      }
      return;
    }

    // File ends are unknown. There must at least be a possible omitted row:
    // either one that could exceed the remaining budget, or a private extra
    // hit beyond the final retained row of a file.
    final budgetTight = remaining < environmentSearchSnippetLimit;
    String? nextPath;
    for (final hit in matches.reversed) {
      final canStop = truncated && nextPath != hit.path;
      nextPath = hit.path;
      for (var delta = -context; delta <= context; delta++) {
        final number = hit.lineNumber + delta;
        if (number > 0 &&
            (budgetTight || (canStop && delta > 0)) &&
            !locations.contains((hit.path, number))) {
          return;
        }
      }
    }
    throw const FormatException('Inconsistent incomplete context.');
  }
}

extension EnvironmentContentSearchStatus on EnvironmentContentSearchResult {
  bool get truncated => coverage == EnvironmentContentSearchCoverage.matchLimit;
  bool get complete => coverage == EnvironmentContentSearchCoverage.complete;
}

/// Same single-line regex as [EnvironmentContentSearchRequest], restricted
/// to one existing home or filesystem-root file or directory.
@AdeleValue('environment.externalContentSearchRequest')
final class EnvironmentExternalContentSearchRequest {
  EnvironmentExternalContentSearchRequest({
    required this.expectedProfileId,
    required this.scope,
    required this.pattern,
    required this.includeIgnored,
    required this.limit,
    required this.context,
  }) {
    scope._requireExternal();
    EnvironmentContentSearchRequest._validate(
      expectedProfileId,
      pattern,
      limit,
      context,
    );
  }

  final String expectedProfileId;
  final EnvironmentSearchScope scope;
  final String pattern;
  final bool includeIgnored;
  final int limit;
  final int context;

  EnvironmentExternalContentSearchResult validateResult(
    EnvironmentExternalContentSearchResult result,
  ) {
    scope._validateEcho(result.scope);
    result.content._validateBounds(limit, context);
    return result;
  }
}

/// Origin-relative matches name either the file itself or descendants of
/// the directory, never both. An empty result implies neither file type.
@AdeleValue('environment.externalContentSearchResult')
final class EnvironmentExternalContentSearchResult {
  EnvironmentExternalContentSearchResult({
    required this.scope,
    required this.content,
  }) {
    scope._requireExternal();
    if (!content._withinScope(scope.path)) {
      throw const FormatException('Inconsistent content search scope.');
    }
  }

  final EnvironmentSearchScope scope;
  final EnvironmentContentSearchResult content;
}

/// Execution information scoped to one Environment and provider generation.
/// This is neither a credential nor invocation authority or durable session state.
@AdeleValue('environment.shellProfile')
final class EnvironmentShellProfile {
  EnvironmentShellProfile({
    required this.profileId,
    required this.interpreter,
    required this.dialect,
  }) {
    _requireProfileId('Shell', profileId);
    if (interpreter.isEmpty || interpreter.length > 4096) {
      throw const FormatException(
        'Shell interpreter must contain 1..4096 UTF-16 code units.',
      );
    }
    _requireWellFormedUnicode('Shell interpreter', interpreter);
    for (final codeUnit in interpreter.codeUnits) {
      if (codeUnit < 0x20 || (codeUnit >= 0x7f && codeUnit <= 0x9f)) {
        throw const FormatException(
          'Shell interpreter must not contain control characters.',
        );
      }
    }
    if (dialect.length > 64 || !_profileToken.hasMatch(dialect)) {
      throw const FormatException(
        'Shell dialect must be a 1..64 character lower-case ASCII token.',
      );
    }
  }

  /// Opaque selection identity, meaningful only within its Environment/generation.
  final String profileId;

  /// Provider-selected interpreter information, not a caller-supplied executable.
  final String interpreter;

  /// Open provider-described syntax token, not a closed enum or universal registry.
  final String dialect;
}

/// One bounded command interpreted by the expected provider-selected shell.
@AdeleValue('environment.shellCommandRequest')
final class EnvironmentShellCommandRequest {
  EnvironmentShellCommandRequest({
    required this.command,
    required this.expectedProfileId,
    required this.relativeWorkingDirectory,
    required this.timeoutSeconds,
  }) {
    if (command.isEmpty || command.length > 65536 || command.trim().isEmpty) {
      throw const FormatException(
        'Shell command requires 1..65536 UTF-16 code units and non-whitespace text.',
      );
    }
    _requireProcessText('Shell command', command);
    _requireProfileId('Shell', expectedProfileId);
    _requireProcessText(
      'Shell relative working directory',
      relativeWorkingDirectory,
    );
    if (timeoutSeconds < 1 ||
        timeoutSeconds > environmentForegroundProcessTimeoutLimitSeconds) {
      throw const FormatException(
        'Shell timeout must be between 1 and '
        '$environmentForegroundProcessTimeoutLimitSeconds seconds.',
      );
    }
  }

  /// Raw text preserved verbatim, without trimming, splitting, or normalization.
  final String command;

  /// The selection to compare at execution, not a credential or authority token.
  final String expectedProfileId;

  /// Environment-relative directory, or empty for root; confinement is provider-owned.
  final String relativeWorkingDirectory;

  final int timeoutSeconds;
}

final RegExp _profileId = RegExp(r'^[A-Za-z0-9._:-]+$');
final RegExp _profileToken = RegExp(r'^[a-z][a-z0-9_.-]*$');
final RegExp _searchVersion = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.+-]*$');

void _requireProfileId(String kind, String value) {
  if (value.length > 256 || !_profileId.hasMatch(value)) {
    throw FormatException(
      '$kind profile ID must be a 1..256 character ASCII token.',
    );
  }
}

void _requireBoundedProcessText(
  String program,
  List<String> arguments, {
  String relativeWorkingDirectory = '',
}) {
  if (program.isEmpty) {
    throw const FormatException('Process program must not be empty.');
  }
  if (arguments.length > 256) {
    throw const FormatException('Process accepts at most 256 arguments.');
  }
  int metadataLength = program.length + relativeWorkingDirectory.length;
  for (final argument in arguments) {
    metadataLength += argument.length;
  }
  if (metadataLength > 64 * 1024) {
    throw const FormatException(
      'Process metadata must not exceed 65536 UTF-16 code units.',
    );
  }
  _requireProcessText('Process program', program);
  for (final argument in arguments) {
    _requireProcessText('Process argument', argument);
  }
  _requireProcessText(
    'Process relative working directory',
    relativeWorkingDirectory,
  );
}

/// Finite binary process input, with no implicit shell interpretation.
@AdeleValue('environment.bufferedProcessRequest')
final class EnvironmentBufferedProcessRequest {
  EnvironmentBufferedProcessRequest({
    required this.program,
    required List<String> arguments,
    required this.relativeWorkingDirectory,
    required this.timeoutSeconds,
    required this.stdinBase64,
  }) : arguments = List<String>.unmodifiable(arguments) {
    _requireBoundedProcessText(
      program,
      this.arguments,
      relativeWorkingDirectory: relativeWorkingDirectory,
    );
    if (timeoutSeconds < 1 || timeoutSeconds > 600) {
      throw const FormatException(
        'Process timeout must be between 1 and 600 seconds.',
      );
    }
    _validateEnvironmentProcessBase64(
      stdinBase64,
      maximumBytes: environmentBufferedProcessStdinLimit,
    );
  }

  /// Executable name or path passed directly to the provider process API.
  final String program;

  /// Immutable verbatim arguments, at most 256. Combined program/argv/cwd text
  /// contains at most 65536 UTF-16 code units, without NUL or malformed Unicode.
  final List<String> arguments;

  /// Environment-relative directory, or empty for the Environment root.
  final String relativeWorkingDirectory;

  final int timeoutSeconds;

  /// Canonical standard padded base64; empty means no input before stdin closes.
  final String stdinBase64;
}

/// Complete byte-preserving output after process exit and successful pipe drain.
/// Nonzero exit codes are data; timeout, overflow, and I/O failures are failures,
/// never successful partial results.
@AdeleValue('environment.bufferedProcessResult')
final class EnvironmentBufferedProcessResult {
  EnvironmentBufferedProcessResult({
    required this.exitCode,
    required this.stdoutBase64,
    required this.stderrBase64,
  }) {
    _validateEnvironmentProcessBase64(
      stdoutBase64,
      maximumBytes: environmentBufferedProcessStdoutLimit,
    );
    _validateEnvironmentProcessBase64(
      stderrBase64,
      maximumBytes: environmentBufferedProcessStderrLimit,
    );
  }

  final int exitCode;
  final String stdoutBase64;
  final String stderrBase64;
}

/// One system basename and literal argv. No shell or caller-selected context.
@AdeleValue('environment.systemProgramRequest')
final class EnvironmentSystemProgramRequest {
  EnvironmentSystemProgramRequest({
    required this.program,
    required List<String> arguments,
  }) : arguments = List<String>.unmodifiable(arguments) {
    _requireBoundedProcessText(program, this.arguments);
    if (program == '.' ||
        program == '..' ||
        program.contains(RegExp(r'[/\\]|^[A-Za-z]:'))) {
      throw const FormatException('A system program basename is required.');
    }
  }

  final String program;
  final List<String> arguments;
}

@AdeleValue('environment.systemProgramObservation')
final class EnvironmentSystemProgramObservation {
  EnvironmentSystemProgramObservation({
    required this.observationId,
    required this.result,
  }) {
    _requireProfileId('System program observation', observationId);
    for (final pipe in [result.stdoutBase64, result.stderrBase64]) {
      _validateEnvironmentProcessBase64(
        pipe,
        maximumBytes: environmentSystemProgramPipeLimit,
      );
    }
  }

  /// Compare a fresh observation on the same live binding. Not a launch handle,
  /// an executable pin, or permission to execute.
  final String observationId;
  final EnvironmentBufferedProcessResult result;
}

/// Repeat [probe] for comparison. Only the payload uses [arguments] and
/// [workingDirectory].
@AdeleValue('environment.systemProgramExecutionRequest')
final class EnvironmentSystemProgramExecutionRequest {
  EnvironmentSystemProgramExecutionRequest({
    required this.probe,
    required this.expectedObservationId,
    required List<String> arguments,
    required this.workingDirectory,
  }) : arguments = List<String>.unmodifiable(arguments) {
    _requireProfileId('System program observation', expectedObservationId);
    if (this.arguments.length > 4096) {
      throw const FormatException('Too many system program arguments.');
    }
    var remaining = 128 * 1024 - this.arguments.length; // Include terminators.
    for (final argument in this.arguments) {
      if (argument.length > remaining) {
        throw const FormatException('Oversized system program arguments.');
      }
      _requireProcessText('System program argument', argument);
      remaining -= convert.utf8.encode(argument).length;
      if (remaining < 0) {
        throw const FormatException('Oversized system program arguments.');
      }
    }
  }

  final EnvironmentSystemProgramRequest probe;
  final String expectedObservationId;
  final List<String> arguments;

  /// Null selects the canonical workspace root. Reject unsupported selections
  /// with [environmentSystemProgramWorkingDirectoryUnavailableCode], never retry.
  final EnvironmentDirectDirectory? workingDirectory;
}

enum EnvironmentSystemProgramStop { accepted, duplicate, inactive }

/// OS acceptance of each attempt, not evidence of what caused the exit.
@AdeleValue('environment.systemProgramStopEvidence')
final class EnvironmentSystemProgramStopEvidence {
  const EnvironmentSystemProgramStopEvidence({
    required this.initialAccepted,
    required this.escalationAccepted,
  });

  final bool initialAccepted;

  /// Null if escalation was not attempted.
  final bool? escalationAccepted;
}

enum EnvironmentSystemProgramEventKind { opened, bytes, completed }

@AdeleValue('environment.systemProgramEvent')
final class EnvironmentSystemProgramEvent {
  EnvironmentSystemProgramEvent({
    required this.kind,
    required this.handle,
    required this.stream,
    required this.bytesBase64,
    required this.exitCode,
    required this.stop,
  }) {
    final bytes = kind == EnvironmentSystemProgramEventKind.bytes;
    if ((kind == EnvironmentSystemProgramEventKind.opened) !=
            (handle != null) ||
        bytes != (stream != null) ||
        bytes != (bytesBase64 != null) ||
        (kind == EnvironmentSystemProgramEventKind.completed) !=
            (exitCode != null) ||
        (exitCode == null && stop != null)) {
      throw const FormatException('Invalid system program event payload.');
    }
    if (handle case final token?) {
      _requireProfileId('System program handle', token);
    }
    if (bytesBase64 case final encoded?) {
      if (encoded.isEmpty) throw const FormatException('Empty program output.');
      _validateEnvironmentProcessBase64(
        encoded,
        maximumBytes: environmentSystemProgramChunkLimit,
      );
    }
  }

  final EnvironmentSystemProgramEventKind kind;
  final String? handle;
  final EnvironmentProcessOutputStream? stream;
  final String? bytesBase64;
  final int? exitCode;

  /// Present only on completion after an accepted stop request.
  final EnvironmentSystemProgramStopEvidence? stop;
}

/// Validate control input before lookup, without disclosing the handle.
void validateEnvironmentSystemProgramHandle(String handle) {
  try {
    _requireProfileId('System program handle', handle);
  } on FormatException {
    throw const EnvironmentFailure(
      code: 'invalid_system_program_handle',
      message: 'Invalid system program handle.',
      details: {},
    );
  }
}

/// Encodes bytes without text conversion or byte-value normalization.
String encodeEnvironmentProcessBytes(
  List<int> bytes, {
  required int maximumBytes,
}) {
  if (maximumBytes < 0) {
    throw ArgumentError.value(
      maximumBytes,
      'maximumBytes',
      'Must not be negative.',
    );
  }
  if (bytes.length > maximumBytes) {
    throw const FormatException('Process bytes exceed the byte limit.');
  }
  for (final byte in bytes) {
    if (byte < 0 || byte > 255) {
      throw const FormatException('Process bytes must be between 0 and 255.');
    }
  }
  return convert.base64.encode(bytes);
}

/// Validates canonical base64 and its byte bound before allocating decoded bytes.
List<int> decodeEnvironmentProcessBytes(
  String encoded, {
  required int maximumBytes,
}) {
  _validateEnvironmentProcessBase64(encoded, maximumBytes: maximumBytes);
  return convert.base64.decode(encoded);
}

void _validateEnvironmentProcessBase64(
  String encoded, {
  required int maximumBytes,
}) {
  if (maximumBytes < 0) {
    throw ArgumentError.value(
      maximumBytes,
      'maximumBytes',
      'Must not be negative.',
    );
  }
  final length = encoded.length;
  final maximumQuartets = maximumBytes ~/ 3 + (maximumBytes % 3 == 0 ? 0 : 1);
  if (length % 4 != 0 || length ~/ 4 > maximumQuartets) {
    throw const FormatException(
      'Process base64 length is invalid or exceeds the byte limit.',
    );
  }
  if (length == 0) return;
  final padding = encoded.codeUnitAt(length - 1) == 61
      ? (encoded.codeUnitAt(length - 2) == 61 ? 2 : 1)
      : 0;
  if ((length ~/ 4) * 3 - padding > maximumBytes) {
    throw const FormatException('Process base64 exceeds the byte limit.');
  }
  int lastValue = 0;
  for (int index = 0; index < length - padding; index++) {
    final code = encoded.codeUnitAt(index);
    lastValue = switch (code) {
      >= 65 && <= 90 => code - 65,
      >= 97 && <= 122 => code - 97 + 26,
      >= 48 && <= 57 => code - 48 + 52,
      43 => 62,
      47 => 63,
      _ => throw const FormatException(
        'Process base64 requires the standard alphabet and trailing padding.',
      ),
    };
  }
  // Unused bits in the last sextet must be zero; permissive decoders accept aliases.
  if ((padding == 2 && (lastValue & 15) != 0) ||
      (padding == 1 && (lastValue & 3) != 0)) {
    throw const FormatException('Process base64 has nonzero padding bits.');
  }
}

@AdeleValue('environment.processOutput')
final class EnvironmentProcessOutput {
  EnvironmentProcessOutput({required this.stream, required this.text}) {
    if (text.isEmpty || text.length > environmentProcessTextLimit) {
      throw const FormatException(
        'Process output must contain 1..16384 UTF-16 code units.',
      );
    }
    _requireWellFormedUnicode('Process output', text);
  }

  final EnvironmentProcessOutputStream stream;
  final String text;
}

@AdeleValue('environment.processCompleted')
final class EnvironmentProcessCompleted {
  EnvironmentProcessCompleted({
    required this.termination,
    required this.exitCode,
    required this.stdoutTruncated,
    required this.stderrTruncated,
  }) {
    if ((termination == EnvironmentProcessTermination.exited) !=
        (exitCode != null)) {
      throw const FormatException(
        'Exited processes require an exit code and timed-out processes do not.',
      );
    }
  }

  final EnvironmentProcessTermination termination;
  final int? exitCode;
  final bool stdoutTruncated;
  final bool stderrTruncated;
}

@AdeleValue('environment.processEvent')
final class EnvironmentProcessEvent {
  EnvironmentProcessEvent({
    required this.kind,
    required this.output,
    required this.completed,
  }) {
    if ((kind == EnvironmentProcessEventKind.output) != (output != null) ||
        (kind == EnvironmentProcessEventKind.completed) !=
            (completed != null)) {
      throw const FormatException(
        'Process event kind must match exactly one event payload.',
      );
    }
  }

  final EnvironmentProcessEventKind kind;
  final EnvironmentProcessOutput? output;
  final EnvironmentProcessCompleted? completed;
}

/// Identity and liveness shared by views over one Session-selected Environment.
abstract interface class AuthorizedEnvironmentAuthority {
  product.SessionId get sessionId;
  product.EnvironmentId get environmentId;

  void validateBinding();
}

/// Compatibility base for filesystem views over one authorized Environment.
abstract interface class AuthorizedEnvironmentFileSystem
    implements AuthorizedEnvironmentAuthority {}

/// Read operations over one authorized Environment filesystem.
abstract interface class AuthorizedEnvironmentFileReadFacet
    implements AuthorizedEnvironmentFileSystem {
  Future<EnvironmentTextFile> readFile(String relativePath);

  Future<EnvironmentDirectoryListing> readDirectory(String relativePath);
}

/// Mutation operations over the same authorized Environment filesystem.
abstract interface class AuthorizedEnvironmentFileMutationFacet
    implements AuthorizedEnvironmentFileSystem {
  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  );

  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  );

  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  );
}

/// Foreground process operations over the same authorized Environment.
abstract interface class AuthorizedEnvironmentProcessFacet
    implements AuthorizedEnvironmentAuthority {
  /// Observes retirement of this exact provider registration, not a replacement.
  /// Returns an idempotent detach callback; stale bindings reject subscription.
  void Function() onRetire(void Function() observer);

  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  );
}

/// Current search support on the captured Environment, without execution.
abstract interface class AuthorizedEnvironmentSearchDescriptionFacet
    implements AuthorizedEnvironmentAuthority {
  /// Only [environmentSearchUnavailableCode] denotes absent support.
  Future<EnvironmentSearchProfile> describeSearch();
}

/// Bounded workspace source reads, not external search or command access. The provider
/// checks the expected profile in each request. Each single-subscription stream
/// starts on listen and publishes one result only after clean provider EOF.
abstract interface class AuthorizedEnvironmentSearchFacet
    implements AuthorizedEnvironmentAuthority {
  /// Observes retirement of this exact provider registration, not a replacement.
  /// Returns an idempotent detach callback; stale bindings reject subscription.
  void Function() onRetire(void Function() observer);

  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentFileDiscoveryRequest request,
  );

  /// This parameterized route requires zero context. Only a single search
  /// can authorize surrounding lines as part of its fixed query.
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentContentSearchRequest request,
  );
}

/// Shell selection discovery without shell execution authority.
abstract interface class AuthorizedEnvironmentShellDescriptionFacet
    implements AuthorizedEnvironmentAuthority {
  Future<EnvironmentShellProfile> describeShell();
}

/// Bounded shell execution over the same authorized Environment.
abstract interface class AuthorizedEnvironmentShellFacet
    implements AuthorizedEnvironmentAuthority {
  /// Observes retirement of this exact provider registration, not a replacement.
  /// Returns an idempotent detach callback; stale bindings reject subscription.
  void Function() onRetire(void Function() observer);

  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  );
}

sealed class AuthorizedEnvironmentBindingException implements Exception {
  const AuthorizedEnvironmentBindingException(this.message, {this.cause});

  final String message;
  final Object? cause;
}

final class AuthorizedEnvironmentBindingStale
    extends AuthorizedEnvironmentBindingException {
  const AuthorizedEnvironmentBindingStale(super.message, {super.cause});
}

final class AuthorizedEnvironmentBindingUnavailable
    extends AuthorizedEnvironmentBindingException {
  const AuthorizedEnvironmentBindingUnavailable(super.message, {super.cause});
}

@AdeleValue('environment.directoryEntry')
final class EnvironmentDirectoryEntry {
  const EnvironmentDirectoryEntry({
    required this.name,
    required this.relativePath,
    required this.kind,
  });

  final String name;
  final String relativePath;
  final EnvironmentDirectoryEntryKind kind;
}

@AdeleValue('environment.directoryListing')
final class EnvironmentDirectoryListing {
  EnvironmentDirectoryListing({
    required this.relativePath,
    required List<EnvironmentDirectoryEntry> entries,
  }) : entries = List<EnvironmentDirectoryEntry>.unmodifiable(entries);

  final String relativePath;
  final List<EnvironmentDirectoryEntry> entries;
}

@AdeleService('environment')
abstract interface class EnvironmentProviderService {
  @AdeleMethod('establish')
  Future<EnvironmentProviderTransportResult> establish(
    EnvironmentTransportContext context,
  );

  @AdeleMethod('restore')
  Future<EnvironmentProviderTransportResult> restore(
    EnvironmentTransportContext context,
  );

  @AdeleMethod('readFile')
  Future<EnvironmentTextFile> readFile(
    String environmentId,
    String relativePath,
  );

  @AdeleMethod('readExternalFile')
  Future<EnvironmentExternalTextFile> readExternalFile(
    String environmentId,
    EnvironmentExternalFileReadRequest request,
  );

  @AdeleMethod('inspectPaths')
  Future<EnvironmentPathInspectionResult> inspectPaths(
    String environmentId,
    EnvironmentPathInspectionRequest request,
  );

  @AdeleMethod('streamDirectoryNames')
  Stream<EnvironmentDirectoryNamesBatch> streamDirectoryNames(
    String environmentId,
    EnvironmentDirectDirectory request,
  );

  /// Creates a text file only when no filesystem entity occupies its path.
  ///
  /// An existing target fails with [environmentFileAlreadyExistsCode].
  @AdeleMethod('createTextFile')
  Future<EnvironmentTextFileCreation> createTextFile(
    String environmentId,
    String relativePath,
    String text,
  );

  /// Replaces an existing text file only when its opaque revision matches.
  ///
  /// A detected mismatch fails with [environmentRevisionConflictCode].
  @AdeleMethod('replaceExistingTextFile')
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  );

  /// Deletes an existing text file only when its opaque revision matches.
  ///
  /// A detected mismatch fails with [environmentRevisionConflictCode].
  @AdeleMethod('deleteExistingTextFile')
  Future<void> deleteExistingTextFile(
    String environmentId,
    String relativePath,
    String expectedRevision,
  );

  @AdeleMethod('readDirectory')
  Future<EnvironmentDirectoryListing> readDirectory(
    String environmentId,
    String relativePath,
  );

  @AdeleMethod('runForegroundProcess')
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    String environmentId,
    EnvironmentForegroundProcessRequest request,
  );

  @AdeleMethod('runBufferedProcess')
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    String environmentId,
    EnvironmentBufferedProcessRequest request,
  );

  @AdeleMethod('observeSystemProgram')
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    String environmentId,
    EnvironmentSystemProgramRequest request,
  );

  @AdeleMethod('streamSystemProgram')
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    String environmentId,
    EnvironmentSystemProgramExecutionRequest request,
  );

  @AdeleMethod('stopSystemProgram')
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    String environmentId,
    String handle,
  );

  @AdeleMethod('describeSearch')
  Future<EnvironmentSearchProfile> describeSearch(String environmentId);

  @AdeleMethod('discoverFiles')
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    String environmentId,
    String expectedProfileId,
    String pattern,
    bool includeIgnored,
    int limit,
  );

  @AdeleMethod('searchContent')
  Stream<EnvironmentContentSearchResult> searchContent(
    String environmentId,
    String expectedProfileId,
    String pattern,
    String relativePath,
    bool includeIgnored,
    int limit,
    int context,
  );

  @AdeleMethod('discoverScopedFiles')
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    String environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  );

  @AdeleMethod('searchExternalContent')
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    String environmentId,
    EnvironmentExternalContentSearchRequest request,
  );

  @AdeleMethod('describeShell')
  Future<EnvironmentShellProfile> describeShell(String environmentId);

  @AdeleMethod('runShellCommand')
  Stream<EnvironmentProcessEvent> runShellCommand(
    String environmentId,
    EnvironmentShellCommandRequest request,
  );

  @AdeleMethod('openTerminal')
  Stream<EnvironmentTerminalEvent> openTerminal(
    String environmentId,
    EnvironmentTerminalRequest request,
  );

  @AdeleMethod('writeTerminal')
  Future<void> writeTerminal(String environmentId, String handle, String text);

  @AdeleMethod('resizeTerminal')
  Future<void> resizeTerminal(
    String environmentId,
    String handle,
    EnvironmentTerminalDimensions dimensions,
  );

  @AdeleMethod('closeTerminal')
  Future<void> closeTerminal(String environmentId, String handle);
}

@AdeleValue('environment.authorizedIdentity')
final class AuthorizedEnvironmentIdentity {
  AuthorizedEnvironmentIdentity({
    required this.sessionId,
    required this.environmentId,
  }) {
    product.SessionId(sessionId);
    product.EnvironmentId(environmentId);
  }

  final String sessionId;
  final String environmentId;
}

/// Read access over authority already bound by the host invocation context.
@AdeleService('authorizedEnvironmentRead')
abstract interface class AuthorizedEnvironmentReadService {
  @AdeleMethod('authority')
  Future<AuthorizedEnvironmentIdentity> authority();

  @AdeleMethod('readFile')
  Future<EnvironmentTextFile> readFile(String relativePath);

  @AdeleMethod('readDirectory')
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath);
}

/// One attempt at the external file already authorized for this execution.
@AdeleService('authorizedEnvironmentExternalFileRead')
abstract interface class AuthorizedEnvironmentExternalFileReadService {
  @AdeleMethod('readExternalFile')
  Future<EnvironmentExternalTextFile> readExternalFile();
}

/// One discovery attempt. Paths are relative to the authorized scope's origin.
@AdeleService('authorizedEnvironmentSingleFileDiscovery')
abstract interface class AuthorizedEnvironmentSingleFileDiscoveryService {
  @AdeleMethod('discoverAuthorizedFiles')
  Stream<EnvironmentFileDiscoveryResult> discoverAuthorizedFiles();
}

/// One content search attempt. The invocation already fixes the entire query.
@AdeleService('authorizedEnvironmentSingleContentSearch')
abstract interface class AuthorizedEnvironmentSingleContentSearchService {
  @AdeleMethod('searchAuthorizedContent')
  Stream<EnvironmentContentSearchResult> searchAuthorizedContent();
}

/// Workspace-only searches on the invocation's captured Environment. The expected
/// profile is a precondition, not a selector or a grant of process authority.
@AdeleService('authorizedEnvironmentSearch')
abstract interface class AuthorizedEnvironmentSearchService {
  @AdeleMethod('discoverFiles')
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    String expectedProfileId,
    String pattern,
    bool includeIgnored,
    int limit,
  );

  @AdeleMethod('searchContent')
  Stream<EnvironmentContentSearchResult> searchContent(
    String expectedProfileId,
    String pattern,
    String relativePath,
    bool includeIgnored,
    int limit,
  );
}

/// Mutation access over authority already bound by the host invocation context.
/// No method selects authority from transported product identities.
@AdeleService('authorizedEnvironmentMutation')
abstract interface class AuthorizedEnvironmentMutationService {
  @AdeleMethod('createTextFile')
  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  );

  @AdeleMethod('replaceExistingTextFile')
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  );

  @AdeleMethod('deleteExistingTextFile')
  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  );
}

/// Foreground process access over authority already bound by the host invocation.
/// Neither product identities nor provider selectors cross this service.
@AdeleService('authorizedEnvironmentProcess')
abstract interface class AuthorizedEnvironmentProcessService {
  @AdeleMethod('runForegroundProcess')
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  );
}

/// One bounded workspace metadata attempt. No content or directory listing.
@AdeleService('authorizedEnvironmentPathInspection')
abstract interface class AuthorizedEnvironmentPathInspectionService {
  @AdeleMethod('inspectPaths')
  Future<EnvironmentPathInspectionResult> inspectPaths(
    EnvironmentPathInspectionRequest request,
  );
}

/// One probe and at most one matching workspace-root launch. Observation
/// executes a program; this is separate from ordinary command authority.
@AdeleService('authorizedEnvironmentSystemProgram')
abstract interface class AuthorizedEnvironmentSystemProgramService {
  @AdeleMethod('observeSystemProgram')
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    EnvironmentSystemProgramRequest request,
  );

  @AdeleMethod('streamSystemProgram')
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    EnvironmentSystemProgramExecutionRequest request,
  );

  @AdeleMethod('stopSystemProgram')
  Future<EnvironmentSystemProgramStop> stopSystemProgram(String handle);
}

/// Shell execution over authority already bound by the host invocation context.
/// No discovery, product identities, or provider selectors cross this service.
@AdeleService('authorizedEnvironmentShell')
abstract interface class AuthorizedEnvironmentShellService {
  @AdeleMethod('runShellCommand')
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  );
}

/// Finite byte-preserving process access over one host-bound Environment.
/// Separate from read and foreground process authority; no selector or host cwd.
@AdeleService('authorizedEnvironmentBufferedProcess')
abstract interface class AuthorizedEnvironmentBufferedProcessService {
  /// Returns the exact captured Session/Environment identity while this grant is
  /// live. Takes no selectors, grants no reads, and fails after revocation.
  @AdeleMethod('capturedIdentity')
  Future<AuthorizedEnvironmentIdentity> capturedIdentity();

  @AdeleMethod('runBufferedProcess')
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    EnvironmentBufferedProcessRequest request,
  );
}

@AdeleFailure('environment.failure')
final class EnvironmentFailure implements Exception {
  const EnvironmentFailure({
    required this.code,
    required this.message,
    required this.details,
  });

  final String code;
  final String message;
  final Map<String, Object?> details;

  @override
  String toString() => 'EnvironmentFailure($code): $message';
}

/// Component-local relationship view over canonical product values.
final class LocalEnvironment {
  LocalEnvironment({
    required product.Project project,
    required product.Task task,
    required this.value,
  }) : task = LocalTask._(project: project, value: task) {
    if (task.projectId != project.id) {
      throw ArgumentError('Task does not belong to the supplied Project.');
    }
    if (value.taskId != task.id) {
      throw ArgumentError('Environment does not belong to the supplied Task.');
    }
  }

  final product.Environment value;
  final LocalTask task;

  product.EnvironmentId get id => value.id;
  product.EnvironmentRole get role => value.role;
  capabilities.ProviderId get providerId => value.providerId;
  Map<String, Object?>? get providerState => value.providerState;
}

final class LocalTask {
  const LocalTask._({required this.project, required this.value});

  final product.Project project;
  final product.Task value;

  product.TaskId get id => value.id;
  String get title => value.title;
}

/// One coherent Environment lifecycle, filesystem, and process provider surface.
abstract interface class EnvironmentProvider {
  capabilities.ProviderId get providerId;

  Future<EnvironmentProviderResult> establish(LocalEnvironment environment);

  Future<EnvironmentProviderResult> restore(LocalEnvironment environment);

  /// Workspace-relative only. A leading `~/` here is literal, not home.
  Future<EnvironmentTextFile> readFile(
    product.EnvironmentId environmentId,
    String relativePath,
  );

  /// Creates a text file only when no filesystem entity occupies its path.
  ///
  /// An existing target fails with [environmentFileAlreadyExistsCode].
  Future<EnvironmentTextFileCreation> createTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String text,
  );

  /// Replaces an existing text file only when its opaque revision matches.
  ///
  /// A detected mismatch fails with [environmentRevisionConflictCode].
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  );

  /// Deletes an existing text file only when its opaque revision matches.
  ///
  /// A detected mismatch fails with [environmentRevisionConflictCode].
  Future<void> deleteExistingTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String expectedRevision,
  );

  Future<EnvironmentDirectoryListing> readDirectory(
    product.EnvironmentId environmentId,
    String relativePath,
  );

  Stream<EnvironmentProcessEvent> runForegroundProcess(
    product.EnvironmentId environmentId,
    EnvironmentForegroundProcessRequest request,
  );
}

/// Host-side adapter from a generated binding to ordinary Environment values.
final class GeneratedEnvironmentProvider
    implements
        EnvironmentProvider,
        EnvironmentExternalFileReadProvider,
        EnvironmentPathInspectionProvider,
        EnvironmentDirectoryNamesProvider,
        EnvironmentBufferedProcessProvider,
        EnvironmentSystemProgramExecutionProvider,
        EnvironmentScopedFileDiscoveryProvider,
        EnvironmentExternalContentSearchProvider,
        EnvironmentShellProvider,
        EnvironmentTerminalProvider {
  const GeneratedEnvironmentProvider({
    required this.providerId,
    required EnvironmentProviderService service,
  }) : _service = service;

  @override
  final capabilities.ProviderId providerId;
  final EnvironmentProviderService _service;

  @override
  Future<EnvironmentProviderResult> establish(LocalEnvironment environment) {
    _requireSelectedProvider(environment);
    return _service
        .establish(_snapshot(environment))
        .then(
          (result) => EnvironmentProviderResult(
            providerState: result.providerState,
            initialState: result.initialState,
          ),
        );
  }

  @override
  Future<EnvironmentProviderResult> restore(LocalEnvironment environment) {
    _requireSelectedProvider(environment);
    if (environment.providerState == null) {
      throw EnvironmentFailure(
        code: 'invalid_provider_state',
        message: 'Restore requires initialized provider state.',
        details: <String, Object?>{'environmentId': environment.id.value},
      );
    }
    return _service.restore(_snapshot(environment)).then((result) {
      _requireNoInitialStateOnRestore(result.initialState);
      return EnvironmentProviderResult(providerState: result.providerState);
    });
  }

  @override
  Future<EnvironmentTextFile> readFile(
    product.EnvironmentId environmentId,
    String relativePath,
  ) => _service.readFile(environmentId.value, relativePath);

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    product.EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async => request.validateResult(
    await _service.readExternalFile(environmentId.value, request),
  );

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    product.EnvironmentId environmentId,
    EnvironmentPathInspectionRequest request,
  ) async => request.validateResult(
    await _service.inspectPaths(environmentId.value, request),
  );

  @override
  Stream<EnvironmentDirectoryNamesBatch> streamDirectoryNames(
    product.EnvironmentId environmentId,
    EnvironmentDirectDirectory request,
  ) => request._validateNames(
    _service.streamDirectoryNames(environmentId.value, request),
  );

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String text,
  ) => _service.createTextFile(environmentId.value, relativePath, text);

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) => _service.replaceExistingTextFile(
    environmentId.value,
    relativePath,
    replacementText,
    expectedRevision,
  );

  @override
  Future<void> deleteExistingTextFile(
    product.EnvironmentId environmentId,
    String relativePath,
    String expectedRevision,
  ) => _service.deleteExistingTextFile(
    environmentId.value,
    relativePath,
    expectedRevision,
  );

  @override
  Future<EnvironmentDirectoryListing> readDirectory(
    product.EnvironmentId environmentId,
    String relativePath,
  ) => _service.readDirectory(environmentId.value, relativePath);

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    product.EnvironmentId environmentId,
    EnvironmentForegroundProcessRequest request,
  ) => _service.runForegroundProcess(environmentId.value, request);

  @override
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    product.EnvironmentId environmentId,
    EnvironmentBufferedProcessRequest request,
  ) => _service.runBufferedProcess(environmentId.value, request);

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    product.EnvironmentId environmentId,
    EnvironmentSystemProgramRequest request,
  ) => _service.observeSystemProgram(environmentId.value, request);

  @override
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    product.EnvironmentId environmentId,
    EnvironmentSystemProgramExecutionRequest request,
  ) {
    var needsOpening = true;
    var completed = false;
    return _service
        .streamSystemProgram(environmentId.value, request)
        .transform(
          async.StreamTransformer.fromHandlers(
            handleData: (event, sink) {
              final opening =
                  event.kind == EnvironmentSystemProgramEventKind.opened;
              if (completed || opening != needsOpening) {
                sink.addError(
                  const AdeleProtocolException(
                    'Unexpected system program event.',
                  ),
                );
                sink.close();
                return;
              }
              needsOpening = false;
              completed =
                  event.kind == EnvironmentSystemProgramEventKind.completed;
              sink.add(event);
            },
            handleError: (error, stack, sink) {
              sink.addError(error, stack);
              sink.close();
            },
            handleDone: (sink) {
              if (!completed) {
                sink.addError(
                  const AdeleProtocolException(
                    'Incomplete system program stream.',
                  ),
                );
              }
              sink.close();
            },
          ),
        );
  }

  @override
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    product.EnvironmentId environmentId,
    String handle,
  ) => _service.stopSystemProgram(environmentId.value, handle);

  @override
  Future<EnvironmentSearchProfile> describeSearch(
    product.EnvironmentId environmentId,
  ) => _service.describeSearch(environmentId.value);

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    product.EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  ) {
    final stream = _service.discoverFiles(
      environmentId.value,
      request.expectedProfileId,
      request.pattern,
      request.includeIgnored,
      request.limit,
    );
    return _singleSearchResult(stream.map(request.validateResult));
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    product.EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  ) => _singleSearchResult(
    _service
        .searchContent(
          environmentId.value,
          request.expectedProfileId,
          request.pattern,
          request.relativePath,
          request.includeIgnored,
          request.limit,
          request.context,
        )
        .map(request.validateResult),
  );

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    product.EnvironmentId environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  ) => _singleSearchResult(
    _service
        .discoverScopedFiles(environmentId.value, request)
        .map(request.validateResult),
  );

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    product.EnvironmentId environmentId,
    EnvironmentExternalContentSearchRequest request,
  ) => _singleSearchResult(
    _service
        .searchExternalContent(environmentId.value, request)
        .map(request.validateResult),
  );

  Stream<T> _singleSearchResult<T extends Object>(Stream<T> stream) {
    // Don't publish a result before clean transport termination. A transformer
    // forwards cancellation even when the provider has not emitted anything.
    T? terminal;
    return stream.transform(
      async.StreamTransformer.fromHandlers(
        handleData: (result, sink) {
          if (terminal != null) {
            sink.addError(
              const AdeleProtocolException('Duplicate search result.'),
            );
            sink.close();
          }
          terminal = result;
        },
        handleError: (error, stack, sink) {
          sink.addError(error, stack);
          sink.close();
        },
        handleDone: (sink) {
          if (terminal == null) {
            sink.addError(
              const AdeleProtocolException('Missing search result.'),
            );
          } else {
            sink.add(terminal!);
          }
          sink.close();
        },
      ),
    );
  }

  @override
  Future<EnvironmentShellProfile> describeShell(
    product.EnvironmentId environmentId,
  ) => _service.describeShell(environmentId.value);

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    product.EnvironmentId environmentId,
    EnvironmentShellCommandRequest request,
  ) => _service.runShellCommand(environmentId.value, request);

  @override
  Stream<EnvironmentTerminalEvent> openTerminal(
    product.EnvironmentId environmentId,
    EnvironmentTerminalRequest request,
  ) => _service.openTerminal(environmentId.value, request);

  @override
  Future<void> writeTerminal(
    product.EnvironmentId environmentId,
    String handle,
    String text,
  ) {
    validateEnvironmentTerminalText(text);
    return _service.writeTerminal(environmentId.value, handle, text);
  }

  @override
  Future<void> resizeTerminal(
    product.EnvironmentId environmentId,
    String handle,
    EnvironmentTerminalDimensions dimensions,
  ) => _service.resizeTerminal(environmentId.value, handle, dimensions);

  @override
  Future<void> closeTerminal(
    product.EnvironmentId environmentId,
    String handle,
  ) => _service.closeTerminal(environmentId.value, handle);

  void _requireSelectedProvider(LocalEnvironment environment) {
    if (environment.providerId != providerId) {
      throw ArgumentError(
        'Environment provider ${environment.providerId} does not match '
        'selected provider $providerId.',
      );
    }
  }
}

/// Backend-side adapter that reconstructs component-local product values.
final class EnvironmentProviderServiceAdapter
    implements EnvironmentProviderService {
  const EnvironmentProviderServiceAdapter(this._provider);

  final EnvironmentProvider _provider;

  @override
  Future<EnvironmentProviderTransportResult> establish(
    EnvironmentTransportContext context,
  ) => _provider
      .establish(_localEnvironment(context))
      .then(
        (result) => EnvironmentProviderTransportResult(
          providerState: result.providerState,
          initialState: result.initialState,
        ),
      );

  @override
  Future<EnvironmentProviderTransportResult> restore(
    EnvironmentTransportContext context,
  ) => _provider.restore(_localEnvironment(context)).then((result) {
    _requireNoInitialStateOnRestore(result.initialState);
    return EnvironmentProviderTransportResult(
      providerState: result.providerState,
      initialState: null,
    );
  });

  @override
  Future<EnvironmentTextFile> readFile(
    String environmentId,
    String relativePath,
  ) => _provider.readFile(_environmentId(environmentId), relativePath);

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    String environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    if (_provider case final EnvironmentExternalFileReadProvider provider) {
      return request.validateResult(
        await provider.readExternalFile(_environmentId(environmentId), request),
      );
    }
    throw const EnvironmentFailure(
      code: environmentExternalFileReadUnavailableCode,
      message:
          'This Environment provider does not support external file reads.',
      details: {},
    );
  }

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    String environmentId,
    EnvironmentPathInspectionRequest request,
  ) async {
    final id = _environmentId(environmentId);
    if (_provider case final EnvironmentPathInspectionProvider provider) {
      return request.validateResult(await provider.inspectPaths(id, request));
    }
    throw const EnvironmentFailure(
      code: environmentPathInspectionUnavailableCode,
      message: 'This Environment provider does not support path inspection.',
      details: {},
    );
  }

  @override
  Stream<EnvironmentDirectoryNamesBatch> streamDirectoryNames(
    String environmentId,
    EnvironmentDirectDirectory request,
  ) async* {
    final id = _environmentId(environmentId);
    if (_provider case final EnvironmentDirectoryNamesProvider provider) {
      yield* request._validateNames(provider.streamDirectoryNames(id, request));
      return;
    }
    throw const EnvironmentFailure(
      code: environmentDirectoryNamesUnavailableCode,
      message: 'This Environment provider does not support directory names.',
      details: {},
    );
  }

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    String environmentId,
    String relativePath,
    String text,
  ) => _provider.createTextFile(
    _environmentId(environmentId),
    relativePath,
    text,
  );

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) => _provider.replaceExistingTextFile(
    _environmentId(environmentId),
    relativePath,
    replacementText,
    expectedRevision,
  );

  @override
  Future<void> deleteExistingTextFile(
    String environmentId,
    String relativePath,
    String expectedRevision,
  ) => _provider.deleteExistingTextFile(
    _environmentId(environmentId),
    relativePath,
    expectedRevision,
  );

  @override
  Future<EnvironmentDirectoryListing> readDirectory(
    String environmentId,
    String relativePath,
  ) => _provider.readDirectory(_environmentId(environmentId), relativePath);

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    String environmentId,
    EnvironmentForegroundProcessRequest request,
  ) => _provider.runForegroundProcess(_environmentId(environmentId), request);

  @override
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    String environmentId,
    EnvironmentBufferedProcessRequest request,
  ) async {
    final provider = _provider;
    if (provider is! EnvironmentBufferedProcessProvider) {
      throw const EnvironmentFailure(
        code: environmentBufferedProcessUnavailableCode,
        message:
            'This Environment provider does not support buffered processes.',
        details: <String, Object?>{},
      );
    }
    return (provider as EnvironmentBufferedProcessProvider).runBufferedProcess(
      _environmentId(environmentId),
      request,
    );
  }

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    String environmentId,
    EnvironmentSystemProgramRequest request,
  ) async {
    final id = _environmentId(environmentId);
    if (_provider case final EnvironmentSystemProgramProvider provider) {
      return provider.observeSystemProgram(id, request);
    }
    throw const EnvironmentFailure(
      code: environmentSystemProgramObservationUnavailableCode,
      message:
          'This Environment provider does not support system program observation.',
      details: {},
    );
  }

  EnvironmentSystemProgramExecutionProvider get _execution {
    if (_provider
        case final EnvironmentSystemProgramExecutionProvider provider) {
      return provider;
    }
    throw const EnvironmentFailure(
      code: environmentSystemProgramExecutionUnavailableCode,
      message:
          'This Environment provider does not support system program execution.',
      details: {},
    );
  }

  @override
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    String environmentId,
    EnvironmentSystemProgramExecutionRequest request,
  ) async* {
    final id = _environmentId(environmentId);
    yield* _execution.streamSystemProgram(id, request);
  }

  @override
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    String environmentId,
    String handle,
  ) async {
    final id = _environmentId(environmentId);
    validateEnvironmentSystemProgramHandle(handle);
    return _execution.stopSystemProgram(id, handle);
  }

  EnvironmentSearchProvider get _search {
    final provider = _provider;
    if (provider is! EnvironmentSearchProvider) {
      throw const EnvironmentFailure(
        code: environmentSearchUnavailableCode,
        message: 'This Environment provider does not support search.',
        details: <String, Object?>{},
      );
    }
    return provider as EnvironmentSearchProvider;
  }

  @override
  Future<EnvironmentSearchProfile> describeSearch(String environmentId) async =>
      _search.describeSearch(_environmentId(environmentId));

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    String environmentId,
    String expectedProfileId,
    String pattern,
    bool includeIgnored,
    int limit,
  ) async* {
    yield* _search.discoverFiles(
      _environmentId(environmentId),
      EnvironmentFileDiscoveryRequest(
        expectedProfileId: expectedProfileId,
        pattern: pattern,
        includeIgnored: includeIgnored,
        limit: limit,
      ),
    );
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    String environmentId,
    String expectedProfileId,
    String pattern,
    String relativePath,
    bool includeIgnored,
    int limit,
    int context,
  ) async* {
    yield* _search.searchContent(
      _environmentId(environmentId),
      EnvironmentContentSearchRequest(
        expectedProfileId: expectedProfileId,
        pattern: pattern,
        relativePath: relativePath,
        includeIgnored: includeIgnored,
        limit: limit,
        context: context,
      ),
    );
  }

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    String environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  ) async* {
    final provider = _search;
    if (provider is! EnvironmentScopedFileDiscoveryProvider) {
      throw const EnvironmentFailure(
        code: environmentScopedFileDiscoveryUnavailableCode,
        message:
            'This Environment provider does not support scoped file discovery.',
        details: {},
      );
    }
    yield* provider.discoverScopedFiles(_environmentId(environmentId), request);
  }

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    String environmentId,
    EnvironmentExternalContentSearchRequest request,
  ) async* {
    final provider = _search;
    if (provider is! EnvironmentExternalContentSearchProvider) {
      throw const EnvironmentFailure(
        code: environmentExternalContentSearchUnavailableCode,
        message:
            'This Environment provider does not support external content search.',
        details: {},
      );
    }
    yield* provider.searchExternalContent(
      _environmentId(environmentId),
      request,
    );
  }

  EnvironmentShellProvider get _shell {
    final provider = _provider;
    if (provider is EnvironmentShellProvider) {
      return provider as EnvironmentShellProvider;
    }
    throw const EnvironmentFailure(
      code: environmentShellUnavailableCode,
      message: 'This Environment provider does not support shell commands.',
      details: <String, Object?>{},
    );
  }

  @override
  Future<EnvironmentShellProfile> describeShell(String environmentId) async =>
      _shell.describeShell(_environmentId(environmentId));

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    String environmentId,
    EnvironmentShellCommandRequest request,
  ) async* {
    yield* _shell.runShellCommand(_environmentId(environmentId), request);
  }

  EnvironmentTerminalProvider get _terminals {
    final provider = _provider;
    if (provider is EnvironmentTerminalProvider) {
      return provider as EnvironmentTerminalProvider;
    }
    throw const EnvironmentFailure(
      code: environmentTerminalUnavailableCode,
      message: 'This Environment provider does not support terminals.',
      details: <String, Object?>{},
    );
  }

  @override
  Stream<EnvironmentTerminalEvent> openTerminal(
    String environmentId,
    EnvironmentTerminalRequest request,
  ) async* {
    yield* _terminals.openTerminal(_environmentId(environmentId), request);
  }

  @override
  Future<void> writeTerminal(String environmentId, String handle, String text) {
    validateEnvironmentTerminalText(text);
    return _terminals.writeTerminal(
      _environmentId(environmentId),
      handle,
      text,
    );
  }

  @override
  Future<void> resizeTerminal(
    String environmentId,
    String handle,
    EnvironmentTerminalDimensions dimensions,
  ) => _terminals.resizeTerminal(
    _environmentId(environmentId),
    handle,
    dimensions,
  );

  @override
  Future<void> closeTerminal(String environmentId, String handle) =>
      _terminals.closeTerminal(_environmentId(environmentId), handle);

  LocalEnvironment _localEnvironment(EnvironmentTransportContext context) {
    final LocalEnvironment environment = _reify(context);
    if (environment.providerId != _provider.providerId) {
      throw EnvironmentFailure(
        code: 'invalid_context',
        message: 'The Environment targets another provider.',
        details: <String, Object?>{
          'environmentId': environment.id.value,
          'providerId': environment.providerId.value,
        },
      );
    }
    return environment;
  }
}

/// Optional whole-file read from the live Environment's filesystem root or
/// home. Only the selected provider resolves these origins. No Session grant
/// or fallback to a workspace read, host path or command is implied.
abstract interface class EnvironmentExternalFileReadProvider {
  Future<EnvironmentExternalTextFile> readExternalFile(
    product.EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  );
}

/// Optional direct metadata only, without following aliases, opening targets or
/// listing children. Unsupported operations or origins must fail with
/// [environmentPathInspectionUnavailableCode]. Honor any exclusion or fail;
/// a match is [environmentPathComponentExcludedCode]. Fail the entire batch
/// with only the first failing zero-based `index` in item failure details.
/// Batch failures have no index. Not a Session or Model Tool grant.
abstract interface class EnvironmentPathInspectionProvider {
  Future<EnvironmentPathInspectionResult> inspectPaths(
    product.EnvironmentId environmentId,
    EnvironmentPathInspectionRequest request,
  );
}

/// All immediate names of one direct directory, including links and hidden
/// entries. Unsupported operations or origins fail with
/// [environmentDirectoryNamesUnavailableCode]; exceeding the count or raw
/// UTF-8 byte bounds fails with [environmentDirectoryTooLargeCode]. Never
/// truncate. Batches are provisional until one empty marker and clean EOF.
/// Cancellation abandons the listing. Not a Session or Model Tool grant.
abstract interface class EnvironmentDirectoryNamesProvider {
  Stream<EnvironmentDirectoryNamesBatch> streamDirectoryNames(
    product.EnvironmentId environmentId,
    EnvironmentDirectDirectory request,
  );
}

/// Optional finite binary process facet of the same selected Environment provider.
/// This provider surface grants no independent Capability invocation authority.
/// Providers must bound stdin, stdout, and stderr, close stdin, and drain both
/// output pipes before returning. Timeout, overflow, and incomplete I/O fail the
/// operation rather than returning a truncated result. No host-local fallback.
abstract interface class EnvironmentBufferedProcessProvider {
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    product.EnvironmentId environmentId,
    EnvironmentBufferedProcessRequest request,
  );
}

/// Optional execution, not a read-only query or a Session grant. Select a trusted
/// installation on the provider's system, independent of the workspace. Run a
/// fresh bounded probe with closed stdin and fail rather than truncate either
/// pipe. Identical evidence on the same live binding must yield the same ID.
/// Distinguish [environmentSystemProgramObservationUnavailableCode] from
/// [environmentSystemProgramUnavailableCode] and from operational failures.
abstract interface class EnvironmentSystemProgramProvider {
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    product.EnvironmentId environmentId,
    EnvironmentSystemProgramRequest request,
  );
}

/// Optional full-provider execution, not a Session grant. On listen, compare a
/// fresh observation and start at most one payload on that same live binding.
abstract interface class EnvironmentSystemProgramExecutionProvider
    implements EnvironmentSystemProgramProvider {
  /// One opening after launch ownership, ordered bytes per pipe, then one
  /// completion after drainage and validation. All provisional until clean EOF.
  /// Cancellation abandons delivery and requests cleanup without further demand.
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    product.EnvironmentId environmentId,
    EnvironmentSystemProgramExecutionRequest request,
  );

  /// Request stop of this exact live launch, without waiting for credit or exit.
  /// The original subscription retains delivery, including late diagnostics.
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    product.EnvironmentId environmentId,
    String handle,
  );
}

/// Optional source reads on the selected Environment provider. No command grant.
/// For every search, including optional extensions, verify the live Environment
/// binding and exact expected profile before execution. Never rediscover or
/// retry on [environmentSearchProfileChangedCode]. Resolve origins only in that
/// Environment. Reject missing, unsafe, symlinked or unsupported scopes rather
/// than widening them. Search eligible regular files without following symlinks;
/// explicit scopes do not override ignores. Only `includeIgnored` relaxes ignore
/// processing, not other exclusions. Fail rather than returning partial results.
abstract interface class EnvironmentSearchProvider {
  /// Describes current support for this live Environment. Only
  /// [environmentSearchUnavailableCode] means no compatible implementation;
  /// lifecycle, infrastructure and transport failures must remain distinct.
  Future<EnvironmentSearchProfile> describeSearch(
    product.EnvironmentId environmentId,
  );

  /// Lazy, single-subscription discovery of regular files, not symlinks.
  /// Require exactly one result and clean EOF; errors (including a changed
  /// profile) invalidate the call. Cancellation abandons it and requests cleanup.
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    product.EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  );

  /// Restrict eligible regular files to the direct file or directory scope.
  /// Honor and echo the requested context even for empty results. Fail if
  /// unsupported; context must never displace or count as a hit.
  /// Invalid or missing scopes fail; an empty result does not establish why
  /// nothing matched. Same termination and cancellation as [discoverFiles].
  Stream<EnvironmentContentSearchResult> searchContent(
    product.EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  );
}

/// Optional provider-only extension. Match paths relative to the existing
/// directory, never using the glob to select an origin or traversal root.
/// Echo the scope and return origin-relative paths. Same profile, eligibility,
/// termination and cancellation as [EnvironmentSearchProvider.discoverFiles].
abstract interface class EnvironmentScopedFileDiscoveryProvider
    implements EnvironmentSearchProvider {
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    product.EnvironmentId environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  );
}

/// Independently optional provider-only search of an external regular file or
/// directory. Echo the scope and return origin-relative paths. Same profile,
/// eligibility, termination and cancellation as [EnvironmentSearchProvider.searchContent].
abstract interface class EnvironmentExternalContentSearchProvider
    implements EnvironmentSearchProvider {
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    product.EnvironmentId environmentId,
    EnvironmentExternalContentSearchRequest request,
  );
}

/// Optional shell execution facet of the same selected Environment provider.
/// It grants no independent invocation authority or authorized host-service access.
abstract interface class EnvironmentShellProvider {
  /// Describes the current Environment- and provider-generation-scoped selection.
  /// Unavailable support fails with [environmentShellUnavailableCode].
  Future<EnvironmentShellProfile> describeShell(
    product.EnvironmentId environmentId,
  );

  /// Executes verbatim text only if the current selection matches expectedProfileId.
  /// A mismatch fails with [environmentShellProfileChangedCode]; unavailable shell
  /// support fails with [environmentShellUnavailableCode], never a fallback.
  /// Providers own selection comparison at execution and cwd confinement.
  ///
  /// Lazy, single-subscription execution reuses foreground output/completion,
  /// timeout, backpressure, and cancellation semantics. Cancellation abandons the
  /// execution; EOF without explicit completion is not success. No durable shell
  /// session or state carries between calls.
  Stream<EnvironmentProcessEvent> runShellCommand(
    product.EnvironmentId environmentId,
    EnvironmentShellCommandRequest request,
  );
}

/// Optional facet of the selected Environment provider, not another capability.
///
/// Opening is lazy and single-subscription. Cancellation abandons the resource;
/// hiding a view must not cancel its owner's subscription. Opened precedes ordered
/// output and one explicit completion. Infrastructure failures are stream errors;
/// EOF without completion is not successful execution. Handles stay associated
/// with exactly one Environment and one provider generation. Close is idempotent
/// for an owned handle; write/resize require a still-live resource.
abstract interface class EnvironmentTerminalProvider {
  Stream<EnvironmentTerminalEvent> openTerminal(
    product.EnvironmentId environmentId,
    EnvironmentTerminalRequest request,
  );

  Future<void> writeTerminal(
    product.EnvironmentId environmentId,
    String handle,
    String text,
  );

  Future<void> resizeTerminal(
    product.EnvironmentId environmentId,
    String handle,
    EnvironmentTerminalDimensions dimensions,
  );

  Future<void> closeTerminal(
    product.EnvironmentId environmentId,
    String handle,
  );
}

void _requireNoInitialStateOnRestore(EnvironmentInitialState? initialState) {
  if (initialState != null) {
    throw const EnvironmentFailure(
      code: 'initial_state_on_restore',
      message: 'Environment initial state is only valid during establishment.',
      details: <String, Object?>{},
    );
  }
}

EnvironmentTransportContext _snapshot(LocalEnvironment environment) {
  final product.Task task = environment.task.value;
  final product.Project project = environment.task.project;
  return EnvironmentTransportContext(
    projectId: project.id.value,
    projectSourceLocation: project.sourceLocation,
    taskId: task.id.value,
    taskTitle: task.title,
    environmentId: environment.id.value,
    environmentRole: environment.role.name,
    providerId: environment.providerId.value,
    providerStateInitialized: environment.providerState != null,
    providerState: environment.providerState ?? const <String, Object?>{},
  );
}

LocalEnvironment _reify(EnvironmentTransportContext context) {
  try {
    final product.Project project = product.Project(
      id: product.ProjectId(context.projectId),
      sourceLocation: context.projectSourceLocation,
    );
    final product.Task task = product.Task(
      id: product.TaskId(context.taskId),
      projectId: project.id,
      title: context.taskTitle,
    );
    final product.Environment environment = product.Environment(
      id: product.EnvironmentId(context.environmentId),
      taskId: task.id,
      role: switch (context.environmentRole) {
        'primary' => product.EnvironmentRole.primary,
        'additional' => product.EnvironmentRole.additional,
        _ => throw FormatException(
          'Unknown Environment role: ${context.environmentRole}.',
        ),
      },
      providerId: capabilities.ProviderId(context.providerId),
      providerState: context.providerStateInitialized
          ? context.providerState
          : null,
    );
    return LocalEnvironment(project: project, task: task, value: environment);
  } on FormatException catch (error) {
    throw _invalidContext(context, error);
  } on ArgumentError catch (error) {
    throw _invalidContext(context, error);
  } on capabilities.CapabilityException catch (error) {
    throw _invalidContext(context, error);
  }
}

EnvironmentFailure _invalidContext(
  EnvironmentTransportContext context,
  Object error,
) => EnvironmentFailure(
  code: 'invalid_context',
  message: 'The Environment product context is invalid.',
  details: <String, Object?>{
    'environmentId': context.environmentId,
    'reason': error.toString(),
  },
);

product.EnvironmentId _environmentId(String value) {
  try {
    return product.EnvironmentId(value);
  } on FormatException catch (error) {
    throw EnvironmentFailure(
      code: 'invalid_environment_id',
      message: 'The Environment ID is invalid.',
      details: <String, Object?>{'reason': error.message},
    );
  }
}

void _requireProcessText(String label, String value) {
  if (value.contains('\u0000')) {
    throw FormatException('$label must not contain NUL.');
  }
  _requireWellFormedUnicode(label, value);
}

void _requireWellFormedUnicode(String label, String value) {
  for (int index = 0; index < value.length; index++) {
    final int codeUnit = value.codeUnitAt(index);
    if (codeUnit >= 0xd800 && codeUnit <= 0xdbff) {
      if (++index < value.length) {
        final int next = value.codeUnitAt(index);
        if (next >= 0xdc00 && next <= 0xdfff) continue;
      }
      throw FormatException('$label must contain well-formed Unicode text.');
    }
    if (codeUnit >= 0xdc00 && codeUnit <= 0xdfff) {
      throw FormatException('$label must contain well-formed Unicode text.');
    }
  }
}
