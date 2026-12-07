@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/capability_access_bridge.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/settings_field_editor_bridge.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:contract_codegen/contract_codegen.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_eval/widgets.dart' show $StatelessWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'support/backend_test_sdk.dart';

const _owner = 'test.provider';
const _library = 'package:credential_probe/main.dart';
const _presentation = '$_owner.view';

void main() {
  late List<int> bytes;
  late File scriptedHost;
  setUpAll(() async {
    // Do not spend the transport's hello deadline compiling the peer on each
    // startup (particularly while other CI shards are building AOT artifacts).
    final artifacts = await Directory.systemTemp.createTemp('saved-slot-peer-');
    addTearDown(() => artifacts.delete(recursive: true));
    scriptedHost = File('${artifacts.path}/host.dill');
    final compilation = await Process.run(backendTestSdk().dart, [
      'compile',
      'kernel',
      'test/core/fixtures/backend_capability_scripted_host.dart',
      '-o',
      scriptedHost.path,
    ]);
    expect(compilation.exitCode, 0, reason: '${compilation.stderr}');
    final compiler = Compiler()
      ..addPlugin(flutterEvalPlugin)
      ..addPlugin(const OwningBackendDeclarations())
      ..addPlugin(const CapabilityAccessDeclarations())
      ..addPlugin(const SettingsFieldEditorDeclarations())
      ..entrypoints.add(_library);
    bytes = compiler.compile({
      'credential_probe': {'main.dart': _source},
      'adele_contract': {'adele_contract.dart': evalContractSupportSource},
      'adele_ui': {
        for (final file in [
          'owning_backend_bridge',
          'capability_bridge',
          'settings_field_editor_bridge',
        ])
          '$file.dart': await File(
            '../packages/ui/lib/$file.dart',
          ).readAsString(),
      },
    }).write();
  });

  late Directory installed;
  late ApplicationFrontendBootstrap frontends;
  late ApplicationPluginBootstrap backends;
  late ExtensionRegistry extensions;
  late GlobalSettingsService service;
  late GlobalSettingsService otherService;
  late RecordTypeDefinition type;
  late RecordCredentialSlotDefinition slot;
  late RecordView left, right;
  late ValueNotifier<bool> visible;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('saved-presentation-');
    addTearDown(() => temp.delete(recursive: true));
    installed = Directory('${temp.path}/installed');
    final plugin = await Directory(
      '${installed.path}/owner',
    ).create(recursive: true);
    await File('${plugin.path}/frontend.evc').writeAsBytes(bytes);
    await File(
      '${plugin.path}/backend.aot',
    ).create(); // Transport peer supplies readiness.
    await File('${plugin.path}/records.json').writeAsString(
      jsonEncode({
        'schemaVersion': 1,
        'recordTypes': [
          for (final kind in ['account', 'other'])
            {
              'id': '$_owner.$kind',
              'collection': 'accounts',
              'collectionLabel': 'Accounts',
              'label': kind,
              'fields': [
                {
                  'id': 'name',
                  'label': 'Name',
                  'type': 'string',
                  'required': true,
                },
              ],
              'credentialSlots': [
                {
                  'id': 'session',
                  'label': 'Session',
                  'kind': 'managed',
                  if (kind == 'account') 'presentation': _presentation,
                },
              ],
            },
        ],
      }),
    );
    await File('${plugin.path}/adele_plugin.installation.json').writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {'id': _owner, 'version': '1', 'displayName': 'Fixture'},
        'recordsSchema': 'records.json',
        'components': {
          'backend': {'artifact': 'backend.aot'}, // No managed lifecycle grant.
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': [
              {
                'role': 'settingsCredentialPresentation',
                'extensionId': _presentation,
                'library': _library,
                'entrypoint': 'details',
                'service': _owner,
                'unary': ['read', 'hold', 'unexpectedFailure'],
                'stream': ['watch'],
              },
            ],
          },
        },
      }),
    );
    extensions = ExtensionRegistry();
    backends = ApplicationPluginBootstrap(
      CapabilityRegistry(),
      extensions,
      loadSettings: (catalog) async =>
          PreparedSettingsSnapshot.resolve(catalog),
    );
    addTearDown(backends.close);
    await backends.start(
      installationRoot: installed.path,
      dartaotruntimeExecutable: backendTestSdk().dart,
      hostArtifactPath: scriptedHost.path,
      startupArguments: {
        _owner: ['{}'],
      },
    );
    final catalog = backends.catalog!;
    expect(catalog.issues, isEmpty);
    expect(backends.backends.single.state, InstalledBackendState.active);
    GlobalSettingsService settings(String root) => GlobalSettingsService(
      catalog: catalog.settings,
      records: catalog.records,
      roots: PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${temp.path}/$root/config',
        localDataRoot: '${temp.path}/$root/data',
        localStateRoot: '${temp.path}/$root/state',
        cacheRoot: '${temp.path}/$root/cache',
      ),
    );
    service = settings('app');
    otherService = settings('other');
    addTearDown(service.close);
    addTearDown(otherService.close);
    type = catalog.records.definition(RecordTypeId('$_owner.account'));
    slot = type.credentialSlots.single;
    Future<RecordView> save(String id) => service.createRecord(
      type.id,
      ConfigurationRecordId(id),
      {'name': 'Same'},
    );
    left = await save('left');
    right = await save('right');
    frontends = ApplicationFrontendBootstrap(
      extensions: extensions,
      backends: backends,
      credentialPresentationSettings: () => service,
      loadSettings: backends.settingsForCatalog,
    );
    addTearDown(frontends.close);
    await frontends.start(catalog);
    visible = ValueNotifier(true);
    addTearDown(visible.dispose);
  });

  Widget? view(RecordView record, {GlobalSettingsService? settings}) =>
      frontends.createSettingsCredentialPresentation(
        service: settings ?? service,
        record: record,
        type: type,
        slot: slot,
        isActive: () => visible.value,
        retirement: visible,
      );

  test(
    'only the exact installation, declaration, registration and saved owner can supply the context',
    () async {
      final copied = (await PreparedPluginCatalog.discover(
        installed.path,
      )).records.definition(type.id);
      final other = service.records.definition(RecordTypeId('$_owner.other'));
      for (final (declaration, candidate) in [
        (copied, copied.credentialSlots.single),
        (type, copied.credentialSlots.single),
        (other, slot),
        (type, other.credentialSlots.single),
      ]) {
        expect(
          frontends.resolveSettingsCredentialPresentation(
            declaration,
            candidate,
          ),
          isNull,
        );
      }
      final factory = frontends
          .resolveSettingsCredentialPresentation(type, slot)!
          .value
          .createPresentation;
      expect(() => factory(_ImpostorContext()), throwsStateError);
      final wrongType = await service.createRecord(
        other.id,
        ConfigurationRecordId('other'),
        {'name': 'Same'},
      );
      expect(view(wrongType), isNull);
      final foreign = await otherService.createRecord(type.id, left.id, {
        'name': 'Same',
      });
      expect(view(foreign), isNull);
      expect(view(foreign, settings: otherService), isNull);
      final id = ExtensionId(_presentation);
      await frontends.generations.single.retire(
        settingsCredentialPresentationContributions,
        id,
      );
      final impostor = extensions.register(
        point: settingsCredentialPresentationContributions,
        id: id,
        value: SettingsCredentialPresentationContribution(
          createPresentation: (_) => fail('Impostor selected.'),
        ),
      );
      addTearDown(impostor.close);
      expect(view(left), isNull);
    },
  );

  testWidgets(
    'interpreted callbacks only reach the captured record and declared service/method/kind',
    (tester) => tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: view(left)!)));
      final runtime = _runtime(tester, left.id.value);
      final connection = backends.backends.single.connection!;
      final wire = await _query(runtime, 'read');
      expect(wire, [
        true,
        {
          'pluginId': _owner,
          'configurationContext': 'default',
          'serviceId': _owner,
          'payload': {
            'record': {'recordId': 'left'},
          },
          'hasHostInvocationContext': false,
        },
      ]);
      for (final kind in [
        'sibling',
        'extra',
        'missing',
        'wrong shape',
        'other service',
        'undeclared',
        'stream as unary',
        'direct credentials',
      ]) {
        expect(await _query(runtime, kind), [false, null], reason: kind);
      }
      expect(await connection.request('fixture.calls', {}), hasLength(1));
      for (final operation in ['draft', 'capability']) {
        expect(
          () => runtime.executeLib(_library, operation),
          throwsA(anything),
        );
      }
      final error = await _query(runtime, 'failure');
      expect(error, [false, null]);
      final raw = runtime.executeLib(_library, 'rawFailure') as $Future;
      await expectLater(
        raw.$value,
        throwsA(
          isA<$String>().having(
            (e) => e.$value,
            'safe error',
            'Backend request unavailable.',
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }),
  );

  for (final reason in [
    'unmount',
    'row withdrawal',
    'reload',
    'delete',
    'replace',
    'frontend retirement',
    'backend replacement',
  ]) {
    testWidgets(
      '$reason withdraws observed stream, fences lazy listen and late unary result',
      (tester) => tester.runAsync(() async {
        final subject = view(left)!;
        final sibling = view(right)!;
        Widget tree(bool showLeft) => MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                if (showLeft) subject,
                KeyedSubtree(key: const ValueKey('sibling'), child: sibling),
              ],
            ),
          ),
        );
        await tester.pumpWidget(tree(true));
        final runtime = _runtime(tester, 'left');
        final other = _runtime(tester, 'right');
        final listen = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Listen left'))
            .onPressed!;
        final lazyListen = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Lazy left'))
            .onPressed!;
        final connection = backends.backends.single.connection!;
        Future<List<Object?>> calls() async =>
            (await connection.request('fixture.calls', {}))! as List<Object?>;
        expect(
          await calls(),
          isEmpty,
        ); // Mount created the lazy stream, not a subscription.
        listen();
        final pending = _query(runtime, 'hold');
        await connection.request('fixture.waitHeld', {'gate': 'left'});
        expect(await calls(), hasLength(2));
        await tester.pump();
        expect(
          copyStructuredBridgeData(runtime.executeLib(_library, 'lastEvent')),
          'left',
        );
        switch (reason) {
          case 'unmount':
            await tester.pumpWidget(tree(false));
          case 'row withdrawal':
            visible.value = false;
          case 'reload':
            await service.loadRecords(type.collection);
          case 'delete':
            await service.deleteRecord(left);
          case 'replace':
            left = await service.updateRecord(left, {'name': 'Saved'});
          case 'frontend retirement':
            await frontends.generations.single.retire(
              settingsCredentialPresentationContributions,
              ExtensionId(_presentation),
            );
          case 'backend replacement':
            await connection.close();
        }
        lazyListen(); // Retained interpreted callback, even before a new frame.
        if (connection.isClosed) {
          final next = await backends.host!.startPlugin(
            pluginId: _owner,
            artifactUri:
                backends.backends.single.installation.backendArtifactUri!,
            arguments: ['{}'],
          );
          expect(await _query(runtime, 'read'), [false, null]);
          final after = (await next.request('fixture.calls', {}))! as List;
          expect(
            after.where((e) => (e as Map)['kind'] != 'streamCancel'),
            hasLength(2),
          );
          expect(
            view(left),
            isNull,
          ); // Bootstrap did not install this raw replacement.
        } else {
          await connection.request('fixture.finishHeld', {'gate': 'left'});
          expect((await calls()).map((e) => (e as Map)['kind']), [
            'streamOpen',
            'request',
            'streamCancel',
          ]);
          expect(await _query(runtime, 'read'), [false, null]);
        }
        expect(await pending, [false, null]);
        if (['unmount', 'delete', 'replace'].contains(reason)) {
          expect((await _query(other, 'read') as List).first, true);
        }
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      }),
    );
  }
}

