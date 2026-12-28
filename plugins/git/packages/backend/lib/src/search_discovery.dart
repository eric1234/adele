part of 'foreground_process.dart';

const _searchFlags = [
  '--no-config',
  '--hidden',
  '--no-ignore-parent',
  '--no-ignore-global',
  '--no-ignore-exclude',
  '--no-require-git',
  '--sort',
  'path',
  '--iglob',
  '!.git',
];
const _fileFlags = ['--files', '--null'];
const _contentFlags = ['--json', '--line-number', '--case-sensitive'];

// Explicit paths and positive globs can override ignores. Exclude immediate
// siblings along a workspace scope or beside a single external file instead.
Future<List<String>> _exclusions(
  Directory root,
  String relativePath,
  void Function() requireLive,
) async {
  final special = RegExp(r'[\\*?\[\]{},]');
  final filters = <String>[];
  var bytes = 0;
  var parent = root;
  for (final component in relativePath.split('/')) {
    requireLive();
    final replacementNames = <String>{};
    await for (final entry in parent.list(followLinks: false)) {
      requireLive();
      final name = p.basename(entry.path);
      // Directory.list replaces malformed UTF-8. A literal U+FFFD in an
      // existing name is valid unless another entry decodes to the same name.
      if (name.contains('\ufffd') &&
          (!replacementNames.add(name) ||
              await FileSystemEntity.type(entry.path, followLinks: false) ==
                  FileSystemEntityType.notFound)) {
        throw const EnvironmentFailure(
          code: 'search_traversal_failed',
          message: 'A scope exclusion cannot be represented literally.',
          details: {},
        );
      }
      if (name == component) continue;
      final path = p.relative(entry.path, from: root.path);
      final literal = path.replaceAllMapped(special, (m) => '\\${m[0]}');
      // A single brace alternative protects trailing whitespace from trimming.
      final filter = '--glob=!/{$literal}';
      bytes += utf8.encode(filter).length + 1;
      if (filters.length >= 2048 || bytes > 64 * 1024) {
        throw const EnvironmentFailure(
          code: 'search_scope_overflow',
          message:
              'The required scope exclusions exceeded the argument budget.',
          details: {},
        );
      }
      filters.add(filter);
    }
    parent = Directory(p.join(parent.path, component));
  }
  return filters;
}

const _searchUnavailable = EnvironmentFailure(
  code: environmentSearchUnavailableCode,
  message: 'This Environment has no supported search installation.',
  details: {},
);

EnvironmentFailure _searchFailure(EnvironmentFailure failure) {
  EnvironmentFailure mapped(String code, String message) => EnvironmentFailure(
    code: code,
    message: message,
    details: failure.details,
  );

  return switch (failure.code) {
    'system_program_unavailable' => mapped(
      _searchUnavailable.code,
      _searchUnavailable.message,
    ),
    'system_program_inspection_failed' => mapped(
      'search_inspection_failed',
      'The search installation could not be inspected.',
    ),
    'system_program_changed' => mapped(
      'search_installation_changed',
      'The search installation changed during discovery.',
    ),
    'system_program_launcher_unavailable' => mapped(
      'process_launcher_unavailable',
      'Search discovery requires a direct system launcher.',
    ),
    'system_program_root_changed' => mapped(
      'process_working_directory_changed',
      'The search root changed.',
    ),
    _ => failure,
  };
}

GitSystemProgramProbe _searchProbe(
  GitBufferedProcessSupervisor supervisor,
  EnvironmentId environmentId,
  WorktreeEnvironment environment,
  int Function() requireBinding,
) => GitSystemProgramProbe(
  supervisor: supervisor,
  environmentId: environmentId,
  environment: environment,
  requireBinding: requireBinding,
  program: 'rg',
  arguments: const [
    ..._searchFlags,
    '--no-ignore',
    ..._fileFlags,
    ..._contentFlags,
    '--glob=!/{probe}',
    '--version',
  ],
);

final _banner = RegExp(
  r'^ripgrep ([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?)(?: \(rev [0-9a-f]+\))?\r?$',
);

Future<EnvironmentSearchProfile> _searchProfile(
  GitSystemProgramProbe probe,
) async {
  final result = await probe.observe();
  if (result.exitCode != 0) {
    // rg uses 2 for argument errors. Do not mistake a signal, crash or
    // setsid handoff failure (including 126/127) for incompatibility.
    final diagnostic = utf8.decode(
      base64.decode(result.stderrBase64),
      allowMalformed: true,
    );
    if (result.exitCode == 2 &&
        diagnostic.startsWith('rg: unrecognized flag ')) {
      throw _searchUnavailable;
    }
    throw EnvironmentFailure(
      code: 'search_probe_failed',
      message: 'The search version probe failed.',
      details: {'exitCode': result.exitCode},
    );
  }
  final output = utf8.decode(
    base64.decode(result.stdoutBase64),
    allowMalformed: true,
  );
  final version = _banner.firstMatch(output.split('\n').first)?.group(1);
  if (version == null ||
      version.length > 64 ||
      result.stderrBase64.isNotEmpty) {
    throw _searchUnavailable;
  }
  final identity = sha256.convert(
    utf8.encode(
      jsonEncode([
        'git-search-v5',
        probe._owner._searchGeneration,
        probe._requireBinding(),
        probe._environmentId.value,
        probe._environment.root.path,
        probe._executable,
        result.stdoutBase64,
        probe._stat.mode,
        probe._stat.size,
        probe._stat.modified.microsecondsSinceEpoch,
        probe._stat.changed.microsecondsSinceEpoch,
      ]),
    ),
  );
  return EnvironmentSearchProfile(
    profileId: 'git-search-v5:$identity',
    engine: 'ripgrep',
    version: version,
  );
}
