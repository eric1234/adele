import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';

import '../../../tools/backend_artifacts.dart';
import 'backend_test_sdk.dart';
import 'git_worktree_fixture.dart';

const String openaiPluginId = 'dev.adele.openai';
const _recordType = '$openaiPluginId.api-key';
const _recordId = 'startup';

final Matcher staleProvider = isA<ProviderUnavailable>().having(
  (error) => error.stale,
  'stale',
  isTrue,
);

/// Compiled once per suite. Installations and running backends are never shared.
final class PreparedNormalTaskGit {
  PreparedNormalTaskGit(this.repositoryRoot);

  final Directory repositoryRoot;
  late final sdk = backendTestSdk();
  late final File hostArtifact;
  late final File gitArtifact;
  late final File _openaiArtifact;

  Future<void> prepare() async {
    final artifacts = await Directory.systemTemp.createTemp(
      'adele-normal-backends-',
    );
    addTearDown(() => artifacts.delete(recursive: true));
    hostArtifact = File.fromUri(artifacts.uri.resolve('host.aot'));
    gitArtifact = File.fromUri(artifacts.uri.resolve('git.aot'));
    _openaiArtifact = File.fromUri(artifacts.uri.resolve('openai.aot'));
    // Compile real artifacts once; startup only consumes their installed copies.
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: hostArtifact,
        stage: 'normal-bootstrap-host',
      ),
      (
        entrypoint: 'plugins/git/packages/backend/bin/git_backend.dart',
        artifact: gitArtifact,
        stage: 'normal-bootstrap-git',
      ),
      (
        entrypoint:
            'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
        artifact: _openaiArtifact,
        stage: 'normal-bootstrap-openai',
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repositoryRoot,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: target.stage,
      );
    }
  }

  Future<NormalTaskGitCase> createCase() async {
    final fixture = NormalTaskGitCase._(this);
    await fixture._prepare();
    return fixture;
  }
}

final class NormalTaskGitCase {
  NormalTaskGitCase._(this._suite);

  final PreparedNormalTaskGit _suite;
  late final Directory container;
  late final Directory installationRoot;
  late final AdeleRuntime runtime;
  late final PlatformStorageRoots _roots;
  late final String _endpoint;
  int _requests = 0;

  Future<void> _prepare() async {
    container = await Directory.systemTemp.createTemp('adele-normal-startup-');
    addTearDown(() => container.delete(recursive: true));
    installationRoot = await Directory(
      '${container.path}/installations',
    ).create();
    _roots = PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${container.path}/config',
      localStateRoot: '${container.path}/state',
      localDataRoot: '${container.path}/data',
      cacheRoot: '${container.path}/cache',
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      _requests++;
      request.response.statusCode = HttpStatus.internalServerError;
      await request.response.close();
    });
    _endpoint = 'http://${server.address.address}:${server.port}/v1/responses';
    final storage = _UnusedCredentialStorage();
    final credentials = CredentialService(storage);
    GlobalSettingsService? settings;
    RecordCredentialService? associations;
    addTearDown(() async {
      await associations?.close();
      await settings?.close();
      await credentials.close();
      await server.close(force: true);
      expect(
        _requests,
        0,
        reason: 'Advertising a provider must not make HTTP requests.',
      );
      expect(storage.calls, 0, reason: 'Startup must not access credentials.');
    });
    runtime = AdeleRuntime(
      ids: MonotonicProductIdSource(seed: 'normal'),
      localStateRoot: () => _roots.localStateRoot,
    );
    addTearDown(runtime.close);
    runtime.plugins.configureSettingsLoader(
      (catalog) => PreparedSettingsSnapshot.load(catalog, roots: _roots),
    );
    runtime.plugins.configureRecordsLoader((catalog, installation) {
      final reader = settings ??= GlobalSettingsService(
        catalog: catalog.settings,
        records: catalog.records,
        roots: _roots,
      );
      associations ??= RecordCredentialService(
        settings: reader,
        credentials: credentials,
      );
      return reader.loadStartupRecords(catalog, installation);
    });
    runtime.plugins.configureCredentialAssociations(() => associations!);
  }

  Future<void> installBackends({
    bool withProviderRecord = true,
    File? openaiArtifact,
  }) async {
    await install('10-git', gitPluginId, _suite.gitArtifact);
    await install(
      '30-openai',
      openaiPluginId,
      openaiArtifact ?? _suite._openaiArtifact,
    );
    if (withProviderRecord) await writeProviderRecord(_recordId);
  }

  Future<void> writeProviderRecord(String id, {String? endpoint}) async {
    final records = await Directory(
      '${_roots.configurationRoot}/providers',
    ).create(recursive: true);
    await File('${records.path}/$id.toml').writeAsString('''
recordVersion = 2
recordId = "$id"
recordType = "$_recordType"

[values]
display-name = "$id"
endpoint = "${endpoint ?? _endpoint}"
''');
  }

  Future<void> start() => runtime.plugins.start(
    installationRoot: installationRoot.path,
    dartaotruntimeExecutable: _suite.sdk.aotRuntime,
    hostArtifactPath: _suite.hostArtifact.path,
    startupArgumentsFile: '',
  );

  InstalledBackendActivation backend(String id) => runtime.plugins.backends
      .singleWhere((entry) => entry.installation.metadata.id.value == id);

  void expectBothActive() {
    expect(runtime.plugins.state, ApplicationPluginState.ready);
    expect(runtime.plugins.failure, isNull);
    expect(runtime.plugins.registry, same(runtime.registry));
    expect(runtime.plugins.host!.isClosed, isFalse);
    expect(runtime.plugins.catalog!.issues, isEmpty);
    for (final id in [gitPluginId, openaiPluginId]) {
      final InstalledBackendActivation entry = backend(id);
      expect(
        entry.state,
        InstalledBackendState.active,
        reason: '${entry.failure}',
      );
      expect(entry.failure, isNull);
      expect(entry.connection!.isClosed, isFalse);
      expect(entry.connection!.pluginId, id);
      expect(
        runtime.plugins.catalog!.installations,
        contains(same(entry.installation)),
      );
      expect(
        entry.installation.backendArtifactUri!.path,
        startsWith(installationRoot.uri.path),
      );
    }
    final ProviderDescriptor git = runtime.registry
        .providersFor(environmentProviderCapability)
        .single;
    expect(git.id, gitProviderId);
    expect(git.pluginId, gitPluginId);
    final ProviderDescriptor openai = runtime.registry
        .providersFor(modelProviderCapability)
        .single;
    expect(openai.id, ProviderId('$_recordType.$_recordId'));
    expect(openai.pluginId, openaiPluginId);
    final catalog = runtime.registry.resolve(modelCatalogCapability);
    expect(
      catalog.provider.id,
      ProviderId('$openaiPluginId.model-catalog.$_recordId'),
    );
    expect(
      backend(openaiPluginId)
          .associationFor(catalog)!
          .isSameRegistration(
            runtime.registry.resolve(modelProviderCapability),
          ),
      isTrue,
    );
    expect(_requests, 0);
  }

  Future<void> install(String name, String id, File artifact) async {
    final Directory directory = await Directory(
      '${installationRoot.path}/$name',
    ).create();
    await artifact.copy('${directory.path}/backend.aot');
    await publishStockPluginInstallation(
      repositoryRoot: _suite.repositoryRoot,
      installationDirectory: directory,
      pluginId: id,
      displayName: name,
      backend: true,
    );
  }
}

class _UnusedCredentialStorage extends Fake
    implements CredentialStorageAdapter {
  int calls = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls++;
    return super.noSuchMethod(invocation);
  }
}
