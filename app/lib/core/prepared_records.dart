import 'package:adele_plugin_backend_support/adele_backend_records.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

/// App-private seam keeping Flutter's Settings worker out of the runtime graph.
/// Implementations accept only their own genuine worker captures, never a copied
/// presentation view. No native persistence authority crosses this interface.
abstract interface class StartupCredentialReader {
  /// Captures fresh values and private slot authority together on the existing
  /// Settings worker. This cannot upgrade a nonsecret observation or copied map.
  Future<StartupRecordsView> captureCurrentConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  );

  Future<String> readStartupCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required void Function() validateGeneration,
  });

  Future<void> releaseStartupRecords(StartupRecordsView snapshot);
}

/// Only a genuine handle-bound capture may select a managed association. The
/// dispatcher owns its connection and handle table; the association owner
/// retains the actual worker baseline, protected evidence and reservation.
abstract interface class CapturedManagedCredentialReader {
  /// An independent worker observation containing only managed slot authority,
  /// not a copy or upgrade of the ordinary startup records/manual-read scope.
  Future<StartupRecordsView> captureStartupManagedConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  );

  Future<CapturedManagedObservation> observeManagedCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required bool reconcile,
    required void Function() validateGeneration,
  });
}

abstract interface class CapturedManagedObservation {
  String get state;
  String? get payload;
  void validatePublication();
  Future<void> attach(String payload);
  Future<void> establish(String payload);
  Future<void> forget();
  Future<CapturedManagedReservation> beginMutation();
  Future<CapturedManagedReservation> beginRecovery();
}

abstract interface class CapturedManagedReservation {
  String? get retainedPayload;
  void validatePublication();
  Future<void> commit(String payload);
  Future<void> confirmNoEffect();
  Future<void> abandon();
}

/// App-private fresh observation seam; it carries no credential authority.
typedef CurrentRecordsLoader =
    Future<StartupRecordsView> Function(
      PreparedPluginCatalog catalog,
      PreparedPluginInstallation installation,
    );

/// An immutable, exact-installation projection, never an edit baseline.
/// Live observations reuse this validated data view without a startup authority
/// batch; constructing a view alone never grants credential access.
final class StartupRecordsView {
  factory StartupRecordsView.fromProjection(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation, {
    required List<Map<String, Object?>> records,
    Iterable<RecordDiagnosticView> diagnostics = const [],
  }) {
    if (!catalog.installations.any((entry) => identical(entry, installation))) {
      throw ArgumentError(
        'Records belong to another prepared catalog snapshot.',
      );
    }
    final definitions = {
      for (final definition
          in installation.recordsSchema?.definitions ??
              const <RecordTypeDefinition>[])
        if (definition.owner == installation.metadata.id &&
            installation.backendConsumedRecordTypes.contains(definition.id))
          definition.id.value: definition,
    };
    final copied = adeleCopyBackendRecords(records).toList();
    for (final record in copied) {
      final definition = definitions[record['type']];
      if (definition == null ||
          definition.collection.value != record['collection']) {
        throw const FormatException(
          'Startup record type is not opted in by this installation.',
        );
      }
      final values = record['values']! as Map<String, Object>;
      final known = {for (final field in definition.fields) field.id.value};
      if (values.keys.any((key) => !known.contains(key))) {
        throw const FormatException(
          'Startup record contains undeclared fields.',
        );
      }
      definition.validate(
        ConfigurationRecordId(record['id']! as String),
        values,
      );
    }
    copied.sort((a, b) {
      for (final key in ['collection', 'type', 'id']) {
        final order = (a[key]! as String).compareTo(b[key]! as String);
        if (order != 0) return order;
      }
      return 0;
    });
    return StartupRecordsView._(
      catalog,
      installation,
      List.unmodifiable(copied),
      List.unmodifiable(diagnostics),
    );
  }

  const StartupRecordsView._(
    this._catalog,
    this._installation,
    this.records,
    this.diagnostics,
  );

  final PreparedPluginCatalog _catalog;
  final PreparedPluginInstallation _installation;
  final List<Map<String, Object>> records;

  /// Attributable host diagnostics; never part of the backend payload.
  final List<RecordDiagnosticView> diagnostics;

  List<Map<String, Object>> recordsForInstallation(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) {
    if (!identical(catalog, _catalog) ||
        !identical(installation, _installation)) {
      throw ArgumentError('Records belong to another prepared installation.');
    }
    return records;
  }
}

/// App-side diagnostic data, without a native document or original exception.
final class RecordDiagnosticView {
  const RecordDiagnosticView({
    required this.collection,
    required this.fileName,
    required this.recordId,
    required this.message,
  });

  final RecordCollectionId collection;
  final String fileName;
  final ConfigurationRecordId? recordId;
  final String message;
}
