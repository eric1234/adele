import 'dart:convert';
import 'dart:io';

import 'package:adele_plugin_backend_support/backend_local_state.dart';
import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';

// Independent processes receive one production host location. Their CWD and
// development-only environment roots are intentionally unrelated to it.
Future<void> main(List<String> args) async {
  stdout.writeln('ready');
  if (stdin.readLineSync() != 'start') exit(1);
  final host = await resolveSiwcHostId(TestLocalState(args.single));
  stdout.writeln(sha256.convert(ascii.encode(host)));
  final dev = loadSiwcHostId(siwcDevelopmentDirectory());
  stdout.writeln(sha256.convert(ascii.encode(dev)));
}

final class TestLocalState implements BackendLocalStateService {
  const TestLocalState(this.root);
  final String root;
  @override
  Future<String> getLocalStateRoot() async => root;
}