final class _ImpostorContext implements SettingsCredentialPresentationContext {
  @override
  String get recordId => 'left';
}

Runtime _runtime(WidgetTester tester, String id) => tester
    .widget<$StatelessWidget$bridge>(
      find.ancestor(
        of: find.text('Listen $id'),
        matching: find.byWidgetPredicate((w) => w is $StatelessWidget$bridge),
      ),
    )
    .$runtime;

Future<Object?> _query(Runtime runtime, String kind) async =>
    copyStructuredBridgeData(
      await (runtime.executeLib(_library, 'query', [$String(kind)]) as $Future)
          .$value
          .timeout(const Duration(seconds: 10)),
    );

const _source = r'''
import 'package:flutter/material.dart';
import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:adele_ui/settings_field_editor_bridge.dart';
import 'package:adele_ui/capability_bridge.dart';

String id = '';
String last = 'none';
String lastEvent() => last;
Widget details(String recordId) { id = recordId; return Probe(); }
class Probe extends StatelessWidget {
  Widget watch(String label) {
    final observation = streamOwningBackend('test.provider','test.provider.watch', <String,dynamic>{'record':<String,dynamic>{'recordId':id}});
    return TextButton(child:Text(label + id), onPressed: () {
      observation.listen((dynamic value) {last = value['record']['recordId'];}, onError:(Object _) {last = 'denied';});
    });
  }
  @override
  Widget build(BuildContext context) => Column(children:[watch('Listen '),watch('Lazy ')]);
}
Object? draft() => readSettingsFieldValue();
Object? capability() => discoverCapabilityProviders('test.capability', 1);
Future<Object?> rawFailure() => requestOwningBackend('test.provider','test.provider.unexpectedFailure', <String,dynamic>{'record':<String,dynamic>{'recordId':id}});
Future<List<dynamic>> query(String kind) {
  var service = 'test.provider';
  var method = 'test.provider.read';
  var payload = <String,dynamic>{'record':<String,dynamic>{'recordId':id}};
  if (kind == 'sibling') payload['record'] = <String,dynamic>{'recordId':'right'};
  if (kind == 'extra') payload['record'] = <String,dynamic>{'recordId':id,'slot':'other'};
  if (kind == 'missing') payload = <String,dynamic>{};
  if (kind == 'wrong shape') payload['record'] = id;
  if (kind == 'other service') service = 'fixture.private';
  if (kind == 'undeclared') method = 'test.provider.change';
  if (kind == 'stream as unary') method = 'test.provider.watch';
  if (kind == 'direct credentials') service = 'adele.credentials';
  if (kind == 'failure') method = 'test.provider.unexpectedFailure';
  if (kind == 'hold') { method = 'test.provider.hold'; payload['gate'] = id; }
  return settleOwningBackendOperation(requestOwningBackend(service,method,payload));
}
''';
