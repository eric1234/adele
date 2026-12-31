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
Future<List<String>> searchExclusions(
  String relativePath,
  VisitChildNames visitNames,
) async {
  if (relativePath.isEmpty) return const [];
  final special = RegExp(r'[\\*?\[\]{},]');
  final filters = <String>[];
  var bytes = 0;
  var parent = '';
  for (final component in relativePath.split('/')) {
    final prefix = parent.isEmpty ? '' : '$parent/';
    await visitNames(parent, (name) {
      if (name == component) return;
      final path = '$prefix$name';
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
    });
    parent = '$prefix$component';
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
    'unrepresentable_directory_name' => mapped(
      'search_traversal_failed',
      'A scope exclusion cannot be represented literally.',
    ),
    environmentSystemProgramUnavailableCode => mapped(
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
  request: EnvironmentSystemProgramRequest(
    program: 'rg',
    arguments: const [
      ..._searchFlags,
      '--no-ignore',
      ..._fileFlags,
      ..._contentFlags,
      '--glob=!/{probe}',
      '--version',
    ],
  ),
);

final _banner = RegExp(
  r'^ripgrep ([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?)(?: \(rev [0-9a-f]+\))?\r?$',
);

Future<EnvironmentSearchProfile> _searchProfile(
  GitSystemProgramProbe probe,
) async {
  final result = await probe._run();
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
  return EnvironmentSearchProfile(
    profileId: probe._identity('git-search-v5', [result.stdoutBase64]),
    engine: 'ripgrep',
    version: version,
  );
}
