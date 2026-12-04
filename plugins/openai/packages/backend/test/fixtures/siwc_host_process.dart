import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';

// Two independent development processes start from different working directories.
void main() {
  stdout.writeln('ready');
  if (stdin.readLineSync() != 'start') exit(1);
  final host = loadSiwcHostId(siwcDevelopmentDirectory());
  stdout.writeln(sha256.convert(ascii.encode(host)));
}
