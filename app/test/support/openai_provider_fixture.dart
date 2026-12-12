import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/backend_local_state_host.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_records.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_plugin_backend_support/backend_local_state.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import 'backend_test_sdk.dart';

const openaiId = 'dev.adele.openai';
const openaiRecordType = 'dev.adele.openai.api-key';
const openaiSiwcType = 'dev.adele.openai.siwc';
const openaiCatalogId = 'dev.adele.openai.model-catalog';
const openaiConfigurationService = 'dev.adele.openai.configuration';

/// Author the same record and protected association that Settings would save.
/// Publishing a configured provider does not itself require a credential.
Future<RecordView> createOpenaiApiKeyRecord(
  GlobalSettingsService settings,
  RecordCredentialService associations, {
  required String id,
  required String name,
  required String endpoint,
  required String? apiKey,
}) async {
  final record = await settings.createRecord(
    RecordTypeId(openaiRecordType),
    ConfigurationRecordId(id),
    {'display-name': name, 'endpoint': endpoint},
  );
  if (apiKey == null) return record;
  return (await associations.attach(
    record,
    RecordCredentialSlotId('api-key'),
    CredentialSecret(apiKey),
  )).record;
}

/// Save one API-key record before startup. The running backend gets a fresh
/// Settings owner for its exact catalog and reads the saved association.
Future<ProviderStorage> configureOpenaiApiKeyFixture({
  required ApplicationPluginBootstrap bootstrap,
  required Directory directory,
  required Directory installations,
  required String recordId,
  required String endpoint,
  required String apiKey,
}) async {
  final roots = PlatformStorageRoots(
    operatingSystem: Platform.operatingSystem,
    configurationRoot: '${directory.path}/config',
    localStateRoot: '${directory.path}/state',
    localDataRoot: '${directory.path}/data',
    cacheRoot: '${directory.path}/cache',
  );
  GlobalSettingsService settingsFor(PreparedPluginCatalog catalog) =>
      GlobalSettingsService(
        catalog: catalog.settings,
        records: catalog.records,
        roots: roots,
      );
  final catalog = await PreparedPluginCatalog.discover(installations.path);
  expect(catalog.issues, isEmpty);
  final storage = ProviderStorage();
  final credentials = CredentialService(storage);
  addTearDown(credentials.close);
  final writer = settingsFor(catalog);
  final author = RecordCredentialService(
    settings: writer,
    credentials: credentials,
  );
  try {
    await createOpenaiApiKeyRecord(
      writer,
      author,
      id: recordId,
      name: 'Fixture OpenAI',
      endpoint: endpoint,
      apiKey: apiKey,
    );
  } finally {
    await author.close();
    await writer.close();
  }
  expect(storage.values.length, 1);
  storage.clearCalls();

  GlobalSettingsService? reader;
  RecordCredentialService? associations;
  bootstrap.configureRecordsLoader((catalog, installation) {
    final settings = reader ??= settingsFor(catalog);
    associations ??= RecordCredentialService(
      settings: settings,
      credentials: credentials,
    );
    return settings.loadStartupRecords(catalog, installation);
  });
  bootstrap.configureCredentialAssociations(() => associations!);
  addTearDown(() async {
    await bootstrap.close();
    await associations?.close();
    await reader?.close();
  });
  return storage;
}

/// A fresh host and stock OpenAI backend per suite. Each suite compiles its
/// own independent observer or consumer alongside them.
final class PreparedOpenaiProvider {
  PreparedOpenaiProvider(this.repository);

  final Directory repository;
  late final _sdk = backendTestSdk();
  String get runtime => _sdk.aotRuntime;
  late final Directory _artifacts;
  late final File host;
  late final File openai;

  Future<void> prepare({
    String entrypoint =
        'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
  }) async {
    _artifacts = await Directory.systemTemp.createTemp(
      'adele-openai-record-aot-',
    );
    addTearDown(() => _artifacts.delete(recursive: true));
    host = await compileBackend(
      'packages/plugin_backend_host/bin/adele_backend_host.dart',
      'host.aot',
    );
    openai = await compileBackend(entrypoint, 'openai.aot');
  }

