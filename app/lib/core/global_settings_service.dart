import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' show IsolateNameServer, RootIsolateToken;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_plugin_backend_support/adele_backend_records.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_settings_host/adele_settings_host.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart'
    show ChangeNotifier, FlutterError, FlutterErrorDetails, ValueListenable;
import 'package:plugin_runtime/plugin_runtime.dart';

import 'credential_service.dart';
import 'prepared_records.dart';
import 'prepared_settings.dart';

export 'prepared_records.dart' show RecordDiagnosticView, StartupRecordsView;

part 'record_change_observers.dart';
part 'record_credential_service.dart';
part 'captured_managed_credentials.dart';
part 'managed_record_credentials.dart';
part 'managed_association_lock.dart';
part 'managed_mutation_coordinator.dart';
part 'saved_record_authority.dart';

/// An application owner's lease on the main isolate's shared settings worker.
///
/// Construct on the Flutter root isolate, never in independently spawned window
/// workers. All owners share one serial writer, including while a previous last
/// owner is closing. Stores, documents, and persistence baselines stay there.
base class GlobalSettingsService {
  GlobalSettingsService({
    required this.catalog,
    required PlatformStorageRoots roots,
    RecordCatalog? records,
  }) : records = records ?? RecordCatalog([]),
       _roots = roots,
       filePath = Directory(
         roots.configurationRoot,
       ).uri.resolve('settings.toml').toFilePath(),
       _worker = _SettingsWorker.acquire();

  final SettingsCatalog catalog;
  final RecordCatalog records;
  final String filePath;
  final PlatformStorageRoots _roots;
  final _SettingsWorker _worker;
  final Object _identity = Object();
  late final int _owner = _worker.nextOwner++;
  Future<void> _pending = Future<void>.value();
  Future<void>? _closing;
  final _startupAuthorities = Expando<_StartupAuthority>();
  final Set<Future<void>> _startupReads = {};
  final Set<_ManagedMutationCoordinator> _managedOwners = {};
  final _recordLoads = <RecordCollectionId, Object>{};

  bool _ownsAssociation(RecordView record) => identical(
    record is _CapturedManagedRecord ? record.authority.owner : record._owner,
    _identity,
  );

  /// A failed load invalidates this owner's previous edit baseline.
  Future<GlobalSettingsView> load() => _enqueueSettings(_Operation.load);

  /// Captures resolved values from this owner; later edits cannot alter startup.
  Future<PreparedSettingsSnapshot> loadStartupSettings(
    PreparedPluginCatalog prepared,
  ) async {
    final view = await load();
    return PreparedSettingsSnapshot.fromResolution(
      prepared,
      view.catalog,
      values: view.values,
      failures: view.failures,
    );
  }

  Future<GlobalSettingsView> save(
    GlobalSettingsView expected,
    SettingId id,
    Object value,
  ) => _enqueueSettings(
    _Operation.save,
    expected: expected,
    id: id,
    value: value,
  );

  Future<GlobalSettingsView> reset(GlobalSettingsView expected, SettingId id) =>
      _enqueueSettings(_Operation.reset, expected: expected, id: id);

  /// Deliberately revokes this owner's older handles in the collection, even if
  /// enumeration fails. Other collections retain their independent baselines.
  Future<RecordCollectionView> loadRecords(
    RecordCollectionId collection,
  ) async {
    final load = _recordLoads[collection] = Object();
    final reading = _enqueue<_RecordCollectionValues>(
      _Operation.loadRecords,
      collection: collection,
    );
    // Fence before this read can wait behind another owner's credential work.
    _worker._savedRecords.retireWhere(
      (a) => a.owner == _owner && a.collection == collection,
    );
    final _RecordCollectionValues loaded;
    try {
      loaded = await reading;
    } finally {
      if (identical(_recordLoads[collection], load)) {
        _recordLoads.remove(collection);
      }
    }
    return RecordCollectionView._(loaded, _recordView);
  }

  /// Read-only startup values for this exact installation's opted-in types.
  /// Unlike [loadRecords], this neither publishes nor invalidates edit handles.
  Future<StartupRecordsView> loadStartupRecords(
    PreparedPluginCatalog prepared,
    PreparedPluginInstallation installation,
  ) => _loadRecordProjection(prepared, installation, _RecordProjection.startup);

  /// Fresh read-only values for this exact installation's opted-in types.
  /// Reuses the validated projection without capturing credential authority or
  /// changing startup captures or UI edit baselines. Close fences late results.
  Future<StartupRecordsView> loadCurrentRecords(
    PreparedPluginCatalog prepared,
    PreparedPluginInstallation installation,
  ) => _loadRecordProjection(prepared, installation, _RecordProjection.current);

  Future<StartupRecordsView> _loadRecordProjection(
    PreparedPluginCatalog prepared,
    PreparedPluginInstallation installation,
    _RecordProjection projection,
  ) {
    if (_closing != null) {
      return Future.error(StateError('The settings service is closed.'));
    }
    try {
      if (!prepared.installations.any(
        (entry) => identical(entry, installation),
      )) {
        throw ArgumentError(
          'Records belong to another prepared catalog snapshot.',
        );
      }
      final definitions =
          installation.recordsSchema?.definitions ??
          const <RecordTypeDefinition>[];
      for (final id in installation.backendConsumedRecordTypes) {
        final definition = records.definition(id);
        if (definition.owner != installation.metadata.id ||
            !definitions.any((entry) => identical(entry, definition))) {
          throw ArgumentError(
            'Records belong to another prepared declaration snapshot.',
          );
        }
      }
      final managedSlots = {
        if (projection == _RecordProjection.liveCapture ||
            projection == _RecordProjection.startupManaged)
          for (final entry in installation.backendManagedCredentialSlots)
            if (entry.slots.isNotEmpty) entry.recordType: entry.slots,
      };
      final result =
          _enqueue<_StartupRecordValues>(
            _Operation.loadRecordProjection,
            startupRecordTypes: installation.backendConsumedRecordTypes,
            managedSlots: managedSlots,
            startupCredentialSlots: {
              if (projection == _RecordProjection.startup ||
                  projection == _RecordProjection.liveCapture)
                for (final declaration
                    in installation.backendConsumedCredentialSlots)
                  if (declaration.slots.isNotEmpty)
                    declaration.recordType: declaration.slots,
            },
          ).then((loaded) async {
            try {
              if (projection == _RecordProjection.current && _closing != null) {
                throw StateError('The settings service is closed.');
              }
              final view = StartupRecordsView.fromProjection(
                prepared,
                installation,
                records: loaded.records,
                diagnostics: loaded.diagnostics,
              );
              if (loaded.batch case final batch?) {
                _startupAuthorities[view] = _StartupAuthority(
                  _identity,
                  batch,
                  managedSlots,
                  loaded.managedTargets,
                );
              }
              return view;
            } on Object {
              if (loaded.batch case final batch?) {
                await _worker.request(
                  _Request(
                    owner: _owner,
                    operation: _Operation.releaseStartupRecords,
                    startupBatch: batch,
                  ),
                );
              }
              rethrow;
            }
          });
      // Include root projection and any rollback in owner shutdown/admission,
      // not just the worker reply that may already own a private batch.
      _pending = result.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      return result;
    } on Object catch (error, stack) {
      return Future.error(error, stack);
    }
  }

  /// Retires only this genuine startup capture, then drains its admitted reads.
  /// It never publishes, refreshes or invalidates ordinary UI edit handles.
  Future<void> releaseStartupRecords(StartupRecordsView snapshot) {
    final authority = _startupAuthorities[snapshot];
    if (authority == null) return Future<void>.value();
    if (authority.release case final release?) return release;
    authority.released = true;
    if (_closing != null) return _closing!;
    final release = () async {
      try {
        await _worker.request(
          _Request(
            owner: _owner,
            operation: _Operation.releaseStartupRecords,
            startupBatch: authority.batch,
          ),
        );
      } finally {
        await Future.wait(authority.reads);
      }
    }();
    authority.release = release;
    _trackStartupRead(release);
    return release;
  }

  void _trackStartupRead(Future<void> result) {
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _startupReads.add(settled);
    unawaited(settled.then((_) => _startupReads.remove(settled)));
  }

  /// Signals acknowledged creates, updates (including no-ops) and deletes from
  /// any owner of this configuration root and the same collection and type.
  /// No initial event or replay: read the authoritative state separately.
  /// Delivery stops on cancellation or close; asynchronous work is not awaited.
  /// [onOwnerClosed] synchronously fences queued work for still-live observers.
  void Function() observeRecordChanges({
    required Set<RecordTypeId> recordTypes,
    required FutureOr<void> Function() onChanged,
    void Function()? onOwnerClosed,
  }) {
    final scope = {
      for (final type in recordTypes) type: records.definition(type).collection,
    };
    if (_closing != null) throw StateError('The settings service is closed.');
    if (scope.isEmpty) {
      throw ArgumentError('Expected at least one record type.');
    }
    return _worker._recordObservers.add(
      _owner,
      _roots.configurationRoot,
      scope,
      onChanged,
      onOwnerClosed,
    );
  }

  Future<RecordView> createRecord(
    RecordTypeId type,
    ConfigurationRecordId id,
    Map<String, Object?> values,
  ) => _enqueue<_RecordValues>(
    _Operation.createRecord,
    recordType: type,
    recordId: id,
    recordValues: _captureRecordEdit(values),
  ).then(_acknowledgeRecord);

  /// Replaces the complete known-field set using this owner's exact revision.
  /// A successful no-op also returns a fresh handle.
  Future<RecordView> updateRecord(
    RecordView expected,
    Map<String, Object?> values,
  ) => _enqueue<_RecordValues>(
    _Operation.updateRecord,
    expectedRecord: expected,
    recordValues: _captureRecordEdit(values),
  ).then(_acknowledgeRecord);

  // The request can wait behind another write before crossing the isolate
  // boundary. Capture both supported levels at admission, not at dispatch.
  // Declaration validation and write authority remain on the worker.
  static Map<String, Object?> _captureRecordEdit(Map<String, Object?> values) =>
      Map.unmodifiable({
        for (final entry in values.entries)
          entry.key: switch (entry.value) {
            final Map<Object?, Object?> properties =>
              Map<Object?, Object?>.unmodifiable(properties),
            final scalar => scalar,
          },
      });

  /// Conditionally deletes the record and retires its edit handle.
  Future<void> deleteRecord(RecordView expected) => _enqueue<void>(
    _Operation.deleteRecord,
    expectedRecord: expected,
  ).then((_) => _recordChanged(expected));

  // Only the successful ordinary CRUD continuations signal observers. The
  // worker has finished the transaction and released its workflow gate.
  RecordView _acknowledgeRecord(_RecordValues saved) {
    final view = _recordView(saved);
    _recordChanged(view);
    return view;
  }

  void _recordChanged(RecordView record) => _worker._recordObservers.notify(
    _roots.configurationRoot,
    record.collection,
    record.type,
  );

  String collectionPath(RecordCollectionId collection) => Directory(
    _roots.configurationRoot,
  ).uri.resolve(collection.value).toFilePath();

  Future<GlobalSettingsView> _enqueueSettings(
    _Operation operation, {
    GlobalSettingsView? expected,
    SettingId? id,
    Object? value,
  }) => _enqueue<_Values>(
    operation,
    expected: expected,
    id: id,
    value: value,
  ).then((loaded) => GlobalSettingsView._(catalog, _identity, loaded));

  Future<T> _enqueue<T>(
    _Operation operation, {
    GlobalSettingsView? expected,
    RecordView? expectedRecord,
    SettingId? id,
    Object? value,
    RecordCollectionId? collection,
    RecordTypeId? recordType,
    ConfigurationRecordId? recordId,
    Map<String, Object?>? recordValues,
    List<RecordTypeId>? startupRecordTypes,
    Map<RecordTypeId, List<RecordCredentialSlotId>>? startupCredentialSlots,
    Map<RecordTypeId, List<RecordCredentialSlotId>>? managedSlots,
  }) {
    if (_closing != null) {
      return Future.error(StateError('The settings service is closed.'));
    }
    if ((expected != null && !identical(expected._owner, _identity)) ||
        (expectedRecord != null &&
            !identical(expectedRecord._owner, _identity))) {
      return Future.error(
        ArgumentError('The view belongs to another settings owner.'),
      );
    }
    final result = _pending.then((_) async {
      return await _worker.request(
            _Request(
              owner: _owner,
              operation: operation,
              catalog: catalog,
              records: records,
              roots: _roots,
              revision: expected?._revision ?? expectedRecord?._revision,
              setting: id,
              value: value,
              collection: collection ?? expectedRecord?.collection,
              recordType: recordType ?? expectedRecord?.type,
              recordId: recordId ?? expectedRecord?.id,
              observedFileName: expectedRecord?.fileName,
              recordValues: recordValues,
              startupRecordTypes: startupRecordTypes,
              startupCredentialSlots: startupCredentialSlots,
              managedSlots: managedSlots,
            ),
          )
          as T;
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Fences new work immediately and drains admitted work without cancellation.
  /// The final lease waits for the worker to exit, not merely a stop request.
  Future<void> close() {
    final closing = _closing ??= _close();
    _worker._recordObservers.removeOwner(_owner);
    _worker._savedRecords.retireWhere((a) => a.owner == _owner);
    return closing;
  }

  Future<void> _close() async {
    try {
      await Future.wait([
        for (final owner in _managedOwners.toList()) owner.close(),
      ]);
    } finally {
      await _pending;
      await Future.wait(_startupReads);
      await _worker.release(_owner);
    }
  }
}

enum _RecordProjection { startup, current, startupManaged, liveCapture }

typedef _ManagedTargetKey = (
  RecordCollectionId,
  RecordTypeId,
  ConfigurationRecordId,
);
typedef _ManagedTarget = ({String fileName, (int, int) epoch});

final class _StartupAuthority {
  _StartupAuthority(this.owner, this.batch, this.managedSlots, this.targets);

  final Object owner;
  final int batch;
  Object? liveAssociationOwner;
  final Map<RecordTypeId, List<RecordCredentialSlotId>> managedSlots;
  final Map<_ManagedTargetKey, _ManagedTarget> targets;
  bool released = false;
  Future<void>? release;
  final Set<Future<void>> reads = {};
}

/// Immutable display values, not a TOML edit buffer or a transferable baseline.
final class GlobalSettingsView {
  GlobalSettingsView._(this.catalog, this._owner, _Values result)
    : _revision = result.revision,
      values = Map.unmodifiable(result.values),
      failures = Map.unmodifiable(result.failures);

  final SettingsCatalog catalog;
  final Map<SettingId, ResolvedSetting<Object>> values;
  final Map<SettingId, Object> failures;
  final Object _owner;
  final int _revision;
}

/// Immutable presentation data with no record document or edit baseline.
final class RecordCollectionView {
  RecordCollectionView._(
    _RecordCollectionValues result,
    RecordView Function(_RecordValues) publish,
  ) : records = List.unmodifiable(result.records.map(publish)),
      diagnostics = List.unmodifiable(result.diagnostics);

  final List<RecordView> records;
  final List<RecordDiagnosticView> diagnostics;

  // Observations for creation admission, never authority to write. A readable
  // header can claim an ID even if its record could not be decoded.
  static List<String> fileNamesClaimingId(
    ConfigurationRecordId id,
    Iterable<RecordView> records,
    Iterable<RecordDiagnosticView> diagnostics,
  ) => [
    for (final record in records)
      if (record.id == id) record.fileName,
    for (final item in diagnostics)
      if (item.recordId == id) item.fileName,
  ];

  static bool occupiesFileName(
    String fileName,
    Iterable<RecordView> records,
    Iterable<RecordDiagnosticView> diagnostics,
  ) =>
      records.any((record) => record.fileName == fileName) ||
      diagnostics.any((item) => _atFileName(item, fileName));

  static bool hasUnresolvedOccupant(
    String fileName,
    Iterable<RecordDiagnosticView> diagnostics,
  ) => diagnostics.any(
    (item) => item.recordId == null && _atFileName(item, fileName),
  );

  static bool _atFileName(RecordDiagnosticView item, String fileName) =>
      ConfigurationStore.recordFileNameAlias(item.fileName) == fileName;
}

/// Immutable display values and an owner-scoped handle, never a native snapshot.
final class RecordView {
  RecordView._(this._owner, _RecordValues record, this._presentation)
    : _revision = record.revision,
      fileName = record.fileName,
      collection = record.collection,
      id = record.id,
      type = record.type,
      values = Map.unmodifiable(record.values);

  RecordView._captured(
    this._owner,
    this.collection,
    this.type,
    this.id,
    this.fileName,
  ) : _revision = null,
      _presentation = null,
      values = const {};

  final RecordCollectionId collection;
  final ConfigurationRecordId id;
  final RecordTypeId type;
  final Map<String, Object> values;
  final Object _owner;
  final int? _revision;
  final _SavedRecordAuthority? _presentation;

  /// A read-only staleness signal for records with a presented managed slot.
  /// Observing it grants neither a credential presentation nor an edit handle.
  ValueListenable<bool>? get savedBaseline => _presentation;

  /// Observed basename, not a write target or a derived name.
  final String fileName;
}

/// Never accepted as a UI edit handle: its owner is a capture, not Settings.
/// The worker resolves it against that batch, not the ordinary revision map.
final class _CapturedManagedRecord extends RecordView {
  _CapturedManagedRecord(
    this.authority,
    _ManagedTargetKey key,
    _ManagedTarget target,
  ) : epoch = target.epoch,
      super._captured(authority, key.$1, key.$2, key.$3, target.fileName);

  final _StartupAuthority authority;
  final (int, int) epoch;
}

final class _StartupRecordValues {
  _StartupRecordValues(
    Iterable<ConfigurationRecordSnapshot> snapshots,
    Iterable<RecordDiagnosticView> diagnostics,
    this.batch,
  ) : records = adeleCopyBackendRecords([
        for (final record in snapshots)
          {
            'collection': record.collection.value,
            'type': record.type.id.value,
            'id': record.id.value,
            'values': record.values,
          },
      ]),
      diagnostics = List.unmodifiable(diagnostics);

  final List<Map<String, Object?>> records;
  final List<RecordDiagnosticView> diagnostics;
  final int? batch;
  final managedTargets = <_ManagedTargetKey, _ManagedTarget>{};
}

RecordDiagnosticView _recordDiagnostic(
  ConfigurationRecordDiagnostic diagnostic,
) => RecordDiagnosticView(
  collection: diagnostic.collection,
  fileName: diagnostic.fileName,
  recordId: diagnostic.recordId,
  message: diagnostic.error.toString(),
);

enum _Operation {
  load,
  save,
  reset,
  loadRecords,
  loadRecordProjection,
  inspectStartupCredential,
  releaseAttachment,
  releaseStartupRecords,
  createRecord,
  updateRecord,
  deleteRecord,
  inspectCredential,
  inspectReservedCredential,
  beginCredentialMutation,
  setCredentialReference,
  refreshRecord,
  release,
}

final class _Request {
  const _Request({
    required this.owner,
    required this.operation,
    this.catalog,
    this.records,
    this.roots,
    this.revision,
    this.setting,
    this.value,
    this.collection,
    this.recordType,
    this.recordId,
    this.observedFileName,
    this.recordValues,
    this.startupRecordTypes,
    this.startupCredentialSlots,
    this.managedSlots,
    this.startupBatch,
    this.attachment,
    this.writeGate,
    this.credentialSlot,
    this.credentialKind,
    this.credentialReference,
  });

  final int owner;
  final _Operation operation;
  final SettingsCatalog? catalog;
  final RecordCatalog? records;
  final PlatformStorageRoots? roots;
  final int? revision;
  final SettingId? setting;
  final Object? value;
  final RecordCollectionId? collection;
  final RecordTypeId? recordType;
  final ConfigurationRecordId? recordId;
  final String? observedFileName;
  final Map<String, Object?>? recordValues;
  final List<RecordTypeId>? startupRecordTypes;
  final Map<RecordTypeId, List<RecordCredentialSlotId>>? startupCredentialSlots;
  final Map<RecordTypeId, List<RecordCredentialSlotId>>? managedSlots;
  final int? startupBatch;
  final int? attachment;
  final SendPort? writeGate;
  final RecordCredentialSlotId? credentialSlot;
  final RecordCredentialKind? credentialKind;
  final CredentialReference? credentialReference;
}

final class _Values {
  const _Values(this.revision, this.values, this.failures);

  final int revision;
  final Map<SettingId, ResolvedSetting<Object>> values;
  final Map<SettingId, Object> failures;
}

final class _RecordValues {
  _RecordValues(
    this.revision,
    ConfigurationRecordSnapshot record,
    this.mutation,
  ) : collection = record.collection,
      id = record.id,
      type = record.type.id,
      fileName = record.fileName,
      values = Map.unmodifiable(record.values);

  final int revision;
  final (int, int)? mutation;
  final RecordCollectionId collection;
  final ConfigurationRecordId id;
  final RecordTypeId type;
  final String fileName;
  final Map<String, Object> values;
}

final class _RecordCollectionValues {
  _RecordCollectionValues(this.records, this.diagnostics);

  final List<_RecordValues> records;
  final List<RecordDiagnosticView> diagnostics;
}

/// Only the trusted coordinator receives this projection, not generic views.
final class _CredentialValues {
  const _CredentialValues(this.owner, this.reference, [this.mutation]);

  final String owner;
  final CredentialReference? reference;
  final (int, int)? mutation;
}

/// The lease registry is main-isolate-only: Dart's Unix locks do not serialize
/// writers in different isolates of the same process.
final class _SettingsWorker {
  _SettingsWorker(Future<void>? predecessor) {
    // Startup can fail before an owner calls load; retain that failure without
    // leaving an unobserved asynchronous error.
    unawaited(
      _ready.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    unawaited(_start(predecessor));
  }

  static _SettingsWorker? _shared;
  static const _ownerName = 'dev.adele.global-settings-owner';

  static _SettingsWorker acquire() {
    if (RootIsolateToken.instance == null) {
      throw StateError(
        'Settings owners must be created on the Flutter root isolate.',
      );
    }
    final previous = _shared;
    final worker = previous == null || previous._stopping
        ? _shared = _SettingsWorker(previous?._exited.future)
        : previous;
    worker._leases++;
    return worker;
  }

  final _ready = Completer<SendPort>();
  final _exited = Completer<void>();
  final _requests = <int, Completer<Object?>>{};
  final _mutationEpochs = <int, int>{};
  final _recordObservers = _RecordChangeObservers();
  final _savedRecords = _SavedRecordAuthorities();
  ReceivePort? _events;
  Object? _failure;
  StackTrace? _failureStack;
  int _leases = 0;
  int nextOwner = 0;
  int _nextRequest = 0;
  bool _stopping = false;
  Future<void> _workflows = Future<void>.value();

  // A workflow reserves admission, not a native document or another writer.
  // Its individual TOML requests still execute on the existing worker. Keeping
  // this gate shared across owners prevents ordinary CRUD/reloads interleaving
  // while a credential operation is awaiting the separate keyring queue.
  Future<T> exclusive<T>(Future<T> Function() operation) {
    final result = _workflows.then((_) => operation());
    _workflows = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> _start(Future<void>? predecessor) async {
    try {
      if (predecessor != null) await predecessor;
      final events = _events = ReceivePort();
      // Another Flutter engine has its own root-isolate statics. It must route
      // through the application owner, not spawn an independent process writer.
      if (!IsolateNameServer.registerPortWithName(
        events.sendPort,
        _ownerName,
      )) {
        throw StateError('Another root isolate already owns global settings.');
      }
      events.listen(_onEvent);
      await Isolate.spawn(
        _settingsWorkerMain,
        events.sendPort,
        debugName: 'adele-global-settings',
        onError: events.sendPort,
        onExit: events.sendPort,
      );
    } on Object catch (error, stack) {
      _fail(error, stack);
      _finish();
    }
  }

  void _onEvent(Object? event) {
    switch (event) {
      case SendPort():
        _ready.complete(event);
      case (final int marker, final int epoch, final SendPort acknowledge):
        // The writer waits for this root-visible fence before touching storage.
        // A completed worker postcheck alone cannot protect later root awaits.
        _observeMutation(marker, epoch);
        acknowledge.send(null);
      case (final int owner, final int revision):
        _savedRecords.retireWhere(
          (a) => a.owner == owner && a.revision == revision,
        );
      case (
        final int id,
        final Object? value,
        final Object? error,
        final StackTrace? stack,
      ):
        final pending = _requests.remove(id);
        if (error != null) {
          pending?.completeError(error, stack);
        } else {
          pending?.complete(value);
        }
      case [final String error, final String stack]:
        _fail(RemoteError(error, stack), StackTrace.fromString(stack));
      case null:
        if (!_stopping || _requests.isNotEmpty || !_ready.isCompleted) {
          _fail(
            StateError('The settings worker exited unexpectedly.'),
            StackTrace.current,
          );
        }
        _finish();
    }
  }

  void _observeMutation(int marker, int epoch) {
    _mutationEpochs[marker] = epoch;
    _savedRecords.retireWhere((a) => a.marker == marker);
  }

  void _fail(Object error, StackTrace stack) {
    _failure ??= error;
    _failureStack ??= stack;
    _savedRecords.retireWhere((_) => true);
    if (!_ready.isCompleted) _ready.completeError(error, stack);
    for (final pending in _requests.values) {
      pending.completeError(error, stack);
    }
    _requests.clear();
  }

  void _finish() {
    if (IsolateNameServer.lookupPortByName(_ownerName) == _events?.sendPort) {
      IsolateNameServer.removePortNameMapping(_ownerName);
    }
    _events?.close();
    if (!_exited.isCompleted) _exited.complete();
  }

  Future<Object?> request(_Request request) =>
      exclusive(() => _request(request));

  Future<Object?> _request(_Request request) async {
    final port = await _ready.future;
    if (_failure case final failure?) {
      Error.throwWithStackTrace(failure, _failureStack!);
    }
    final id = _nextRequest++;
    final pending = Completer<Object?>();
    _requests[id] = pending;
    try {
      port.send((id, request));
    } on Object {
      _requests.remove(id);
      rethrow;
    }
    return pending.future;
  }

  Future<void> release(int owner) async {
    try {
      await request(_Request(owner: owner, operation: _Operation.release));
    } on Object {
      // Worker failure has already settled admitted operations. Still release
      // the lease and await its exit; close must not strand the shared owner.
    }
    if (--_leases != 0) return;
    _stopping = true;
    try {
      final port = await _ready.future;
      if (_failure == null) port.send(null);
    } on Object {
      // Startup failure also completes _exited.
    }
    await _exited.future;
  }
}

final class _SettingsOwner {
  _SettingsOwner(_Request request, this.mutationEpochs, this.mutationUpdates)
    : owner = request.owner,
      store = GlobalSettingsStore(
        store: ConfigurationStore(request.roots!),
        catalog: request.catalog!,
      ) {
    records = ConfigurationRecordStore(
      store: store.store,
      catalog: request.records!,
    );
  }

  final int owner;
  final GlobalSettingsStore store;
  late final ConfigurationRecordStore records;
  GlobalSettingsSnapshot? baseline;
  int revision = 0;
  final recordBaselines =
      <
        (RecordCollectionId, ConfigurationRecordId),
        (int, ConfigurationRecordSnapshot, (int, int)?)
      >{};
  int recordRevision = 0;
  final Map<String, (int, int)> mutationEpochs;
  final SendPort mutationUpdates;
  final startupBatches = <int, _StartupBatch>{};
  int startupRevision = 0;
  // Only for the remainder of one local Attach workflow, never installed in a
  // capture or published as a Settings edit revision. The serial gate spans it.
  ({
    int receipt,
    _CapturedStartupRecord original,
    RecordCredentialSlotId slot,
    _CapturedStartupRecord saved,
  })?
  attachment;
  int attachmentRevision = 0;

  String _recordPath(RecordCollectionId collection, String fileName) {
    var directory = File(
      store.store
          .recordFile(collectionId: collection.value, fileName: fileName)
          .filePath,
    ).absolute.parent;
    final suffix = [fileName];
    // Roots may be symlinked. Resolve afresh, never cache an alias that can be
    // retargeted. A pre-create attempt must not create missing directories.
    while (!directory.existsSync()) {
      final parent = directory.parent;
      if (parent.path == directory.path) {
        throw const FileSystemException(
          'Record directory identity is unavailable.',
        );
      }
      suffix.insert(
        0,
        directory.uri.pathSegments.where((part) => part.isNotEmpty).last,
      );
      directory = parent;
    }
    return Directory(
      directory.resolveSymbolicLinksSync(),
    ).uri.resolveUri(Uri(pathSegments: suffix)).toFilePath();
  }

  (int, int) _recordMutation(String path) =>
      mutationEpochs.putIfAbsent(path, () => (mutationEpochs.length, 0));

  Future<void> _mutating(
    RecordCollectionId collection,
    String fileName, {
    SendPort? writeGate,
  }) async {
    final path = _recordPath(collection, fileName);
    final previous = _recordMutation(path);
    final next = (previous.$1, previous.$2 + 1);
    final acknowledged = ReceivePort();
    try {
      (writeGate ?? mutationUpdates).send((
        next.$1,
        next.$2,
        acknowledged.sendPort,
      ));
      final refusal = await acknowledged.first;
      if (refusal is RecordCredentialFailureKind) {
        throw RecordCredentialFailure(refusal);
      }
      mutationEpochs[path] = next;
    } finally {
      acknowledged.close();
    }
  }

  Future<Object?> apply(_Request request) async {
    switch (request.operation) {
      case _Operation.loadRecordProjection:
        final slots = request.startupCredentialSlots!;
        final managed = request.managedSlots!;
        final types = {
          for (final id in request.startupRecordTypes!)
            id: records.catalog.definition(id),
        };
        final collections =
            types.values.map((type) => type.collection).toSet().toList()
              ..sort((a, b) => a.value.compareTo(b.value));
        final projected = <ConfigurationRecordSnapshot>[];
        final diagnostics = <RecordDiagnosticView>[];
        for (final collection in collections) {
          final loaded = await records.enumerate(
            collection,
            captureStartupIdentity: {
              ...slots.keys,
              ...managed.keys,
            }.any((id) => types[id]?.collection == collection),
          );
          projected.addAll(
            loaded.records.where(
              (record) => identical(types[record.type.id], record.type),
            ),
          );
          diagnostics.addAll(loaded.diagnostics.map(_recordDiagnostic));
        }
        projected.sort((a, b) {
          final collection = a.collection.value.compareTo(b.collection.value);
          if (collection != 0) return collection;
          final type = a.type.id.value.compareTo(b.type.id.value);
          return type != 0 ? type : a.id.value.compareTo(b.id.value);
        });
        final batch = slots.isEmpty && managed.isEmpty
            ? null
            : ++startupRevision;
        final result = _StartupRecordValues(projected, diagnostics, batch);
        if (batch != null) {
          final captured =
              <
                (RecordCollectionId, ConfigurationRecordId),
                _CapturedStartupRecord
              >{};
          for (final record in projected) {
            if (!slots.containsKey(record.type.id) &&
                !managed.containsKey(record.type.id)) {
              continue;
            }
            final path = _recordPath(record.collection, record.fileName);
            final epoch = _recordMutation(path);
            captured[(record.collection, record.id)] = _CapturedStartupRecord(
              record,
              path,
              epoch,
            );
            if (managed.containsKey(record.type.id)) {
              result.managedTargets[(
                record.collection,
                record.type.id,
                record.id,
              )] = (
                fileName: record.fileName,
                epoch: epoch,
              );
            }
          }
          startupBatches[batch] = _StartupBatch(slots, managed, captured);
        }
        return result;
      case _Operation.releaseStartupRecords:
        startupBatches.remove(request.startupBatch);
        return null;
      case _Operation.releaseAttachment:
        if (attachment?.receipt == request.attachment) attachment = null;
        return null;
      case _Operation.inspectStartupCredential:
        final captured = await _captured(
          request,
          RecordCredentialKind.secretText,
        );
        final record = captured.record;
        return _CredentialValues(
          record.type.owner.value,
          record.credentials[request.credentialSlot],
          captured.mutation,
        );
      case _Operation.loadRecords:
        recordBaselines.removeWhere((key, _) => key.$1 == request.collection);
        final loaded = await records.enumerate(request.collection!);
        return _RecordCollectionValues(
          loaded.records.map(_publishRecord).toList(),
          loaded.diagnostics.map(_recordDiagnostic).toList(),
        );
      case _Operation.createRecord:
        final type = records.catalog.definition(request.recordType!);
        var fenced = false;
        try {
          return _publishRecord(
            await records.create(
              type.id,
              request.recordId!,
              request.recordValues!,
              beforeWrite: (fileName) async {
                await _mutating(type.collection, fileName);
                fenced = true;
              },
            ),
          );
        } on Object {
          if (fenced) {
            _retireRecord((type.collection, request.recordId!));
          }
          rethrow;
        }
      case _Operation.updateRecord:
      case _Operation.deleteRecord:
      case _Operation.inspectCredential:
      case _Operation.inspectReservedCredential:
      case _Operation.beginCredentialMutation:
      case _Operation.setCredentialReference:
      case _Operation.refreshRecord:
        if (request.startupBatch != null) return _capturedManaged(request);
        final key = (request.collection!, request.recordId!);
        final current = recordBaselines[key];
        final ordinaryEdit =
            request.operation == _Operation.updateRecord ||
            request.operation == _Operation.deleteRecord;
        // A different owner can change the association and return to identical
        // bytes without advancing this Settings owner's ordinary revision.
        if (current == null ||
            current.$1 != request.revision ||
            current.$2.type.id != request.recordType ||
            ordinaryEdit &&
                current.$3 != null &&
                mutationEpochs[_recordPath(key.$1, current.$2.fileName)] !=
                    current.$3) {
          // Reject an old request without retiring a newer successful revision.
          throw ConfigurationConflictException(
            store.store
                .recordFile(
                  collectionId: key.$1.value,
                  fileName: request.observedFileName!,
                )
                .filePath,
          );
        }
        final expected = current.$2;
        if (request.credentialSlot case final slot?) {
          if (!expected.type.credentialSlots.any(
            (entry) => entry.id == slot && entry.kind == request.credentialKind,
          )) {
            throw const RecordCredentialFailure(
              RecordCredentialFailureKind.invalidSlot,
            );
          }
        }
        if (request.operation == _Operation.updateRecord) {
          _validateRecordValues(
            expected.type,
            expected.id,
            request.recordValues!,
          );
        }
        try {
          if (request.operation == _Operation.inspectReservedCredential) {
            await records.validateReservationCurrent(expected);
            return _CredentialValues(
              expected.type.owner.value,
              expected.credentials[request.credentialSlot!],
              _recordMutation(
                _recordPath(expected.collection, expected.fileName),
              ),
            );
          }
          if (request.operation == _Operation.inspectCredential ||
              request.operation == _Operation.beginCredentialMutation) {
            await records.validateCurrent(expected);
            if (request.operation == _Operation.beginCredentialMutation) {
              await _mutating(expected.collection, expected.fileName);
            }
            return _CredentialValues(
              expected.type.owner.value,
              expected.credentials[request.credentialSlot!],
            );
          }
          if (request.operation != _Operation.refreshRecord) {
            await records.validateCurrent(expected);
            if (request.operation == _Operation.deleteRecord) {
              expected.requireNoCredentialEntries();
            }
            await _mutating(expected.collection, expected.fileName);
          }
          if (request.operation == _Operation.setCredentialReference) {
            return _publishRecord(
              await records.setCredentialReference(
                expected,
                request.credentialSlot!,
                request.credentialReference,
              ),
            );
          }
          if (request.operation == _Operation.refreshRecord) {
            return _publishRecord(await records.validateCurrent(expected));
          }
          if (request.operation == _Operation.deleteRecord) {
            await records.delete(expected);
            _retireRecord(key);
            return null;
          }
          return _publishRecord(
            await records.update(expected, request.recordValues!),
          );
        } on InvalidRecordValue {
          // R1 also validates edits, including document shape, before writing.
          rethrow;
        } on ConfigurationRecordCredentialsPresent {
          // A deletion guard is a known prewrite failure, not a lost baseline.
          rethrow;
        } on Object {
          // An unconfirmed transaction can have persisted. Only Reload may
          // establish a usable baseline after a conflict or uncertain failure.
          _retireRecord(key);
          rethrow;
        }
      case _Operation.load:
      case _Operation.save:
      case _Operation.reset:
        return _applySettings(request);
      case _Operation.release:
        throw StateError('Release must remove the owner.');
    }
  }

  _RecordValues _publishRecord(ConfigurationRecordSnapshot record) {
    final revision = ++recordRevision;
    final key = (record.collection, record.id);
    _retireRecord(key);
    (int, int)? mutation;
    if (record.type.credentialSlots.any((slot) => slot.presentation != null)) {
      try {
        mutation = _recordMutation(
          _recordPath(record.collection, record.fileName),
        );
      } on FileSystemException {
        // Ordinary CRUD does not depend on establishing a presentation fence.
      }
    }
    recordBaselines[key] = (revision, record, mutation);
    return _RecordValues(revision, record, mutation);
  }

  void _retireRecord((RecordCollectionId, ConfigurationRecordId) key) {
    final previous = recordBaselines.remove(key);
    if (previous != null &&
        previous.$2.type.credentialSlots.any(
          (slot) => slot.presentation != null,
        )) {
      mutationUpdates.send((owner, previous.$1));
    }
  }

  Future<_CapturedStartupRecord> _captured(
    _Request request,
    RecordCredentialKind kind,
  ) async {
    const stale = AdeleCredentialFailure(
      AdeleCredentialFailureKind.staleConfiguration,
    );
    final batch = startupBatches[request.startupBatch];
    if (batch == null) throw stale;
    final slots = kind == RecordCredentialKind.managed
        ? batch.managedSlots
        : batch.slots;
    final key = (request.collection!, request.recordId!);
    final original = batch.records[key];
    if (original == null ||
        original.record.type.id != request.recordType ||
        !(slots[request.recordType]?.contains(request.credentialSlot) ??
            false) ||
        !original.record.type.credentialSlots.any(
          (s) => s.id == request.credentialSlot && s.kind == kind,
        )) {
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.notAuthorized,
      );
    }
    // A successful Attach may finish its native create using only its own
    // acknowledged write, within the same local workflow. Other operations,
    // including every later read from this capture, use the original snapshot.
    final receipt = request.attachment;
    final continuation = attachment;
    if (receipt != null &&
        (continuation == null ||
            continuation.receipt != receipt ||
            !identical(continuation.original, original) ||
            continuation.slot != request.credentialSlot)) {
      throw stale;
    }
    final captured = receipt == null ? original : continuation!.saved;
    final record = captured.record;
    if ((receipt == null && batch.stale.contains(key)) ||
        mutationEpochs[captured.path] != captured.mutation) {
      batch.stale.add(key);
      throw stale;
    }
    void checkLocation() {
      if (_recordPath(record.collection, record.fileName) != captured.path) {
        throw ConfigurationConflictException(captured.path);
      }
    }

    try {
      checkLocation();
      if (receipt == null) {
        await records.validateStartupCurrent(record);
      } else {
        await records.validateReservationCurrent(record);
      }
      checkLocation();
      return captured;
    } on ConfigurationStartupIdentityUnavailable {
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.storageUnavailable,
      );
    } on Object catch (error) {
      if (error is ConfigurationConflictException ||
          error is ConfigurationRecordFormatException ||
          error is ConfigurationSymlinkException) {
        batch.stale.add(key);
        throw stale;
      }
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.credentialAccessFailed,
      );
    }
  }

  Future<Object?> _capturedManaged(_Request request) async {
    final captured = await _captured(request, RecordCredentialKind.managed);
    final record = captured.record;
    final slot = request.credentialSlot!;
    if (request.operation == _Operation.inspectReservedCredential) {
      return _CredentialValues(
        record.type.owner.value,
        record.credentials[slot],
        captured.mutation,
      );
    }
    if (request.operation != _Operation.setCredentialReference ||
        request.attachment != null ||
        request.writeGate == null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.invalidSlot,
      );
    }
    final saved = await records.setCredentialReference(
      record,
      slot,
      request.credentialReference,
      beforeWrite: () async {
        await _captured(request, RecordCredentialKind.managed);
        await _mutating(
          record.collection,
          record.fileName,
          writeGate: request.writeGate,
        );
        _retireRecord((record.collection, record.id));
      },
    );
    if (request.credentialReference == null) return null;
    // Pin the just-written file before any OS preflight. Failure may have left
    // an attached reference, but cannot authorize following a newer baseline.
    await records.validateReservationCurrent(saved);
    final epoch = _recordMutation(captured.path);
    final receipt = ++attachmentRevision;
    attachment = (
      receipt: receipt,
      original: captured,
      slot: slot,
      saved: _CapturedStartupRecord(saved, captured.path, epoch),
    );
    return (receipt, epoch);
  }

  void _validateRecordValues(
    RecordTypeDefinition type,
    ConfigurationRecordId id,
    Map<String, Object?> values,
  ) {
    final known = {for (final field in type.fields) field.id.value};
    for (final key in values.keys) {
      if (!known.contains(key)) {
        throw ConfigurationRecordFormatException(
          type.collection,
          id,
          'Cannot edit undeclared field "$key".',
        );
      }
    }
    type.validate(id, values);
  }

  _Values _applySettings(_Request request) {
    final GlobalSettingsSnapshot saved;
    if (request.operation == _Operation.load) {
      baseline = null;
      revision++;
      saved = store.load();
    } else {
      final expected = baseline;
      if (expected == null || request.revision != revision) {
        throw ConfigurationConflictException(store.store.filePath);
      }
      final edited = request.operation == _Operation.save
          ? expected.setOverride(request.setting!, request.value)
          : expected.resetOverride(request.setting!);
      saved = store.save(edited);
      revision++;
    }
    baseline = saved;
    final values = <SettingId, ResolvedSetting<Object>>{};
    final failures = <SettingId, Object>{};
    for (final definition in store.catalog.definitions) {
      try {
        values[definition.id] = saved.resolve<Object>(definition.id);
      } on Object catch (error) {
        failures[definition.id] = error;
      }
    }
    return _Values(revision, values, failures);
  }
}

final class _StartupBatch {
  _StartupBatch(this.slots, this.managedSlots, this.records);

  final Map<RecordTypeId, List<RecordCredentialSlotId>> slots;
  final Map<RecordTypeId, List<RecordCredentialSlotId>> managedSlots;
  final Set<(RecordCollectionId, ConfigurationRecordId)> stale = {};
  final Map<(RecordCollectionId, ConfigurationRecordId), _CapturedStartupRecord>
  records;
}

final class _CapturedStartupRecord {
  const _CapturedStartupRecord(this.record, this.path, this.mutation);

  final ConfigurationRecordSnapshot record;
  final String path;
  final (int, int) mutation;
}

Future<void> _settingsWorkerMain(SendPort reply) async {
  final requests = ReceivePort();
  final owners = <int, _SettingsOwner>{};
  final mutationEpochs = <String, (int, int)>{};
  reply.send(requests.sendPort);
  // Await the entire operation across all owners, including asynchronous scans.
  // An async listen callback would admit overlapping record and scalar work.
  await for (final message in requests) {
    if (message == null) {
      requests.close();
      return;
    }
    final (id, request) = message as (int, _Request);
    try {
      final Object? result;
      if (request.operation == _Operation.release) {
        owners.remove(request.owner);
        result = null;
      } else {
        result = await owners
            .putIfAbsent(
              request.owner,
              () => _SettingsOwner(request, mutationEpochs, reply),
            )
            .apply(request);
      }
      reply.send((id, result, null, null));
    } on Object catch (error, stack) {
      reply.send((id, null, error, stack));
    }
  }
}
