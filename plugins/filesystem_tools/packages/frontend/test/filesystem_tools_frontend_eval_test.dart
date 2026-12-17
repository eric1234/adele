import 'dart:io';

import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/activity/tool_activity_compact_host.dart';
import 'package:adele_desktop/ui/inspection/tool_activity_inspection_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:adele_ui/inspection_display.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../app/test/support/prepared_frontend_installations.dart';
import '../../../../../app/tool/tool_inspection_frontend_compiler.dart';
import '../../../../../tools/stock_frontend_descriptors.dart';

final readFileToolId = ToolId('dev.adele.plugin.filesystem-tools.read-file');
final createFileToolId = ToolId(
  'dev.adele.plugin.filesystem-tools.create-file',
);

void main() {
  late Directory temporary;
  late File filesystemArtifact;
  late Directory installations;
  late ExtensionRegistry extensions;
  late ApplicationFrontendBootstrap frontends;
  late InstalledFrontendActivation filesystem;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp(
      'filesystem_tools-inspection-',
    );
    filesystemArtifact = File('${temporary.path}/filesystem.evc');
    await compileToolInspectionFrontend(
      repositoryRoot: Directory.current.parent.parent.parent.parent,
      artifact: filesystemArtifact,
      frontend: ToolInspectionFrontend.filesystem,
    );
    installations = await prepareFrontendInstallations(
      root: Directory('${temporary.path}/installed'),
      artifacts: {'dev.adele.plugin.filesystem-tools': filesystemArtifact},
    );
  });
  tearDownAll(() => temporary.delete(recursive: true));

  setUp(() async {
    extensions = ExtensionRegistry();
    final catalog = await PreparedPluginCatalog.discover(installations.path);
    expect(catalog.issues, isEmpty);
    frontends = ApplicationFrontendBootstrap(extensions: extensions);
    await frontends.start(catalog);
    expect(frontends.generations, hasLength(1));
    expect(
      frontends.generations.map((generation) => generation.state),
      everyElement(InstalledFrontendState.active),
    );
    filesystem = frontends.generations.single;
  });
  tearDown(() => frontends.close());

  Widget presentation(_Source source) => ToolActivityInspectionResolver(
    extensions,
  ).resolve(source.value.toolId).value.createPresentation(source);

  Widget compact(_Source source, {String fallback = 'Factual tool fallback'}) =>
      ToolActivityCompactHost(
        extensions: extensions,
        source: source,
        fallback: Text(fallback),
      );

  test('create descriptors register independent read-only roles', () {
    final descriptors =
        stockFrontendDescriptors['dev.adele.plugin.filesystem-tools']!;
    final descriptor = descriptors.singleWhere(
      (entry) => entry['toolId'] == createFileToolId.value,
    );
    expect(
      descriptor.keys,
      unorderedEquals([
        'role',
        'library',
        'inspectionExtensionId',
        'compactExtensionId',
        'toolId',
        'inspectionEntrypoint',
        'compactEntrypoint',
      ]),
    );
    expect(descriptor['role'], 'toolActivity');
    expect(
      descriptor['library'],
      'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
    );
    expect(descriptor['inspectionEntrypoint'], 'buildCreateFileInspection');
    expect(descriptor['compactEntrypoint'], 'buildCreateFileCompact');
    final ids = descriptors
        .expand(
          (entry) => [
            entry['inspectionExtensionId'],
            entry['compactExtensionId'],
          ],
        )
        .toList();
    expect(ids.toSet().length, ids.length);
    for (final id in [createFileToolId, readFileToolId, applyPatchToolId]) {
      ToolActivityInspectionResolver(extensions).resolve(id).validate();
      ToolActivityCompactPresentationResolver(
        extensions,
      ).resolve(id).validate();
    }
  });

  for (final content in [
    'ordinary content',
    '',
    'a"\\\n\r\t\u0000\u001b\u202E\u200B😀',
    'long content ' * 1000,
  ]) {
    testWidgets('create requested preview case ${content.length}', (
      tester,
    ) async {
      final source = _Source(
        _activity(
          createFile: true,
          arguments: {'relativePath': 'lib/new.dart', 'content': content},
        ),
      );
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      expect(find.text('Create File'), findsOneWidget);
      expect(find.text('Relative path: "lib/new.dart"'), findsOneWidget);
      expect(find.textContaining('Requested content preview'), findsOneWidget);
      final preview = content.isEmpty
          ? 'Empty requested content ("").'
          : compactDisplayText(content, maximumCharacters: 2000, quoted: true);
      expect(find.text(preview), findsOneWidget);
      if (content.length > 2000) {
        expect(preview.length, lessThanOrEqualTo(2000));
        expect(preview, endsWith('..."'));
        expect(find.textContaining('... indicates truncation'), findsOneWidget);
      }
      final summary = find.descendant(
        of: find.byType(ToolActivityCompactHost),
        matching: find.byType(Text),
      );
      expect(summary, findsOneWidget);
      expect(tester.widget<Text>(summary).data, 'Create File: "lib/new.dart"');
      expect(find.textContaining('New revision:'), findsNothing);
      expect(find.text('Creation succeeded.'), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('create live lifecycle and recorded outcomes', (tester) async {
    final source = _Source(_activity(createFile: true));
    await tester.pumpWidget(
      _host(Column(children: [compact(source), presentation(source)])),
    );
    final title = find.text('Create File: "lib/main.dart"');
    final element = tester.element(title);
    expect(source.subscriptions, 2);
    for (final stage in const [
      (ToolActivityKind.prepared, 'Prepared'),
      (ToolActivityKind.approvalRequested, 'Waiting for approval'),
      (ToolActivityKind.executionStarted, 'Running'),
    ]) {
      source.value = _activity(createFile: true, kind: stage.$1);
      source.notifyListeners();
      source.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Status: ${stage.$2}'), findsOneWidget);
      expect(find.textContaining('New revision:'), findsNothing);
      expect(find.text('Creation succeeded.'), findsNothing);
      expect(tester.element(title), same(element));
    }
    for (final outcome in const [
      (ToolOutcomeDisposition.success, 'Succeeded'),
      (ToolOutcomeDisposition.failure, 'Failed'),
      (ToolOutcomeDisposition.userRejected, 'User rejected'),
      (ToolOutcomeDisposition.policyDenied, 'Policy denied'),
      (ToolOutcomeDisposition.cancelled, 'Cancelled'),
      (ToolOutcomeDisposition.indeterminate, 'Indeterminate'),
    ]) {
      source.value = _activity(
        createFile: true,
        kind: ToolActivityKind.completed,
        disposition: outcome.$1,
        data: {
          'revision': 'r-new',
          if (outcome.$1 == ToolOutcomeDisposition.failure)
            'code': 'file_already_exists',
        },
        content: 'Recorded outcome; effects uncertain.',
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Status: ${outcome.$2}'), findsOneWidget);
      expect(find.text('Tool delivery: ${outcome.$1.name}'), findsOneWidget);
      expect(
        find.text('New revision: r-new'),
        outcome.$1 == ToolOutcomeDisposition.success
            ? findsOneWidget
            : findsNothing,
      );
      expect(
        find.text('Creation succeeded.'),
        outcome.$1 == ToolOutcomeDisposition.success
            ? findsOneWidget
            : findsNothing,
      );
      if (outcome.$1 == ToolOutcomeDisposition.failure) {
        expect(find.text('Failure code: file_already_exists'), findsOneWidget);
        expect(find.text('Failure kind: domain'), findsOneWidget);
      }
      expect(tester.element(title), same(element));
      expect(find.textContaining('File size'), findsNothing);
    }
    expect(source.subscriptions, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(source.listening, isFalse);
    final reads = source.reads;
    source.notifyListeners();
    await tester.pump();
    expect(source.reads, reads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('create success without recorded revision', (tester) async {
    final source = _Source(
      _activity(
        createFile: true,
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {'environmentId': 'environment', 'relativePath': 'lib/main.dart'},
      ),
    );
    await tester.pumpWidget(_host(presentation(source)));
    expect(find.text('Status: Succeeded'), findsOneWidget);
    expect(find.text('Creation succeeded.'), findsOneWidget);
    expect(find.text('Tool delivery: success'), findsOneWidget);
    expect(find.textContaining('New revision:'), findsNothing);
    expect(find.textContaining('File size'), findsNothing);
    expect(find.textContaining('Failure'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('create rich host retirement preserves live compact sibling', (
    tester,
  ) async {
    final source = _Source(_activity(createFile: true));
    final richBinding = ToolActivityInspectionResolver(
      extensions,
    ).resolve(createFileToolId);
    final compactBinding = ToolActivityCompactPresentationResolver(
      extensions,
    ).resolve(createFileToolId);
    final survivingRich = [
      for (final id in [readFileToolId, applyPatchToolId])
        ToolActivityInspectionResolver(extensions).resolve(id),
    ];
    final survivingCompact = [
      for (final id in [readFileToolId, applyPatchToolId])
        ToolActivityCompactPresentationResolver(extensions).resolve(id),
    ];
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            compact(source),
            ToolActivityInspectionHost(extensions: extensions, source: source),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Create File'), findsOneWidget);
    expect(find.text('Relative path: "lib/main.dart"'), findsOneWidget);
    expect(find.text('"Requested file content."'), findsOneWidget);
    expect(source.activeListeners, 2);
    final compactElement = tester.element(
      find.text('Create File: "lib/main.dart"'),
    );

    await filesystem.retire(
      toolActivityInspectionContributions,
      richBinding.id,
    );
    await tester.pumpAndSettle();
    expect(find.text('Create File'), findsNothing);
    expect(find.text('"Requested file content."'), findsNothing);
    expect(
      find.text('Tool activity inspection is unavailable.'),
      findsOneWidget,
    );
    expect(richBinding.validate, throwsA(isA<StaleExtensionBinding>()));
    compactBinding.validate();
    expect(source.activeListeners, 1);
    expect(
      tester.element(find.text('Create File: "lib/main.dart"')),
      same(compactElement),
    );

    // A changed recorded path makes delivery to the surviving view observable.
    source.value = _activity(
      createFile: true,
      kind: ToolActivityKind.executionStarted,
      arguments: {'relativePath': 'updated.dart', 'content': 'Updated request'},
    );
    source.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Create File: "updated.dart"'), findsOneWidget);
    expect(source.activeListeners, 1);
    for (final binding in survivingRich) {
      binding.validate();
    }
    for (final binding in survivingCompact) {
      binding.validate();
    }
    final read = _Source(_activity(readFile: true));
    final patch = _Source(_activity());
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            compact(read),
            presentation(read),
            compact(patch),
            presentation(patch),
          ],
        ),
      ),
    );
    expect(source.activeListeners, 0);
    expect(find.text('Read File'), findsOneWidget);
    expect(find.text('Apply Patch'), findsOneWidget);
    expect(find.text('Read File: "lib/main.dart"'), findsOneWidget);
    expect(find.text('Apply Patch: "lib/main.dart" / 2 edits'), findsOneWidget);
    expect(read.activeListeners, 2);
    expect(patch.activeListeners, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(read.activeListeners, 0);
    expect(patch.activeListeners, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('create bounded narrow identity and safe failure diagnostics', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final unsafe = 'a"\\\n\u202E\u200B' * 1000;
    final source = _Source(
      _activity(
        createFile: true,
        arguments: {'relativePath': unsafe, 'content': 'PRIVATE CONTENT'},
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.failure,
        data: {
          'code': unsafe,
          'revision': 'not-success',
          'diagnostics': {'secret': 'UNBOUNDED STRUCTURE'},
        },
        content: unsafe,
      ),
    );
    await tester.pumpWidget(_host(compact(source)));
    final title = tester
        .widget<Text>(find.textContaining('Create File:'))
        .data!;
    expect(
      title,
      'Create File: ${compactDisplayText(unsafe, maximumCharacters: 120, quoted: true)}',
    );
    expect(title.length, lessThanOrEqualTo(133));
    expect(find.textContaining('PRIVATE'), findsNothing);
    await tester.pumpWidget(_host(presentation(source)));
    expect(
      find.text(
        'Failure code: ${compactDisplayText(unsafe, maximumCharacters: 256)}',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Outcome: ${compactDisplayText(unsafe, maximumCharacters: 2000)}',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('UNBOUNDED STRUCTURE'), findsNothing);
    expect(find.textContaining('New revision:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final rich in [true, false]) {
    testWidgets('create independent retirement rich=$rich', (tester) async {
      final source = _Source(_activity(createFile: true));
      final richBinding = ToolActivityInspectionResolver(
        extensions,
      ).resolve(createFileToolId);
      final compactBinding = ToolActivityCompactPresentationResolver(
        extensions,
      ).resolve(createFileToolId);
      final richFactory = richBinding.value.createPresentation;
      final compactFactory = compactBinding.value.createPresentation;
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      await filesystem.retire(
        rich
            ? toolActivityInspectionContributions
            : toolActivityCompactPresentationContributions,
        rich ? richBinding.id : compactBinding.id,
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      if (rich) {
        expect(richBinding.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(() => richFactory(source), throwsStateError);
        compactBinding.validate();
        expect(find.text('Create File: "lib/main.dart"'), findsOneWidget);
      } else {
        expect(compactBinding.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(() => compactFactory(source), throwsStateError);
        richBinding.validate();
        expect(find.text('Create File'), findsOneWidget);
        expect(find.text('Factual tool fallback'), findsOneWidget);
      }
      final read = _Source(_activity(readFile: true));
      final patch = _Source(_activity());
      await tester.pumpWidget(
        _host(
          Column(
            children: [
              compact(read),
              presentation(read),
              compact(patch),
              presentation(patch),
            ],
          ),
        ),
      );
      expect(find.text('Read File'), findsOneWidget);
      expect(find.text('Apply Patch'), findsOneWidget);
      expect(find.text('Read File: "lib/main.dart"'), findsOneWidget);
      expect(
        find.text('Apply Patch: "lib/main.dart" / 2 edits'),
        findsOneWidget,
      );
      expect(source.listening, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(read.listening, isFalse);
      expect(patch.listening, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final range in <Map<String, Object?>>[
    {},
    {'startLine': 3},
    {'lineCount': 5},
    {'startLine': 3, 'lineCount': 5},
  ]) {
    testWidgets('read request scope $range and successful empty selection', (
      tester,
    ) async {
      final source = _Source(
        _activity(
          readFile: true,
          arguments: {'path': '~/lib/main.dart', ...range},
        ),
      );
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      final scope = range.isEmpty
          ? 'whole file'
          : 'start ${range['startLine'] ?? 1}, ${range['lineCount'] == null ? 'through EOF' : 'count 5'}';
      expect(find.text('Read File'), findsOneWidget);
      expect(find.text('Path: "~/lib/main.dart"'), findsOneWidget);
      expect(find.text('Requested scope: $scope'), findsOneWidget);
      expect(
        find.text(
          'Read File: "~/lib/main.dart"${range.isEmpty ? '' : ' / $scope'}',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Returned lines:'), findsNothing);
      expect(source.subscriptions, 2);
      for (final stage in const [
        (ToolActivityKind.prepared, 'Prepared'),
        (ToolActivityKind.executionStarted, 'Running'),
        (ToolActivityKind.approvalRequested, 'Waiting for approval'),
      ]) {
        source.value = _activity(
          readFile: true,
          arguments: {'path': '~/lib/main.dart', ...range},
          kind: stage.$1,
        );
        source.notifyListeners();
        await tester.pumpAndSettle();
        expect(find.text('Status: ${stage.$2}'), findsOneWidget);
      }
      // Reads starting at 1 select an empty file; start 3 is beyond a
      // nonempty two-line file's EOF.
      final totalLines = range['startLine'] == 3 ? 2 : 0;
      final sizeBytes = totalLines == 0 ? 0 : 4;
      source.value = _activity(
        readFile: true,
        arguments: {'path': '~/lib/main.dart', ...range},
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {
          'path': '~/lib/main.dart',
          'text': '',
          'returnedLineCount': 0,
          'totalLines': totalLines,
          'sizeBytes': sizeBytes,
          'revision': 'r1',
        },
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Status: Succeeded'), findsOneWidget);
      expect(find.text('Requested scope: $scope'), findsOneWidget);
      expect(find.text('Returned lines: 0'), findsOneWidget);
      expect(find.text('Total lines: $totalLines'), findsOneWidget);
      expect(find.text('File size (bytes): $sizeBytes'), findsOneWidget);
      expect(find.text('Revision: r1'), findsOneWidget);
      expect(find.textContaining('Continuation line:'), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.listening, isFalse);
      final reads = source.reads;
      source.notifyListeners();
      await tester.pump();
      expect(source.reads, reads);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('read safe bounded preview, continuation and failure', (
    tester,
  ) async {
    const unsafe = 'a"\n\u202E\\n';
    final text = unsafe * 1000;
    final source = _Source(
      _activity(
        readFile: true,
        arguments: {'path': unsafe, 'lineCount': 5},
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {
          'text': text,
          'revision': unsafe,
          'returnedLineCount': 3,
          'totalLines': 10,
          'nextStartLine': 4,
        },
      ),
    );
    await tester.pumpWidget(
      _host(Column(children: [compact(source), presentation(source)])),
    );
    expect(
      find.text(
        'Read File: ${compactDisplayText(unsafe, maximumCharacters: 120, quoted: true)} / start 1, count 5',
      ),
      findsOneWidget,
    );
    expect(
      find.text('Revision: ${inspectionDisplayText(unsafe)}'),
      findsOneWidget,
    );
    expect(find.text('Returned lines: 3'), findsOneWidget);
    expect(find.text('Continuation line: 4'), findsOneWidget);
    final preview = compactDisplayText(text, maximumCharacters: 2000);
    expect(preview.length, lessThanOrEqualTo(2000));
    expect(preview, endsWith('...'));
    expect(find.text(preview), findsOneWidget);
    source.value = _activity(
      readFile: true,
      kind: ToolActivityKind.completed,
      disposition: ToolOutcomeDisposition.failure,
      data: {'code': unsafe},
      content: unsafe,
    );
    source.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Status: Failed'), findsOneWidget);
    expect(find.text('Failure kind: domain'), findsOneWidget);
    expect(
      find.text('Failure code: ${inspectionDisplayText(unsafe)}'),
      findsOneWidget,
    );
    expect(
      find.text('Outcome: ${inspectionDisplayText(unsafe)}'),
      findsOneWidget,
    );
    expect(find.textContaining('Revision:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('read descriptors grant no execution or filesystem access', () {
    final descriptor =
        stockFrontendDescriptors['dev.adele.plugin.filesystem-tools']!
            .singleWhere((entry) => entry['toolId'] == readFileToolId.value);
    expect(
      descriptor.keys,
      unorderedEquals([
        'role',
        'library',
        'inspectionExtensionId',
        'compactExtensionId',
        'toolId',
        'inspectionEntrypoint',
        'compactEntrypoint',
      ]),
    );
    expect(descriptor['inspectionEntrypoint'], 'buildReadFileInspection');
    expect(descriptor['compactEntrypoint'], 'buildReadFileCompact');
    expect(
      descriptor['inspectionExtensionId'],
      isNot(descriptor['compactExtensionId']),
    );
    // The eval fixture activates only a frontend artifact, without a backend
    // or Environment services. All rendered content comes from _Source.
  });

  testWidgets('read compact remains bounded on narrow rows', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final source = _Source(
      _activity(
        readFile: true,
        arguments: {
          'path': '/a\u202E${'x' * 5000}',
          'startLine': 10,
          'lineCount': 20,
        },
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {'text': 'PRIVATE CONTENT'},
      ),
    );
    await tester.pumpWidget(_host(compact(source)));
    final title = tester.widget<Text>(find.textContaining('Read File:')).data!;
    expect(title.length, lessThanOrEqualTo(198));
    expect(title, contains('..." / start 10, count 20'));
    expect(title, isNot(contains('\u202E')));
    expect(find.textContaining('PRIVATE CONTENT'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final rich in [true, false]) {
    testWidgets('read retirement rich=$rich', (tester) async {
      final source = _Source(_activity(readFile: true));
      final richBinding = ToolActivityInspectionResolver(
        extensions,
      ).resolve(readFileToolId);
      final compactBinding = ToolActivityCompactPresentationResolver(
        extensions,
      ).resolve(readFileToolId);
      final richFactory = richBinding.value.createPresentation;
      final compactFactory = compactBinding.value.createPresentation;
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      await filesystem.retire(
        rich
            ? toolActivityInspectionContributions
            : toolActivityCompactPresentationContributions,
        rich ? richBinding.id : compactBinding.id,
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      if (rich) {
        expect(richBinding.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(() => richFactory(source), throwsStateError);
        compactBinding.validate();
        expect(find.text('Read File: "lib/main.dart"'), findsOneWidget);
      } else {
        expect(compactBinding.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(() => compactFactory(source), throwsStateError);
        richBinding.validate();
        expect(find.text('Factual tool fallback'), findsOneWidget);
        expect(find.text('Read File'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.listening, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'same patch artifact has independent live compact and rich views',
    (tester) async {
      final source = _Source(_activity());
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      expect(find.text('Apply Patch'), findsOneWidget);
      final title = find.text('Apply Patch: "lib/main.dart" / 2 edits');
      expect(title, findsOneWidget);
      final element = tester.element(title);
      final compactText = find.descendant(
        of: find.byType(ToolActivityCompactHost),
        matching: find.byType(Text),
      );
      expect(compactText, findsOneWidget);
      expect(source.subscriptions, 2);
      final reads = source.reads;
      source.value = _activity(
        kind: ToolActivityKind.approvalRequested,
        progress: true,
      );
      source.notifyListeners();
      source.notifyListeners();
      await tester.pumpAndSettle();
      // Rich details change; the concise action summary retains its identity.
      expect(find.text('Status: Waiting for approval'), findsOneWidget);
      expect(tester.element(title), same(element));
      expect(source.reads, reads + 2);
      expect(source.subscriptions, 2);
      expect(find.byType(TextButton), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.listening, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final retireCompact in [true, false]) {
    testWidgets(
      'patch ${retireCompact ? 'compact' : 'rich'} retirement leaves sibling live',
      (tester) async {
        final source = _Source(_activity());
        final compactBinding = ToolActivityCompactPresentationResolver(
          extensions,
        ).resolve(source.value.toolId);
        final richBinding = ToolActivityInspectionResolver(
          extensions,
        ).resolve(source.value.toolId);
        final compactFactory = compactBinding.value.createPresentation;
        final richFactory = richBinding.value.createPresentation;
        await tester.pumpWidget(
          _host(Column(children: [compact(source), presentation(source)])),
        );
        await filesystem.retire(
          retireCompact
              ? toolActivityCompactPresentationContributions
              : toolActivityInspectionContributions,
          retireCompact ? compactBinding.id : richBinding.id,
        );
        source.notifyListeners();
        await tester.pumpAndSettle();
        if (retireCompact) {
          expect(
            compactBinding.validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
          expect(() => compactFactory(source), throwsStateError);
          richBinding.validate();
          expect(find.text('Factual tool fallback'), findsOneWidget);
          expect(find.text('Apply Patch'), findsOneWidget);
        } else {
          expect(richBinding.validate, throwsA(isA<StaleExtensionBinding>()));
          expect(() => richFactory(source), throwsStateError);
          compactBinding.validate();
          expect(
            find.text('Apply Patch: "lib/main.dart" / 2 edits'),
            findsOneWidget,
          );
        }
        expect(source.listening, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('actual patch EVC retains live lifecycle presentation', (
    tester,
  ) async {
    final _Source source = _Source(_activity());
    await tester.pumpWidget(_host(presentation(source)));
    expect(find.text('Apply Patch'), findsOneWidget);
    expect(find.text('Status: Prepared'), findsOneWidget);
    expect(find.text('Tool delivery: Pending'), findsOneWidget);
    expect(source.subscriptions, 1);
    final Element retained = tester.element(find.text('Apply Patch'));

    for (final stage in const [
      (kind: ToolActivityKind.approvalRequested, label: 'Waiting for approval'),
      (kind: ToolActivityKind.approvalResolved, label: 'approvalResolved'),
      (kind: ToolActivityKind.executionStarted, label: 'Running'),
    ]) {
      final int reads = source.reads;
      source.value = _activity(kind: stage.kind, progress: true);
      source.notifyListeners();
      source.notifyListeners();
      expect(source.reads, reads);
      await tester.pump();
      await tester.pump();
      expect(find.text('Status: ${stage.label}'), findsOneWidget);
      expect(find.text('Lifecycle: ${stage.kind.name}'), findsOneWidget);
      expect(source.reads, reads + 1);
      expect(source.subscriptions, 1);
      expect(tester.element(find.text('Apply Patch')), same(retained));
    }
    source.value = _activity(
      kind: ToolActivityKind.completed,
      disposition: ToolOutcomeDisposition.success,
      data: {'newRevision': 'revision-2', 'editCount': 2},
    );
    source.notifyListeners();
    await tester.pump();
    await tester.pump();
    expect(find.text('Status: Succeeded'), findsOneWidget);
    expect(find.text('Tool delivery: success'), findsOneWidget);

    expect(find.text('Relative path: "lib/main.dart"'), findsOneWidget);
    expect(find.text('Edit count: 2'), findsOneWidget);
    expect(find.text('New revision: revision-2'), findsOneWidget);

    await tester.pumpWidget(_host(presentation(source)));
    expect(source.subscriptions, 1);
    expect(tester.element(find.text('Apply Patch')), same(retained));
    expect(find.byType(TextButton), findsNothing);
    expect(find.text('Frontend unavailable.'), findsNothing);
    expect(tester.takeException(), isNull);
    source.notifyListeners();
    final int reads = source.reads;
    await tester.pumpWidget(const SizedBox.shrink());
    source.notifyListeners();
    await tester.pump();
    expect(source.listening, isFalse);
    expect(source.reads, reads);
    expect(tester.takeException(), isNull);
  });

  for (final disposition in [
    ToolOutcomeDisposition.userRejected,
    ToolOutcomeDisposition.policyDenied,
    ToolOutcomeDisposition.failure,
  ]) {
    testWidgets('actual patch EVC shows ${disposition.name}', (tester) async {
      final String code = 'patch_target_not_found';
      final _Source source = _Source(
        _activity(
          kind: ToolActivityKind.completed,
          disposition: disposition,
          data: disposition == ToolOutcomeDisposition.failure
              ? {'code': code, 'failedEditIndex': 0}
              : {},
        ),
      );
      await tester.pumpWidget(_host(presentation(source)));
      expect(find.text('Tool delivery: ${disposition.name}'), findsOneWidget);
      expect(
        find.text(
          'Status: ${switch (disposition) {
            ToolOutcomeDisposition.userRejected => 'User rejected',
            ToolOutcomeDisposition.policyDenied => 'Policy denied',
            _ => 'Failed',
          }}',
        ),
        findsOneWidget,
      );
      if (disposition == ToolOutcomeDisposition.failure) {
        expect(find.text('Failure kind: domain'), findsOneWidget);
        expect(find.text('Failure code: $code'), findsOneWidget);

        expect(find.text('Failed edit index (zero-based): 0'), findsOneWidget);
      }

      expect(find.byType(TextButton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'compact patch count is canonical requested count, not applied or diff stats',
    (tester) async {
      final source = _Source(
        _activity(
          arguments: {
            'relativePath': 'a\u202E${'x' * 5000}',
            'edits': List.filled(10000, {
              'search': 'PRIVATE SEARCH',
              'replace': 'PRIVATE REPLACE',
            }),
          },
          kind: ToolActivityKind.completed,
          disposition: ToolOutcomeDisposition.failure,
          data: {'editCount': 999, 'failedEditIndex': 2},
        ),
      );
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(compact(source)));
      expect(find.byType(Text), findsOneWidget);
      expect(find.textContaining('Status:'), findsNothing);
      expect(find.textContaining('PRIVATE'), findsNothing);
      expect(find.textContaining('999'), findsNothing);
      final summary = tester.widget<Text>(find.textContaining('Apply Patch:'));
      final title = summary.data!;
      expect(title.length, lessThanOrEqualTo(147));
      expect(title, endsWith('..." / 10000 edits'));
      expect(title, isNot(contains('\u202E')));
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'second-role registration failure rolls back only acquired registrations',
    () async {
      final registry = ExtensionRegistry();
      final blocker = registry.register(
        point: toolActivityCompactPresentationContributions,
        id: ToolActivityCompactPresentationResolver(
          extensions,
        ).resolve(applyPatchToolId).id,
        value: ToolActivityCompactPresentationContribution(
          toolId: applyPatchToolId,
          createPresentation: (_) => const SizedBox.shrink(),
        ),
      );
      final root = await prepareFrontendInstallations(
        root: Directory('${temporary.path}/collision'),
        artifacts: {'dev.adele.plugin.filesystem-tools': filesystemArtifact},
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final bootstrap = ApplicationFrontendBootstrap(extensions: registry);
      addTearDown(bootstrap.close);
      await bootstrap.start(catalog);
      expect(bootstrap.generations.single.state, InstalledFrontendState.failed);
      expect(
        bootstrap.generations.single.failure,
        isA<ExtensionRegistrationException>(),
      );
      expect(registry.discover(toolActivityInspectionContributions), isEmpty);
      expect(
        registry.discover(toolActivityCompactPresentationContributions),
        hasLength(1),
      );
      expect(blocker.isClosed, isFalse);
      await blocker.close();
    },
  );

  testWidgets('actual patch EVC escapes metadata and outcome text', (
    tester,
  ) async {
    const String unsafe = 'a\n\r\t\u001b[31m\u202E\u200B\\n';
    final String escaped = inspectionDisplayText(unsafe);
    final _Source patch = _Source(
      _activity(
        arguments: {'relativePath': unsafe, 'edits': []},
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.failure,
        data: {'newRevision': unsafe, 'code': unsafe},
        content: unsafe,
      ),
    );
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_host(presentation(patch)));
    expect(find.text('Relative path: "$escaped"'), findsOneWidget);
    expect(find.text('New revision: $escaped'), findsOneWidget);
    expect(find.text('Failure code: $escaped'), findsOneWidget);
    expect(find.text('Outcome: $escaped'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'actual patch EVC preserves whitespace and quoted path boundaries',
    (tester) async {
      final _Source patch = _Source(
        _activity(arguments: {'relativePath': r' file\" ', 'edits': []}),
      );
      await tester.pumpWidget(_host(presentation(patch)));
      expect(find.text(r'Relative path: " file\\\" "'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

ToolInvocationActivity _activity({
  bool readFile = false,
  bool createFile = false,
  int proposalSequence = 1,
  ToolActivityKind kind = ToolActivityKind.prepared,
  bool progress = false,
  ToolOutcomeDisposition? disposition,
  Map<String, Object?>? arguments,
  Map<String, Object?> data = const {},
  String content = 'Tool outcome.',
}) => ToolInvocationActivity(
  id: ToolInvocationId('patch-1'),
  preparedSequence: proposalSequence + 10,
  modelInvocationId: ModelInvocationId('model-1'),
  proposalSequence: proposalSequence,
  toolId: createFile
      ? createFileToolId
      : readFile
      ? readFileToolId
      : applyPatchToolId,
  alias: createFile
      ? 'create_file'
      : readFile
      ? 'read_file'
      : 'apply_patch',
  providerCallId: 'call-1',
  canonicalArguments:
      arguments ??
      {
        if (readFile)
          'path': 'lib/main.dart'
        else
          'relativePath': 'lib/main.dart',
        if (createFile) 'content': 'Requested file content.',
        if (!createFile && !readFile) ...{
          'expectedRevision': 'revision-1',
          'edits': [
            {'search': 'a', 'replace': 'b'},
            {'search': 'c', 'replace': 'd'},
          ],
        },
      },
  changes: [
    ToolActivityChange(sequence: proposalSequence + 10, kind: kind),
    if (progress)
      ToolActivityChange(
        sequence: proposalSequence + 11,
        kind: ToolActivityKind.progress,
      ),
  ],
  outcome: disposition == null
      ? null
      : ToolOutcomeActivity(
          disposition: disposition,
          failureKind: disposition == ToolOutcomeDisposition.failure
              ? ToolFailureKind.domain
              : null,
          effectCertainty: EffectCertainty.uncertain,
          modelContent: content,
          hostData: data,
        ),
);

class _Source extends ChangeNotifier implements ToolActivityInspectionSource {
  _Source(this.value);

  @override
  final SessionId sessionId = SessionId('session');
  @override
  final RunId runId = RunId('run');
  ToolInvocationActivity value;
  int reads = 0;
  int subscriptions = 0;
  int activeListeners = 0;
  bool get listening => hasListeners;

  @override
  ToolInvocationActivity get snapshot {
    reads++;
    return value;
  }

  @override
  void addListener(VoidCallback listener) {
    subscriptions++;
    activeListeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    activeListeners--;
    super.removeListener(listener);
  }
}