  Future<File> compileBackend(String entrypoint, String name) async {
    final artifact = File('${_artifacts.path}/$name');
    await compileAotSnapshot(
      dartExecutable: _sdk.dart,
      workingDirectory: repository,
      entrypoint: entrypoint,
      artifact: artifact,
      stage: 'openai-record-startup-integration',
    );
    return artifact;
  }

  Future<OpenaiProviderFixture> prepareFixture({
    Future<void> Function(String installationRoot)? installConsumer,
    List<int>? frontend,
  }) async {
    final temporary = await Directory.systemTemp.createTemp(
      'adele-configured-openai-',
    );
    addTearDown(() => temporary.delete(recursive: true));
    final fixture = OpenaiProviderFixture(temporary, runtime, host.path);
    addTearDown(fixture.close);
    await fixture.startServers(separatePersonal: installConsumer != null);
    if (installConsumer != null) {
      await installConsumer(fixture.installationRoot);
    }
    final installation = await Directory(
      '${fixture.installationRoot}/openai',
    ).create(recursive: true);
    await openai.copy('${installation.path}/backend.aot');
    await fixture.prepareRecords(repository, frontend: frontend);
    fixture.storage.clearCalls();
    return fixture;
  }

  void applicationScenario(
    String name,
    Future<void> Function(
      ProviderSettings,
      OpenaiProviderFixture,
      List<ProviderReadGate>,
    )
    exercise, {
    int heldCaptures = 0,
    bool holdBeforeScan = false,
  }) {
    testWidgets(
      name,
      (tester) => tester.runAsync(() async {
        final fixture = await prepareFixture();
        final app = NativeAdeleRuntime(
          localStateRoot: () => fixture.roots.localStateRoot,
        );
        await fixture.withApplication(
          tester,
          app,
          (ui, gates) => exercise(ui, fixture, gates),
          gates: List.generate(heldCaptures, (_) => ProviderReadGate()),
          holdBeforeScan: holdBeforeScan,
        );
      }),
    );
  }
}

final class ProviderStorage implements CredentialStorageAdapter {
  final values = <CredentialReference, String>{};
  final calls = <String>[];
  final readReferences = <CredentialReference>[];
  ProviderReadGate? gate;
  ProviderReadGate? verifyNextWrite;
  String? verifyManagedState;
  CredentialReference? failureReference;
  Object? failure;
  Object? writeFailure;

  void clearCalls() {
    calls.clear();
    readReferences.clear();
  }

  @override
  Future<bool> contains(CredentialReference reference) async {
    calls.add('contains');
    return values.containsKey(reference);
  }

  @override
  Future<String?> read(CredentialReference reference) async {
    calls.add('read');
    readReferences.add(reference);
    final captured = values[reference];
    final pending = gate;
    if (pending != null) {
      gate = null;
      pending.entered.complete();
      await pending.resumed.future;
      pending.returned.complete();
    }
    if (reference == failureReference && failure != null) throw failure!;
    return captured;
  }

  @override
  Future<void> write(
    CredentialReference reference,
    CredentialSecret secret,
  ) async {
    calls.add('write');
    values[reference] = secret.reveal();
    if (verifyNextWrite case final next?) {
      if (verifyManagedState == null ||
          (jsonDecode(values[reference]!) as Map)['state'] ==
              verifyManagedState) {
        verifyNextWrite = null;
        verifyManagedState = null;
        gate = next;
      }
    }
    if (writeFailure != null) throw writeFailure!;
  }

  @override
  Future<void> delete(CredentialReference reference) async {
    calls.add('delete');
    values.remove(reference);
  }
}

final class ProviderReadGate {
  final entered = Completer<void>();
  final resumed = Completer<void>();
  final returned = Completer<void>();

  void release() {
    if (!resumed.isCompleted) resumed.complete();
  }
}

final class ProviderHttpGate {
  final entered = Completer<void>();
  final resumed = Completer<void>();

  void release() {
    if (!resumed.isCompleted) resumed.complete();
  }
}

