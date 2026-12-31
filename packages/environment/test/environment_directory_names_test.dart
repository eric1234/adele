import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

const _workspace = EnvironmentFileOrigin.workspace;
final _id = EnvironmentId('fixture');

EnvironmentDirectoryNamesRequest _request({
  String path = '',
  EnvironmentFileOrigin origin = _workspace,
  String? excluded,
}) => EnvironmentDirectoryNamesRequest(
  origin: origin,
  path: path,
  excludedComponent: excluded,
);

EnvironmentDirectoryNamesBatch _batch(
  int offset,
  List<String> names, {
  String path = '',
  EnvironmentFileOrigin origin = _workspace,
}) => EnvironmentDirectoryNamesBatch(
  origin: origin,
  path: path,
  offset: offset,
  names: names,
);

Map<String, Object?> _wire(EnvironmentDirectoryNamesBatch batch) => {
  'origin': batch.origin.name,
  'path': batch.path,
  'offset': batch.offset,
  'names': batch.names,
};

void main() {
  late _Names provider;
  late _Channel channel;
  late GeneratedEnvironmentProvider client;
  final first = _batch(0, ['one']);
  final end = _batch(1, []);
  final fullCount = [
    for (var n = 0; n < 4096; n += 256)
      _batch(n, List.generate(256, (i) => '${n + i}')),
  ];
  final fullBytes = [
    _batch(0, ['\u00e9' * 32768]),
    _batch(1, ['a' * 65536]),
  ];

  GeneratedEnvironmentProvider bind(_Base backend) {
    final dispatcher = EnvironmentProviderServiceDispatcher(
      EnvironmentProviderServiceAdapter(backend),
    );
    addTearDown(dispatcher.close);
    channel = _Channel(dispatcher);
    return GeneratedEnvironmentProvider(
      providerId: backend.providerId,
      service: EnvironmentProviderServiceClient(channel),
    );
  }

  setUp(() {
    provider = _Names();
    client = bind(provider);
  });

  test(
    'lazy, single subscription; generated transport freezes literal batches in order',
    () async {
      const path = '~/ \n*?[x]\\ ';
      final request = _request(path: path, excluded: '.GiT');
      final names = [
        'z',
        'Z',
        '.git',
        '\ufeff',
        '\ufffd',
        '\n',
        ' \\ ',
        '\u00e9',
        'e\u0301',
      ];
      final original = _batch(0, names, path: path);
      final next = names.length;
      final expected = names.toList();
      names.clear();
      expect(() => original.names.clear(), throwsUnsupportedError);
      provider.source = () => Stream.fromIterable([
        original,
        _batch(next, ['~'], path: path),
        _batch(next + 1, [], path: path),
      ]);
      final stream = client.streamDirectoryNames(_id, request);
      expect(provider.calls, 0);
      final result = await stream.toList();
      expect(() => stream.listen(null), throwsStateError);
      expect(provider.calls, 1);
      expect(provider.request, isNot(same(request)));
      expect(provider.request.path, path);
      expect(provider.request.excludedComponent, '.GiT');
      expect(result.first, isNot(same(original)));
      expect(() => result.first.names.clear(), throwsUnsupportedError);
      expect(result.map((b) => b.names), [
        expected,
        ['~'],
        <String>[],
      ]);
      expect(result.map((b) => b.offset), [0, next, next + 1]);
    },
  );

  test('empty and exact count, UTF-8 and path boundaries round trip', () async {
    for (final batches in [
      <EnvironmentDirectoryNamesBatch>[],
      fullCount,
      fullBytes,
    ]) {
      final count = batches.expand((b) => b.names).length;
      provider.source = () =>
          Stream.fromIterable([...batches, _batch(count, [])]);
      final results = await client
          .streamDirectoryNames(_id, _request())
          .toList();
      expect(results.last.names, isEmpty);
      expect(results.last.offset, count);
      expect(results.length, batches.length + 1);
    }
    final path = '\u00e9' * 4096;
    provider.source = () => Stream.value(_batch(0, [], path: path));
    await client
        .streamDirectoryNames(_id, _request(path: path, excluded: 'a' * 255))
        .single;
  });

  test('dispatch rejects malformed addresses before provider access', () async {
    const valid = {
      'origin': 'workspace',
      'path': '',
      'excludedComponent': null,
    };
    for (final request in [
      {...valid, 'origin': 'native'},
      {...valid, 'child': 'file'},
      for (final path in [
        '/a',
        '.',
        'a//b',
        'a/..',
        'a/',
        '\x00',
        '\ud800',
        '${'\u00e9' * 4096}x',
      ])
        {...valid, 'path': path},
      for (final excluded in ['', '..', 'a/b', '\udc00', '\u00e9' * 128])
        {...valid, 'excludedComponent': excluded},
    ]) {
      await expectLater(
        channel.stream('environment.streamDirectoryNames', {
          'environmentId': _id.value,
          'request': request,
        }).drain<void>(),
        throwsA(
          isA<_Failure>().having((e) => e.code, 'code', 'invalid_request'),
        ),
      );
    }
    expect(provider.calls, 0);
  });

  test(
    'malformed wire batches fail as protocol errors, never as partial success',
    () async {
      final valid = _wire(first);
      for (final bad in [
        {...valid, 'origin': 'native'},
        {...valid, 'path': '/file'},
        {...valid, 'offset': -1},
        {...valid, 'metadata': <String, Object?>{}},
        for (final names in [
          null,
          [1],
          List.generate(257, (i) => '$i'),
          ['\u00e9' * 32768, 'x'],
          for (final name in [
            '',
            '.',
            '..',
            '/',
            'a/b',
            'x\x00',
            '\ud800',
            '\udc00',
          ])
            [name],
        ])
          {...valid, 'names': names},
      ]) {
        channel.forged = Stream.fromIterable([bad, _wire(end)]);
        await expectLater(
          client.streamDirectoryNames(_id, _request()),
          emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
        );
      }
    },
  );

  test(
    'both adapters reject bad echoes, offsets, repeats, overflow and incomplete sequences',
    () async {
      final adapter = EnvironmentProviderServiceAdapter(provider);
      for (final sequence in <List<EnvironmentDirectoryNamesBatch>>[
        [],
        [first],
        [end],
        [first, _batch(0, [])],
        [first, _batch(2, [])],
        [_batch(0, [], origin: EnvironmentFileOrigin.home)],
        [_batch(0, [], path: '~')],
        [first, end, end],
        [
          first,
          end,
          _batch(1, ['two']),
        ],
        [
          _batch(0, ['one', 'one']),
          _batch(2, []),
        ],
        [
          first,
          _batch(1, ['one']),
          _batch(2, []),
        ],
        [
          ...fullCount,
          _batch(4096, ['more']),
        ],
        [
          ...fullBytes,
          _batch(2, ['x']),
          _batch(3, []),
        ],
      ]) {
        provider.source = () => Stream.fromIterable(sequence);
        channel.forged = Stream.fromIterable(sequence.map(_wire));
        for (final stream in [
          adapter.streamDirectoryNames(_id.value, _request()),
          client.streamDirectoryNames(_id, _request()),
        ]) {
          await expectLater(
            stream.toList(),
            throwsA(isA<AdeleProtocolException>()),
          );
        }
      }
    },
  );

  test(
    'bad sequence cancels an open source and stops even without cancelOnError',
    () async {
      for (final wire in [false, true]) {
        final cancelled = Completer<void>();
        final source = StreamController<EnvironmentDirectoryNamesBatch>(
          onCancel: cancelled.complete,
        );
        addTearDown(source.close);
        provider.source = () => source.stream;
        if (wire) channel.forged = source.stream.map(_wire);
        final stream = wire
            ? client.streamDirectoryNames(_id, _request())
            : EnvironmentProviderServiceAdapter(
                provider,
              ).streamDirectoryNames(_id.value, _request());
        final events = <Object>[];
        final done = Completer<void>();
        stream.listen(events.add, onError: events.add, onDone: done.complete);
        source
          ..add(end)
          ..add(first);
        await cancelled.future;
        await done.future;
        expect(events.single, isA<AdeleProtocolException>());
      }
    },
  );

  test(
    'late declared and transport failures survive even after the marker',
    () async {
      for (final prefix in [
        [first],
        [first, end],
      ]) {
        provider.source = () async* {
          yield* Stream.fromIterable(prefix);
          throw const EnvironmentFailure(
            code: 'unreadable',
            message: 'Unavailable.',
            details: {},
          );
        };
        await expectLater(
          client.streamDirectoryNames(_id, _request()).toList(),
          _fails('unreadable'),
        );
        final disconnected = StateError('Disconnected');
        channel.forged = (() async* {
          yield* Stream.fromIterable(prefix.map(_wire));
          throw disconnected;
        })();
        await expectLater(
          client.streamDirectoryNames(_id, _request()).toList(),
          throwsA(same(disconnected)),
        );
        channel.forged = null;
      }
    },
  );

  test(
    'early cancellation abandons completion and reaches the provider',
    () async {
      final cancelled = Completer<void>();
      final source = StreamController<EnvironmentDirectoryNamesBatch>(
        onCancel: cancelled.complete,
      );
      addTearDown(source.close);
      provider.source = () => source.stream;
      source.add(first);
      final iterator = StreamIterator(
        client.streamDirectoryNames(_id, _request()),
      );
      expect(await iterator.moveNext(), isTrue);
      await iterator.cancel();
      expect(cancelled.isCompleted, isTrue);
    },
  );

  test(
    'unsupported origin or absent facet fails without retry or substitution',
    () async {
      for (final origin in [
        EnvironmentFileOrigin.home,
        EnvironmentFileOrigin.filesystemRoot,
      ]) {
        await expectLater(
          client.streamDirectoryNames(_id, _request(origin: origin)).toList(),
          _fails('directory_names_unavailable'),
        );
      }
      expect(provider.calls, 2);
      await expectLater(
        bind(_Base()).streamDirectoryNames(_id, _request()).toList(),
        _fails('directory_names_unavailable'),
      );
    },
  );
}

