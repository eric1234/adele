import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  final profile = EnvironmentSearchProfile(
    profileId: 'v1',
    engine: 'test',
    version: '1',
  );
  final environment = EnvironmentId('env/A %2F?#\u00e9');
  const path = 'a b/\u96ea/%2F/%2e%2e/#?';
  final targets = <Uri>{};
  test(
    'operation, origin, Environment and literal components survive URI transport',
    () {
      for (final op in ToolSearchOperation.values) {
        for (final input in [
          '',
          '~/',
          '/',
          './~/$path',
          '~/$path',
          '/$path',
          '/~/$path',
        ]) {
          final query = ToolSearchQuery.normalize(op, profile, {
            'pattern': '~/*',
            'path': input,
          });
          final target = query.target(environment);
          expect(targets.add(target.uri), isTrue);
          expect(target.uri.pathSegments, [
            'environment:${environment.value}',
            op.name,
            query.scope.origin.name,
            ...query.scope.path.split('/'),
          ]);
          expect(EffectTarget.fromJson(target.toJson()).uri, target.uri);
          expect(
            query.target(EnvironmentId('..')).uri.pathSegments.first,
            'environment:..',
          );
          expect(query.scope.render(), input);
          expect(
            target.scope,
            input.startsWith('/') || input.startsWith('~/')
                ? FileSystemScope.external
                : FileSystemScope.workspace,
          );
        }
      }
    },
  );

  test(
    'only supplied context survives normalization and both content routes',
    () {
      for (final path in ['', './~/a', '~/a', '/a']) {
        for (final radius in [null, 0, 1, 5]) {
          final proposed = {'path': path, 'pattern': 'x', 'context': ?radius};
          final query =
              ToolSearchQuery.normalize(
                    ToolSearchOperation.content,
                    profile,
                    proposed,
                  )
                  as ToolContentSearch;
          expect(query.arguments.snapshot, {
            ...proposed,
            'includeIgnored': false,
          });
          final applied =
              query.workspaceRequest?.context ?? query.externalRequest.context;
          expect(applied, radius ?? 0);
          expect(
            query.target(environment).uri,
            ToolSearchQuery.normalize(ToolSearchOperation.content, profile, {
              'path': path,
              'pattern': 'x',
            }).target(environment).uri,
          );
          for (final changed in [null, 0, 1, 5, 1.0, 0.0, true]) {
            if (changed is! double && changed == radius) continue;
            final candidate = CanonicalToolArguments({
              'path': path,
              'pattern': 'x',
              'includeIgnored': false,
              'context': ?changed,
            });
            expect(
              () => query.validateSnapshot(candidate),
              throwsFormatException,
            );
          }
        }
      }
    },
  );

  for (final op in ToolSearchOperation.values) {
    ToolSearchQuery normalize(Map<String, Object?> proposed) =>
        ToolSearchQuery.normalize(op, profile, proposed);
    test('$op honors omitted limit and normalizes only proposed scope', () {
      final root = normalize({'pattern': '~/* '});
      expect(root.arguments.snapshot, {
        'pattern': '~/* ',
        'path': '',
        'includeIgnored': false,
      });
      expect(
        switch (root) {
          ToolFileDiscovery() => root.workspaceRootRequest!.limit,
          ToolContentSearch() => root.workspaceRequest!.limit,
        },
        op == ToolSearchOperation.discovery
            ? environmentFileDiscoveryLimit
            : environmentContentSearchLimit,
      );
      final query = normalize({
        'path': './~//./sdk',
        'pattern': ' x ',
        'includeIgnored': true,
        'limit': 3,
      });
      expect(query.arguments.snapshot, {
        'path': './~/sdk',
        'pattern': ' x ',
        'includeIgnored': true,
        'limit': 3,
      });
      expect(query.scope.path, '~/sdk');
      expect(query.scope.origin, EnvironmentFileOrigin.workspace);
      expect(
        () => query.arguments.snapshot['limit'] = 4,
        throwsUnsupportedError,
      );
      for (final bad in [
        {'pattern': 'x'},
        {'pattern': 'x', 'includeIgnored': false},
        {'pattern': 'x', 'path': ''},
        {...query.arguments.snapshot, 'path': './~//sdk'},
        {...query.arguments.snapshot, 'limit': 3.0},
      ]) {
        expect(
          () => ToolSearchQuery.canonical(
            op,
            profile,
            CanonicalToolArguments(bad),
          ),
          throwsFormatException,
        );
      }
    });

    test(
      '$op rejects invalid types, selectors and invalid Environment requests',
      () {
        for (final bad in <Map<String, Object?>>[
          {'pattern': null},
          {'pattern': 1},
          {'pattern': ''},
          {'pattern': 'x' * 513},
          {'pattern': '\u0000'},
          {
            'pattern': op == ToolSearchOperation.discovery
                ? '/glob'
                : 'two\nlines',
          },
          {'path': null},
          {'path': true},
          {'path': '~/../sdk'},
          {'path': '/${'a' * 4097}'},
          {'includeIgnored': null},
          {'includeIgnored': 'true'},
          for (final limit in [null, 0, -1, 101, 1.0, '1']) {'limit': limit},
          for (final radius in [
            null,
            false,
            true,
            -1,
            6,
            1.0,
            0.0,
            '1',
            if (op == ToolSearchOperation.discovery) ...[0, 1, 5],
          ])
            {'context': radius},
          for (final key in [
            'operation',
            'expectedProfileId',
            'profile',
            'environmentId',
            'provider',
            'grant',
            'scope',
            'extra',
          ])
            {key: 'x'},
        ]) {
          expect(
            () => normalize({'pattern': 'x', ...bad}),
            throwsFormatException,
            reason: '$bad',
          );
        }
        expect(() => normalize({}), throwsFormatException);
      },
    );
  }
}