/// Only delays admission or delivery of a genuine worker capture. Nothing holds
/// the Settings writer, fabricates a reply or substitutes for the AOT control.
final class _HeldCaptures
    implements StartupCredentialReader, CapturedManagedCredentialReader {
  _HeldCaptures(
    this.owner,
    List<ProviderReadGate> gates, {
    required this.beforeScan,
  }) : pending = [...gates];
  final RecordCredentialService owner;
  final List<ProviderReadGate> pending;
  final bool beforeScan;

  @override
  Future<StartupRecordsView> captureStartupManagedConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) => owner.captureStartupManagedConfiguration(catalog, installation);

  @override
  Future<CapturedManagedObservation> observeManagedCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required bool reconcile,
    required void Function() validateGeneration,
  }) => owner.observeManagedCredential(
    snapshot,
    collection: collection,
    recordType: recordType,
    recordId: recordId,
    slot: slot,
    reconcile: reconcile,
    validateGeneration: validateGeneration,
  );

  @override
  Future<StartupRecordsView> captureCurrentConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) async {
    Future<StartupRecordsView> read() =>
        owner.captureCurrentConfiguration(catalog, installation);
    if (pending.isEmpty) return read();
    final gate = pending.removeAt(0);
    final captured = beforeScan ? null : await read();
    gate.entered.complete();
    await gate.resumed.future;
    gate.returned.complete();
    return captured ?? await read();
  }

  @override
  Future<void> releaseStartupRecords(StartupRecordsView snapshot) =>
      owner.releaseStartupRecords(snapshot);

  @override
  Future<String> readStartupCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required void Function() validateGeneration,
  }) => owner.readStartupCredential(
    snapshot,
    collection: collection,
    recordType: recordType,
    recordId: recordId,
    slot: slot,
    validateGeneration: validateGeneration,
  );
}

