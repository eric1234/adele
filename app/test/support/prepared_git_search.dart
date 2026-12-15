import 'dart:ffi';
import 'dart:io';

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