Matcher _fails(String code) =>
    throwsA(isA<EnvironmentFailure>().having((e) => e.code, 'code', code));

class _Base implements EnvironmentProvider {
  @override
  final providerId = ProviderId('dev.adele.fixture');
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected provider call');
}

final class _Names extends _Base implements EnvironmentDirectoryNamesProvider {
  int calls = 0;
  late EnvironmentDirectoryNamesRequest request;
  late Stream<EnvironmentDirectoryNamesBatch> Function() source;

  @override
  Stream<EnvironmentDirectoryNamesBatch> streamDirectoryNames(
    EnvironmentId id,
    EnvironmentDirectoryNamesRequest request,
  ) {
    calls++;
    expect(id, _id);
    this.request = request;
    if (request.origin != _workspace) {
      throw const EnvironmentFailure(
        code: environmentDirectoryNamesUnavailableCode,
        message: 'Workspace only.',
        details: {},
      );
    }
    return source();
  }
}

final class _Channel implements AdeleStreamChannel {
  _Channel(this.dispatcher);
  final EnvironmentProviderServiceDispatcher dispatcher;
  Stream<Object?>? forged;
  int _id = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) =>
      fail('Unexpected unary call');

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) {
    expect(method, 'environment.streamDirectoryNames');
    return forged ?? _dispatch(method, payload);
  }

  Stream<Object?> _dispatch(
    String method,
    Map<String, Object?> payload,
  ) async* {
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
        await send('streamCredit');
        if (!await reader.moveNext() ||
            reader.current['kind'] == 'streamDone') {
          return;
        }
        if (reader.current['error'] case final Map<Object?, Object?> error) {
          throw _Failure(error);
        }
        yield reader.current['payload'];
      }
    } finally {
      await send('streamCancel');
      await reader.cancel();
      await frames.close();
    }
  }
}

final class _Failure implements AdeleRemoteFailure {
  _Failure(this.error);
  final Map<Object?, Object?> error;
  @override
  String? get declaredFailureType => error['declaredFailureType'] as String?;
  @override
  String get code => error['code']! as String;
  @override
  String get message => error['message']! as String;
  @override
  Map<String, Object?> get details =>
      Map<String, Object?>.from(error['details']! as Map);
}