final class ProviderSettings {
  ProviderSettings(this.tester);
  final WidgetTester tester;
  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> until(bool Function() ready, String reason) async {
    final clock = Stopwatch()..start();
    await tester.pump();
    while (!ready()) {
      if (clock.elapsed >= const Duration(seconds: 10)) {
        fail('Timed out waiting for $reason.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  bool enabled(String value) =>
      key(value).evaluate().isNotEmpty &&
      tester.widget<ButtonStyleButton>(key(value)).onPressed != null;

  Future<void> tap(Finder finder) async {
    // A focused field can still be scrolling the form to reveal its caret.
    // Wait before positioning the target; a zero-duration pump is not enough.
    final scroll = Scrollable.maybeOf(
      tester.element(finder),
      axis: Axis.vertical,
    );
    await until(
      () => scroll?.position.isScrollingNotifier.value != true,
      'scroll to settle before tapping $finder',
    );
    await tester.ensureVisible(finder);
    final target = finder.hitTestable();
    await until(() {
      if (target.evaluate().isEmpty) return false;
      final control = tester.widget(target);
      return control is! ButtonStyleButton || control.enabled;
    }, 'enabled, hit-testable $finder');
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> press(String action) => tap(key(action));

  Future<void> enter(String field, String value) async {
    await tester.ensureVisible(key(field));
    await tester.enterText(key(field), value);
    await tester.pump();
  }

  Future<void> section(String label) async {
    await press('settings-section');
    await tap(find.text(label).last);
    if (label == 'Providers') {
      await until(
        () => enabled('records-add-providers'),
        'Providers collection',
      );
    }
  }

  Future<void> open() async {
    await press('settings-button');
    await until(() => enabled('settings-reload'), 'Settings load');
    await section('Providers');
  }

  Future<void> dismiss() async {
    await tap(find.byTooltip('Close Settings'));
    await until(
      () => find.byType(GlobalSettingsDialog).evaluate().isEmpty,
      'Settings dismissal',
    );
  }

  Future<void> status(
    String id,
    String label, {
    String type = openaiRecordType,
  }) => until(
    () => find
        .descendant(
          of: key('record-apply-providers-$type-$id'),
          matching: find.text('Runtime application: $label'),
        )
        .evaluate()
        .isNotEmpty,
    '$id: $label',
  );

  Future<void> expand(String id) => tap(
    find
        .descendant(
          of: key('record-providers-$id'),
          matching: find.byType(ListTile),
        )
        .first,
  );

  Future<void> update(String id, String name, String endpoint) async {
    await press('record-edit-providers-$id');
    await enter('record-input-providers-$id-display-name', name);
    await enter('record-input-providers-$id-endpoint', endpoint);
    await press('record-save-providers-$id');
    await until(
      () => enabled('record-edit-providers-$id'),
      'save acknowledgement',
    );
  }

  Future<void> credential(String action, String id) async {
    await press('credential-$action-providers-$id-api-key');
    if (action != 'forget') {
      await until(
        () => enabled('records-reload-providers'),
        'credential $action',
      );
    }
  }
}

/// Per-case provider records, loopback traffic and Settings application state.
/// The owning suite supplies the installed backends, never shared live state.
final class OpenaiProviderFixture {
  OpenaiProviderFixture(this.directory, this.runtime, this.host);

  final Directory directory;
  final String runtime;
  final String host;
  final storage = ProviderStorage();
  final records = <String, RecordView>{};
  final references = <String, CredentialReference>{};
  final requests = <Map<String, Object?>>[];
  bool proposeReviewTool = false;
  final responseGates = <String, ProviderHttpGate>{};
  final catalogModels = <String, List<String>>{
    '/work/models': ['work-model'],
    '/personal/models': ['personal-model'],
  };
  int catalogStatus = HttpStatus.ok;
  Object? catalogBody;
  Completer<Socket>? pendingCatalogSocket;
  final _standaloneRegistry = CapabilityRegistry();
  CapabilityRegistry get registry => bootstrap.registry;
  final readers = <GlobalSettingsService>[];
  final backendAssociations = <RecordCredentialService>[];
  late final credentials = CredentialService(storage);
  late final PlatformStorageRoots roots;
  late final GlobalSettingsService settings;
  late final RecordCredentialService associations;
  late final HttpServer server;
  late final StreamSubscription<HttpRequest> serverSubscription;
  HttpServer? personalServer;
  StreamSubscription<HttpRequest>? personalServerSubscription;
  final startupArguments = <String, List<String>>{};
  int localStateLookups = 0;
  ApplicationPluginBootstrap? _bootstrap;

  ApplicationPluginBootstrap get bootstrap => _bootstrap!;
  InstalledBackendActivation get backend => bootstrap.backends.singleWhere(
    (entry) => entry.installation.metadata.id.value == openaiId,
  );
  PluginBackendConnection get connection => backend.connection!;
  String get origin => 'http://${server.address.address}:${server.port}';
  String? get personalOrigin => personalServer == null
      ? null
      : 'http://${personalServer!.address.address}:${personalServer!.port}';
  String get installationRoot => '${directory.path}/installations';

  CredentialReference reference(String id) => references[id]!;

  File providerFile(String fileName) =>
      File('${roots.configurationRoot}/providers/$fileName');
  File get workFile => providerFile('openai-work.toml');

  Future<void> startServers({required bool separatePersonal}) async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    void handle(HttpRequest request) {
      unawaited(() async {
        final rawBody = await utf8.decoder.bind(request).join();
        final body = request.method == 'GET' ? rawBody : jsonDecode(rawBody);
        requests.add({
          'method': request.method,
          'authority': request.headers.value(HttpHeaders.hostHeader),
          'path': request.uri.path,
          'query': request.uri.query,
          'authorization': request.headers.value(
            HttpHeaders.authorizationHeader,
          ),
          'account': request.headers.value('ChatGPT-Account-ID'),
          'accept': request.headers.value(HttpHeaders.acceptHeader),
          'body': body,
        });
        final response = request.response;
        final gate = responseGates.remove(request.uri.path);
        if (gate != null) {
          gate.entered.complete();
          await gate.resumed.future;
        }
        if (request.method == 'GET') {
          final pending = pendingCatalogSocket;
          if (pending != null) {
            pendingCatalogSocket = null;
            pending.complete(await response.detachSocket(writeHeaders: false));
            return;
          }
          response.statusCode = catalogStatus;
          response.headers.contentType = ContentType.json;
          response.write(
            jsonEncode(
              catalogBody ??
                  {
                    'object': 'list',
                    'data': [
                      for (final id in catalogModels[request.uri.path]!)
                        {
                          'object': 'model',
                          'id': id,
                          'created': 123,
                          'owned_by': 'test-work-key',
                        },
                    ],
                  },
            ),
          );
          await response.close();
          return;
        }
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        final propose =
            proposeReviewTool && request.uri.path == '/work/responses';
        if (propose) proposeReviewTool = false;
        for (final event in [
          if (propose)
            {
              'type': 'response.output_item.done',
              'item': {
                'type': 'function_call',
                'id': 'fc_review',
                'call_id': 'call_review',
                'status': 'completed',
                'name': 'review_probe',
                'arguments': '{}',
              },
            }
          else ...[
            {
              'type': 'response.output_text.delta',
              'item_id': 'message',
              'delta': request.uri.path,
            },
            {
              'type': 'response.output_item.done',
              'item': {
                'type': 'message',
                'id': 'message',
                'role': 'assistant',
                'status': 'completed',
                'content': [
                  {
                    'type': 'output_text',
                    'text': request.uri.path,
                    'annotations': <Object?>[],
                  },
                ],
              },
            },
          ],
          {
            'type': 'response.completed',
            'response': {'id': 'response', 'model': (body as Map)['model']},
          },
        ]) {
          response.write('data: ${jsonEncode(event)}\n\n');
        }
        await response.close();
      }());
    }

    serverSubscription = server.listen(handle);
    if (separatePersonal) {
      personalServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      personalServerSubscription = personalServer!.listen(handle);
    }
  }

  Future<void> prepareRecords(
    Directory repository, {
    String? workEndpoint,
    List<int>? frontend,
  }) async {
    final installation = Directory('$installationRoot/openai');
    if (frontend != null) {
      await File('${installation.path}/frontend.evc').writeAsBytes(frontend);
    }
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: installation,
      pluginId: openaiId,
      displayName: 'OpenAI',
      backend: true,
      frontend: frontend != null,
    );
    final catalog = await PreparedPluginCatalog.discover(installationRoot);
    expect(catalog.issues, isEmpty);
    roots = PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${directory.path}/config',
      localStateRoot: '${directory.path}/state',
      localDataRoot: '${directory.path}/data',
      cacheRoot: '${directory.path}/cache',
    );
    settings = GlobalSettingsService(
      catalog: catalog.settings,
      records: catalog.records,
      roots: roots,
    );
    associations = RecordCredentialService(
      settings: settings,
      credentials: credentials,
    );
    for (final id in ['work', 'personal']) {
      final endpointOrigin = id == 'personal'
          ? personalOrigin ?? origin
          : origin;
      records[id] = await createOpenaiApiKeyRecord(
        settings,
        associations,
        id: '$id-openai',
        name: id == 'work' ? 'OpenAI Work' : 'OpenAI Personal',
        endpoint: id == 'work' && workEndpoint != null
            ? workEndpoint
            : '$endpointOrigin/$id/responses',
        apiKey: 'test-$id-key',
      );
      references[id] = storage.values.entries
          .singleWhere(
            (entry) =>
                (jsonDecode(entry.value) as Map)['record'] == '$id-openai',
          )
          .key;
    }
  }

  Future<void> start() async {
    _bootstrap = ApplicationPluginBootstrap(
      _standaloneRegistry,
      ExtensionRegistry(),
      createInfrastructureServices: (connection) => {
        backendLocalStateServiceId: BackendLocalStateServiceDispatcher(
          BackendLocalStateHost(
            validateAccess: connection.validateInfrastructureContext,
            localStateRoot: () {
              localStateLookups++;
              return roots.localStateRoot;
            },
          ),
        ),
      },
      loadSettings: (catalog) async =>
          PreparedSettingsSnapshot.resolve(catalog),
      loadRecords: (catalog, installation) async {
        // P3a authority belongs to this exact discovered declaration snapshot.
        final reader = GlobalSettingsService(
          catalog: catalog.settings,
          records: catalog.records,
          roots: roots,
        );
        readers.add(reader);
        backendAssociations.add(
          RecordCredentialService(settings: reader, credentials: credentials),
        );
        return reader.loadStartupRecords(catalog, installation);
      },
      credentialAssociations: () => backendAssociations.last,
    );
    await bootstrap.start(
      installationRoot: installationRoot,
      dartaotruntimeExecutable: runtime,
      hostArtifactPath: host,
      startupArguments: startupArguments,
    );
    expect(bootstrap.state, ApplicationPluginState.ready);
    expect(
      bootstrap.backends.where(
        (entry) => entry.installation.metadata.id.value == openaiId,
      ),
      hasLength(1),
    );
    for (final backend in bootstrap.backends) {
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
  }

  Future<void> withApplication(
    WidgetTester tester,
    NativeAdeleRuntime app,
    Future<void> Function(ProviderSettings, List<ProviderReadGate>) exercise, {
    List<ProviderReadGate> gates = const [],
    bool holdBeforeScan = false,
  }) async {
    _bootstrap = app.plugins;
    late StartupCredentialReader reader;
    late Future<void> starting;
    try {
      await tester.binding.setSurfaceSize(const Size(1100, 1000));
      await tester.pumpWidget(
        AdeleApplication(
          createRuntime: () => app,
          // Only the simulated protected storage persists between app lifetimes.
          createCredentials: () => CredentialService(storage),
          createCredentialAssociations:
              ({required settings, required credentials}) {
                final owner = RecordCredentialService(
                  settings: settings,
                  credentials: credentials,
                );
                if (gates.isNotEmpty) {
                  reader = _HeldCaptures(
                    owner,
                    gates,
                    beforeScan: holdBeforeScan,
                  );
                }
                return owner;
              },
          configurationRoots: roots,
          bootstrapPlugins: (plugins) {
            if (gates.isNotEmpty) {
              plugins.configureCredentialAssociations(() => reader);
            }
            return starting = plugins.start(
              installationRoot: installationRoot,
              dartaotruntimeExecutable: runtime,
              hostArtifactPath: host,
              startupArguments: startupArguments,
            );
          },
        ),
      );
      await starting;
      for (final entry in bootstrap.backends) {
        expect(
          entry.state,
          InstalledBackendState.active,
          reason: '${entry.failure}',
        );
      }
      final ui = ProviderSettings(tester);
      await ui.open();
      await exercise(ui, gates);
      expect(tester.takeException(), isNull);
    } finally {
      for (final gate in gates) {
        gate.release();
      }
      if (bootstrap.state != ApplicationPluginState.closed) {
        await tester.binding.handleRequestAppExit();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await app.close();
      await tester.binding.setSurfaceSize(null);
    }
  }

  Future<Map<String, Object?>> refresh([
    String id = 'work-openai',
    String type = openaiRecordType,
  ]) async {
    final owner = backend;
    final captured = connection;
    final generation = captured.defaultConfigurationContext;
    final host = bootstrap.host!;
    final processId = host.processId;
    final calls = List<String>.of(storage.calls);
    final reads = List<CredentialReference>.of(storage.readReferences);
    final requestCount = requests.length;
    owner.validate();
    final result = Map<String, Object?>.from(
      await captured.requestRecordApply(
            owner.installation.backendRecordApplyHandlers.singleWhere(
              (handler) => handler.recordType.value == type,
            ),
            ConfigurationRecordId(id),
          )
          as Map,
    );
    expect(result.keys, unorderedEquals(['status', 'code', 'cleanupPending']));
    expect(
      result['status'],
      isIn(['applied', 'noChange', 'unavailable', 'failed']),
    );
    expect(result['code'], matches(RegExp(r'^[a-z]+(?:_[a-z]+)*$')));
    expect(result['cleanupPending'], isA<bool>());
    expectProviderRedacted(result);
    for (final forbidden in [
      directory.path,
      origin,
      'recordId',
      'captureHandle',
    ]) {
      expect(jsonEncode(result), isNot(contains(forbidden)));
    }
    expect(storage.calls, calls, reason: 'Refresh must not access the vault.');
    expect(storage.readReferences, reads);
    expect(
      requests,
      hasLength(requestCount),
      reason: 'Refresh must not use HTTP.',
    );
    expect(backend, same(owner));
    expect(connection, same(captured));
    expect(connection.defaultConfigurationContext, same(generation));
    expect(bootstrap.host, same(host));
    expect(host.processId, processId);
    expect(host.isClosed, isFalse);
    expect(owner.validate, returnsNormally);
    expect(connection.validateInfrastructureContext, returnsNormally);
    expect(
      captured.capabilityExposures.map((entry) => entry.serviceId),
      isNot(contains(openaiConfigurationService)),
    );
    return result;
  }

  ConfiguredBinding capture(String account) => captureRecord('$account-openai');

  ConfiguredBinding captureSiwc(String id) {
    final inference = registry.resolve(
      modelProviderCapability,
      providerId: ProviderId('$openaiSiwcType.$id'),
    );
    final catalog = backend.resolveAssociatedProvider(
      modelCatalogCapability,
      associatedWith: inference,
    );
    expect(catalog.provider.id.value, '$openaiSiwcType.model-catalog.$id');
    expect(
      backend.associationFor(catalog)!.isSameRegistration(inference),
      true,
    );
    return ConfiguredBinding(inference, catalog);
  }

  ConfiguredBinding captureRecord(String recordId) => ConfiguredBinding(
    registry.resolve(
      modelProviderCapability,
      providerId: ProviderId('$openaiRecordType.$recordId'),
    ),
    registry.resolve(
      modelCatalogCapability,
      providerId: ProviderId('$openaiCatalogId.$recordId'),
    ),
  );

  Future<void> restart() async {
    await bootstrap.close();
    storage.clearCalls();
    await start();
  }

  Future<void> expectRoutes(
    ConfiguredBinding binding,
    String path,
    String key,
    CredentialReference reference,
  ) async {
    final before = requests.length;
    final reads = storage.readReferences.length;
    final models = catalogModels.putIfAbsent(
      '/$path/models',
      () => ['$path-model'],
    );
    expectProviderCompleted(
      await binding.inferenceClient
          .invoke(providerRequest('same-model'))
          .toList(),
      '/$path/responses',
    );
    expect(
      (await binding.catalogClient.listModels()).models.map(
        (model) => model.modelId,
      ),
      models,
    );
    expect(requests.skip(before).map((request) => request['path']), [
      '/$path/responses',
      '/$path/models',
    ]);
    expect(
      requests
          .skip(before)
          .every((request) => request['authorization'] == 'Bearer $key'),
      isTrue,
    );
    expect(storage.readReferences.skip(reads), [reference, reference]);
  }

  Future<void> close() async {
    storage.gate?.release();
    for (final gate in responseGates.values) {
      gate.release();
    }
    await _bootstrap?.close();
    for (final coordinator in backendAssociations.reversed) {
      await coordinator.close();
    }
    for (final reader in readers.reversed) {
      await reader.close();
    }
    await associations.close();
    await settings.close();
    await credentials.close();
    await serverSubscription.cancel();
    await server.close(force: true);
    await personalServerSubscription?.cancel();
    await personalServer?.close(force: true);
  }
}

void expectCatalogAssociations(
  ApplicationPluginBootstrap bootstrap,
  CapabilityRegistry registry, {
  List<String> recordIds = const ['personal-openai', 'work-openai'],
}) {
  for (final id in recordIds) {
    final catalog = registry.resolve(
      modelCatalogCapability,
      providerId: ProviderId('$openaiCatalogId.$id'),
    );
    final inference = registry.resolve(
      modelProviderCapability,
      providerId: ProviderId('$openaiRecordType.$id'),
    );
    final owner = bootstrap.backendForProvider(catalog)!;
    expect(owner.installation.metadata.id, PluginId(openaiId));
    expect(bootstrap.backendForProvider(inference), same(owner));
    expect(
      owner.associationFor(catalog)!.isSameRegistration(inference),
      isTrue,
    );
    expect(owner.associationFor(inference), isNull);
  }
}

Map<String, Object?> refreshResult(
  String status,
  String code, {
  bool? cleanupPending,
}) => {
  'status': status,
  'code': code,
  'cleanupPending': cleanupPending ?? isA<bool>(),
};

final class ConfiguredBinding {
  ConfiguredBinding(this.inference, this.catalog)
    : inferenceClient = ModelProviderServiceClient(inference.streamChannel),
      catalogClient = ModelCatalogServiceClient(catalog.requestChannel);

  final ProviderBinding inference;
  final ProviderBinding catalog;
  final ModelProviderServiceClient inferenceClient;
  final ModelCatalogServiceClient catalogClient;

  void expectSame(ConfiguredBinding other) {
    expect(inference.isSameRegistration(other.inference), isTrue);
    expect(catalog.isSameRegistration(other.catalog), isTrue);
  }

  void expectReplacement(ConfiguredBinding other) {
    expect(inference.provider.id, other.inference.provider.id);
    expect(catalog.provider.id, other.catalog.provider.id);
    expect(inference.isSameRegistration(other.inference), isFalse);
    expect(catalog.isSameRegistration(other.catalog), isFalse);
  }

  Future<void> expectRetired(OpenaiProviderFixture fixture) async {
    final calls = List<String>.of(fixture.storage.calls);
    final requests = fixture.requests.length;
    for (final binding in [inference, catalog]) {
      expect(
        () => binding.requestChannel,
        throwsA(
          isA<ProviderUnavailable>().having((e) => e.stale, 'stale', isTrue),
        ),
      );
    }
    expect(
      () => fixture.backend.associationFor(catalog),
      throwsA(isA<ProviderUnavailable>()),
    );
    await expectLater(
      inferenceClient.invoke(providerRequest('old-route')).toList(),
      throwsA(isA<AdeleRemoteFailure>()),
    );
    await expectLater(
      catalogClient.listModels(),
      throwsA(isA<AdeleRemoteFailure>()),
    );
    expect(fixture.storage.calls, calls);
    expect(fixture.requests, hasLength(requests));
  }
}

void expectProviderRedacted(Object? value) {
  final text = '$value';
  for (final forbidden in [
    'test-work-key',
    'test-personal-key',
    'test-replacement-key',
    'test-third-key',
    'test-rotation-',
    'test-chatgpt-token',
    'test-chatgpt-refresh',
    'cred_',
    'native diagnostic',
    'AdeleCredentialFailure',
    'hostResponse',
    '"secret"',
    '"reference"',
  ]) {
    expect(
      text.contains(forbidden),
      isFalse,
      reason:
          'Credential detail escaped into a descriptor, payload, or failure.',
    );
  }
}

Map<String, String> configuredContexts(PluginBackendConnection connection) {
  final contexts = <String, String>{};
  for (final id in ['personal', 'work']) {
    final inference = connection.capabilityExposures.singleWhere(
      (entry) => entry.providerId == '$openaiRecordType.$id-openai',
    );
    final catalog = connection.capabilityExposures.singleWhere(
      (entry) => entry.providerId == '$openaiCatalogId.$id-openai',
    );
    expect(
      inference.configurationContext,
      matches(RegExp(r'^dynamic:[0-9]+$')),
    );
    expect(catalog.configurationContext, inference.configurationContext);
    contexts[id] = inference.configurationContext;
  }
  expect(contexts.values.toSet(), hasLength(contexts.length));
  return contexts;
}

ModelProviderRequest providerRequest(
  String model, {
  ModelReasoningEffort? reasoningEffort,
}) => ModelProviderRequest(
  model: model,
  reasoningEffort: reasoningEffort,
  instructions: 'Use only the exact capability binding.',
  input: [
    ModelProviderInput(
      kind: ModelProviderInputKind.message,
      message: ModelProviderMessage(
        role: ModelProviderMessageRole.user,
        content: [
          ModelProviderContent(
            kind: ModelProviderContentKind.text,
            text: 'Synthetic request',
          ),
        ],
      ),
      toolProposal: null,
      toolOutcome: null,
      itemId: null,
      nativeMetadata: null,
    ),
  ],
  tools: const [],
  toolChoice: ModelProviderToolChoice.none,
  maxOutputTokens: null,
  providerOptions: const {},
  nativeState: null,
  affinity: null,
  historicalReplay: const [],
);

void expectProviderCompleted(List<ModelProviderEvent> events, String path) {
  expect(
    events.where((event) => event.kind == ModelProviderEventKind.observation),
    isNotEmpty,
  );
  expect(
    events
        .where((event) => event.kind == ModelProviderEventKind.output)
        .single
        .output!
        .text,
    path,
  );
  expect(
    events.where((event) => event.kind == ModelProviderEventKind.terminal),
    hasLength(1),
  );
  expect(events.last.terminal!.settlement, ModelProviderSettlement.completed);
}
