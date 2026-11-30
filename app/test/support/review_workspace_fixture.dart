import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show AppExitResponse;

import 'package:adele_desktop/frontend/contribution_bridge.dart';
import 'package:adele_desktop/frontend/environment_access_bridge.dart';
import 'package:adele_desktop/frontend/main_content_bridge.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';

const reviewWorkspacePluginId = 'test.review-workspace';
const _reviewLibrary = 'package:review_workspace/main.dart';

/// Lazily compiles only the generic Review frontend; each caller installs it
/// into its own private copy of the normal product catalog.
final class ReviewWorkspaceFixture {
  ReviewWorkspaceFixture(this.repositoryRoot);

  final Directory repositoryRoot;
  Future<List<int>>? _reviewFixture;

  Future<void> install(Directory root, {bool stalledExit = false}) async {
    final installed = await Directory(
      '${root.path}/$reviewWorkspacePluginId',
    ).create();
    // The pinned evaluator caches bridge types across compiler instances.
    // Compile this fixture once without types left by the stock frontends.
    final repository = repositoryRoot.path;
    final bytes = await (_reviewFixture ??= Isolate.run(() async {
      final program =
          (Compiler()
                ..addPlugin(flutterEvalPlugin)
                ..addPlugin(const MainContentDeclarations())
                ..addPlugin(const ContributionDeclarations())
                ..addPlugin(const EnvironmentAccessDeclarations())
                ..entrypoints.add(_reviewLibrary))
              .compile({
                'review_workspace': {'main.dart': _reviewSource},
                'adele_ui': {
                  for (final bridge in [
                    'main_content_bridge.dart',
                    'contribution_bridge.dart',
                    'environment_access_bridge.dart',
                  ])
                    bridge: await File(
                      '$repository/packages/ui/lib/$bridge',
                    ).readAsString(),
                },
              });
      return program.write();
    }));
    await File('${installed.path}/frontend.evc').writeAsBytes(bytes);
    await File(
      '${installed.path}/adele_plugin.installation.json',
    ).writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': reviewWorkspacePluginId,
          'version': '1',
          'displayName': 'Review',
        },
        'components': {
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': [
              {
                'role': 'mainContent',
                'extensionId': '$reviewWorkspacePluginId.main-content',
                'order': 400,
                'library': _reviewLibrary,
                'initialize': 'initializeReview',
                'entrypoint': 'reviewPane',
                'operations': {
                  'probe': 'probeReview',
                  'exit': stalledExit ? 'stalledExitReview' : 'exitReview',
                },
                'exitOperation': 'exit',
              },
            ],
          },
        },
      }),
    );
  }
}

Future<AppExitResponse> requestExitWithStalledCheck(WidgetTester tester) =>
    runZoned(
      tester.binding.handleRequestAppExit,
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          // Hold only the fixture's interpreted wait forever, without a live
          // timer. Native preflight and accepted-exit deadlines run normally.
          if (duration == const Duration(days: 1)) {
            return parent.createTimer(zone, Duration.zero, () {})..cancel();
          }
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );

const _reviewSource = r'''
import 'package:flutter/material.dart';
import 'package:adele_ui/main_content_bridge.dart';
import 'package:adele_ui/contribution_bridge.dart';
import 'package:adele_ui/environment_access_bridge.dart';

void initializeReview() {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  if (arguments == null || arguments.isNotEmpty) return;
  final environment = context['environmentKey'];
  if (readMainContentPaneId() != '') return;
  openMainContentPane('review', 'Review $environment', false);
}

Widget reviewPane() => ReviewPane();
class ReviewPane extends StatefulWidget {
  ReviewPane();
  @override
  State<ReviewPane> createState() => ReviewPaneState();
}
class ReviewPaneState extends State<ReviewPane> {
  String result = 'Not probed';
  bool disposed = false;
  Future<void> probe() async {
    final response = await invokeContributionOperation('probe', <String, dynamic>{
      'marker': 'review-probe',
    });
    final context = response['context'];
    final session = context['sessionId'];
    final task = context['taskId'];
    final strategy = context['strategyId'];
    final environment = context['environmentKey'];
    final pane = response['paneId'];
    final marker = response['marker'];
    final read = response['read'];
    final ok = read['ok'];
    final failure = read['failure'];
    final code = failure['code'];
    final message = 'Probe: $session/$task/$strategy/$environment; pane: $pane; '
        'marker: $marker; read: $ok/$code';
    if (!disposed && readContributionArguments() != null) {
      setState(() { result = message; });
    }
  }
  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final identity = readMainContentContext();
    final environment = identity['environmentKey'];
    final pane = readMainContentPaneId();
    final arguments = readContributionArguments();
    var count = -1;
    if (arguments != null) count = arguments.length;
    return Column(children: <Widget>[
      Text('View Environment: $environment; pane: $pane; arguments: $count'),
      TextButton(onPressed: () => probe(), child: Text('Probe review')),
      Text(result),
    ]);
  }
}

Future<Map<String, dynamic>> probeReview() async {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  final pane = readMainContentPaneId();
  var marker = '';
  if (arguments != null) marker = arguments['marker'];
  final read = await readEnvironmentTextFile('lib/task_answer.dart');
  return <String, dynamic>{
    'context': context, 'paneId': pane, 'marker': marker, 'read': read,
  };
}

Future<Map<String, dynamic>> exitReview() async {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  final pane = readMainContentPaneId();
  final contextCount = context.length;
  var argumentCount = -1;
  if (arguments != null) argumentCount = arguments.length;
  final active = arguments != null;
  final accepted = await confirmContribution(<String, dynamic>{
    'title': 'Leave the review workspace?',
    'message': 'Your review session is still open. Leave it now?\n'
        'Context: $contextCount; arguments: $argumentCount; active: $active; pane: $pane.',
    'acceptLabel': 'Leave review',
    'cancelLabel': 'Keep reviewing',
  });
  return <String, dynamic>{'accepted': accepted};
}

Future<Map<String, dynamic>> stalledExitReview() async {
  await Future.delayed(const Duration(days: 1));
  return <String, dynamic>{'accepted': true};
}
''';
