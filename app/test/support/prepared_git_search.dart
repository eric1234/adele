import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../tools/desktop_artifact_cache.dart';
import '../../../tools/git_pty_artifact.dart';
import 'git_worktree_fixture.dart';

/// Skip only for missing local prerequisites, never on provider failure or CI.
String? get stockSearchSkipReason {
  if (Platform.environment['ADELE_REQUIRE_RIPGREP'] == '1') return null;
  if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
    return 'Stock search requires Linux x64.';
  }
  for (final path in ['/usr/bin/rg', '/usr/local/bin/rg']) {
    final file = File(path);
    if (file.existsSync() && file.resolveSymbolicLinksSync() == path) {
      return null;
    }
  }
  return 'Requires a compatible direct system ripgrep installation.';
}

Future<DesktopGitHelper> prepareTestGitHelper(
  Directory repository,
  DesktopArtifactCache checkout,
) async {
  final data = await Directory.systemTemp.createTemp('adele-git-data-');
  addTearDown(() => data.delete(recursive: true));
  expect((await Process.run('chmod', ['700', data.path])).exitCode, 0);
  return DesktopGitHelper.prepare(
    repositoryRoot: repository,
    checkout: checkout,
    nativeIdentity: await gitPtyBuildIdentity(repository),
    environment: {'XDG_DATA_HOME': data.path},
  );
}

/// Reuse the launcher's verified helper and digest across Git generations in
/// suites which compile their own AOT artifacts rather than a full deployment.
Future<List<String>> prepareGitSearchArguments(Directory repository) async {
  final root = await Directory.systemTemp.createTemp('adele-git-search-');
  addTearDown(() => root.delete(recursive: true));
  return withDesktopArtifactCache(root, (cache) async {
    final helper = await prepareTestGitHelper(repository, cache);
    final file = await helper.publish();
    final startup = jsonDecode(await file.readAsString()) as Map;
    return (startup[gitPluginId] as List).cast<String>();
  });
}
