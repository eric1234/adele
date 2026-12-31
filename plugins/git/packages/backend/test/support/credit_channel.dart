import 'dart:async';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

final class CreditChannel implements AdeleStreamChannel {
  CreditChannel(this.dispatcher);
  final EnvironmentProviderServiceDispatcher dispatcher;
  int _id = 0;
  int credits = 0;

  Object? _decode(Map<String, Object?> response) {
    if (response['error'] case final Map<Object?, Object?> error) {
      throw PluginRemoteFailure(
        code: error['code'] as String,
        message: error['message'] as String,
        details: Map<String, Object?>.from(error['details'] as Map),
        declaredFailureType: error['declaredFailureType'] as String?,
      );
    }
    return response['payload'];
  }

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    final response = await dispatcher.dispatch({
      'kind': 'request',
      'requestId': _id++,
      'method': method,
      'payload': payload,
    });
    return _decode(response);
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) async* {
    final id = _id++;
    final frames = StreamController<Map<String, Object?>>();
    final reader = StreamIterator(frames.stream);
    Future<void> send(String kind) => dispatcher.handle({
      'kind': kind,
      'requestId': id,
      if (kind == 'streamOpen') ...{'method': method, 'payload': payload},
      if (kind == 'streamCredit') 'credit': 1,
    }, frames.add);
    try {
      await send('streamOpen');
      while (true) {
        credits++;
        await send('streamCredit');
        if (!await reader.moveNext()) return;
        if (reader.current['kind'] == 'streamDone') return;
        yield _decode(reader.current);
      }
    } finally {
      await send('streamCancel');
      await reader.cancel();
      await frames.close();
    }
  }
}
