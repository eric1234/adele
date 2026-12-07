part of 'backend_credential_host_test.dart';

void _managedCases() {
  late _ManagedFixture f;
  setUp(() async {
    f = _ManagedFixture();
    await f.prepare();
  });

  test(
    'startup captures its own worker observation with only managed authority',
    () async {
      final edit = await f.create('work', manual: true);
      await f.connection.close();
      await f.host.close();
      f.storage.calls.clear();
      await f.startGeneration(
        beforeManagedCapture: () async {
          // This record was not a member of the ordinary startup snapshot.
          await f.create('later', ready: false);
          await File(
            '${File(f.settings.filePath).parent.path}/accounts/invalid.toml',
          ).writeAsString('invalid = [');
        },
      );
      final startup = f.startupPayload;
      expect(
        startup.keys,
        unorderedEquals(['capture', 'records', 'isComplete']),
      );
      final records = startup['records']! as List<Map<String, Object>>;
      expect(records.map((r) => r['id']), ['later', 'work']);
      expect(startup['isComplete'], isFalse);
      expect(jsonEncode(startup), isNot(contains('invalid.toml')));
      expect(jsonEncode(startup), isNot(contains(_secret)));
      final managed = {
        ..._selection,
        'capture': startup['capture'],
        'slot': 'session',
      };
      _expectDenied(
        await f.request('readCapturedCredential', {...managed, 'slot': 'key'}),
        'notAuthorized',
      );
      _expectDenied(
        await f.request('managedRead', {...managed, 'slot': 'ungranted'}),
        'notAuthorized',
      );
      _expectDenied(
        await f.request('readCredential', {..._selection, 'recordId': 'later'}),
        'notAuthorized',
      );
      await expectLater(
        f.service.readStartupCredential(
          f.reader.startupManaged!,
          collection: 'accounts',
          recordType: _type,
          recordId: 'work',
          slot: 'key',
          validateGeneration: () {},
        ),
        throwsA(
          isA<AdeleCredentialFailure>().having(
            (e) => e.kind,
            'kind',
            AdeleCredentialFailureKind.notAuthorized,
          ),
        ),
      );
      await expectLater(
        f.host.createStartupManagedCapture(),
        throwsA(isA<AdeleCredentialFailure>()),
      );
      expect(f.storage.calls, isEmpty);
      await f.observe({
        ...managed,
        'recordId': 'later',
      }, state: 'notConfigured');
      await f.observe(managed);
      expect(await f.request('readCredential', _selection), {
        'secret': 'manual-value',
      });

      // The actual worker never published an edit baseline for either scan.
      await f.settings.updateRecord(edit, {'name': 'changed'});
      _expectDenied(
        await f.request('managedRead', managed),
        'staleConfiguration',
      );
      await f.release(managed);
      await f.connection.close();
      await f.host.close();
      await f.startGeneration(beforeManagedCapture: () async {});
      _expectDenied(await f.request('managedRead', managed), 'notAuthorized');
      await f.observe({...managed, 'capture': f.startupPayload['capture']});
    },
  );

  test(
    'pending, installed and draining startup share the live capture bound',
    () async {
      await f.create('work', manual: true);
      await f.connection.close();
      await f.host.close();
      f.storage.calls.clear();
      final gate = f.reader.startupDelivery = _Gate();
      addTearDown(gate.release);
      final starting = f.startGeneration(beforeManagedCapture: () async {});
      await Future.any([
        gate.entered.future,
        starting.then((_) => fail('Missing capture')),
      ]);
      for (var n = 1; n < BackendCredentialHost.maxCaptures; n++) {
        await f.select();
      }
      Future<void> full() async => _expectDenied(
        await f.request('captureCurrentConfiguration', {}),
        'credentialAccessFailed',
      );
      await full();
      gate.release();
      await starting;
      await full();
      expect(f.storage.calls, isEmpty);
      final selected = {
        ..._selection,
        'capture': f.startupPayload['capture'],
        'slot': 'session',
      };
      final reading = f.storage.block('read');
      final pending = f.request('managedRead', selected);
      await reading.expectEntered(pending);
      await f.release(selected);
      await full();
      reading.release();
      _expectDenied(await pending, 'staleConfiguration');
      await f.reader.startupRelease!;
      await f.select();
      expect(await f.request('readCredential', _selection), {
        'secret': 'manual-value',
      });
      await full();
    },
  );

  test(
    'startup worker enumeration failure rejects the actual start before ready',
    () async {
      await f.connection.close();
      await f.host.close();
      final obstruction = File(
        '${File(f.settings.filePath).parent.path}/accounts',
      );
      await expectLater(
        f.startGeneration(
          beforeManagedCapture: () async {
            await obstruction.parent.create(recursive: true);
            await obstruction.writeAsString(_nativeDiagnostic);
          },
        ),
        throwsA(
          isA<AdeleCredentialFailure>().having(
            (e) => e.kind,
            'kind',
            AdeleCredentialFailureKind.credentialAccessFailed,
          ),
        ),
      );
      _expectDenied(
        await f.request('managedRead', {}),
        'generationUnavailable',
      );
      expect(f.storage.calls, isEmpty);
      await f.host.close();
      // Failed start left neither a registered generation nor a consumed slot on
      // the replacement connection; no restart of the worker or host process.
      await obstruction.delete();
      await f.startGeneration(beforeManagedCapture: () async {});
      expect(f.startupPayload['isComplete'], isTrue);
      expect(f.startupPayload['records'], isEmpty);
    },
  );

  test(
    'only an exact live capture, grant, selector and handle authorize use',
    () async {
      await f.create('work');
      await f.create('personal');
      f.storage.calls.clear();
      final selection = await f.select();
      final sibling = await f.select();
      final ordinary = await f.settings.loadCurrentRecords(
        f.catalog,
        f.installation,
      );
      final copied = StartupRecordsView.fromProjection(
        f.catalog,
        f.installation,
        records: ordinary.records,
      );
      for (final view in [ordinary, copied]) {
        f.reader.substitutedView = view;
        final untrusted = await f.select();
        _expectDenied(
          await f.request('managedRead', untrusted),
          'notAuthorized',
        );
      }
      f.reader.substitutedView = null;
      for (final invalid in [
        for (final field in selection.keys) {...selection}..remove(field),
        for (final field in selection.keys)
          {
            ...selection,
            field: [field],
          },
        for (final field in [
          'owner',
          'reference',
          'generation',
          'context',
          'serviceId',
          'path',
          'storageKey',
          'revision',
          'records',
        ])
          {...selection, field: _nativeDiagnostic},
        {...selection, 'collection': 'other'},
        {...selection, 'recordType': '$_plugin.child.account'},
        {...selection, 'recordId': 'absent'},
        for (final slot in ['key', 'unconsumed', 'ungranted'])
          {...selection, 'slot': slot},
        {...selection, 'capture': ordinary.records},
      ]) {
        _expectDenied(await f.request('managedRead', invalid), 'notAuthorized');
      }
      _expectDenied(
        await f.request('readCapturedCredential', selection),
        'notAuthorized',
      );
      _expectDenied(
        await f.request('readCredential', {...selection}..remove('capture')),
        'notAuthorized',
      );
      expect(f.storage.calls, isEmpty);

      final observation = await f.observe(selection);
      final reservation = await f.begin(selection, observation);
      f.storage.calls.clear();
      for (final other in [
        sibling,
        {...selection, 'slot': 'secondary'},
        {...selection, 'recordId': 'personal'},
      ]) {
        _expectDenied(
          await f.request('managedForget', {
            ...other,
            'observation': observation,
          }),
          'staleObservation',
        );
        _expectDenied(
          await f.request('managedAbandon', {
            ...other,
            'reservation': reservation,
          }),
          'retiredReservation',
        );
      }
      for (final (field, method) in [
        ('observation', 'managedBegin'),
        ('reservation', 'managedConfirmNoEffect'),
      ]) {
        for (final bad in [
          '',
          'A' * 32,
          'a' * 31,
          '${'a' * 32}\n',
          1,
          selection['capture'],
          null,
        ]) {
          _expectDenied(
            await f.request(method, {...selection, field: bad}),
            'notAuthorized',
          );
        }
        _expectDenied(
          await f.request(method, {
            ...selection,
            field: field == 'observation' ? reservation : observation,
          }),
          field == 'observation' ? 'staleObservation' : 'retiredReservation',
        );
      }
      _expectDenied(
        await f.request('managedBeginRecovery', {
          ...selection,
          'observation': observation,
        }),
        'staleObservation',
      );
      for (final invalid in ['', '\x00', '\ud800', '\u00e9' * 32769, 1, null]) {
        _expectDenied(
          await f.request('managedCommit', {
            ...selection,
            'reservation': reservation,
            'payload': invalid,
          }),
          'invalidPayload',
        );
      }
      expect(f.storage.calls, isEmpty);
      await f.done('managedConfirmNoEffect', {
        ...selection,
        'reservation': reservation,
      });
      await f.done('managedReleaseObservation', {
        ...selection,
        'observation': observation,
      });
      await f.release(selection);
      _expectDenied(
        await f.request('managedRead', selection),
        'staleConfiguration',
      );
      await f.observe(sibling);
    },
  );

  test(
    'conditional attachment, local establishment and removal never recapture',
    () async {
      await f.create('work', ready: false);
      final absent = await f.select();
      final observation = await f.observe(absent, state: 'notConfigured');
      // The outer payload passes the wire byte bound; its escaped protected envelope does not.
      f.storage.calls.clear();
      _expectDenied(
        await f.request('managedAttach', {
          ...absent,
          'observation': observation,
          'payload': '"' * 32768,
        }),
        'invalidPayload',
      );
      expect(f.storage.calls, isEmpty);
      await f.done('managedAttach', {
        ...absent,
        'observation': observation,
        'payload': _secret,
      });
      _expectDenied(
        await f.request('managedRead', absent),
        'staleConfiguration',
      );
      final configured = await f.select();
      final ready = await f.observe(configured);
      final ref = f.storage.values.keys.single;
      f.storage.values.remove(ref);
      final missing = await f.observe(configured, state: 'missingLocally');
      await f.done('managedEstablish', {
        ...configured,
        'observation': missing,
        'payload': _replacement,
      });
      expect(f.storage.values.keys.single, ref);
      _expectDenied(
        await f.request('managedForget', {...configured, 'observation': ready}),
        'staleObservation',
      );
      final replaced = await f.observe(configured, payload: _replacement);
      await f.done('managedForget', {...configured, 'observation': replaced});
      expect(f.storage.values, isEmpty);
      _expectDenied(
        await f.request('managedRead', configured),
        'staleConfiguration',
      );
      await f.observe(await f.select(), state: 'notConfigured');
    },
  );

  test(
    'verified state changes preserve unrelated manual and ordinary edit authority',
    () async {
      final record = await f.create('work', manual: true);
      final selection = await f.select();
      final observed = await f.observe(selection);
      final mutation = await f.begin(selection, observed);
      _expectDenied(await f.request('managedRead', selection), 'busy');
      _expectDenied(
        await f.request('managedBegin', {
          ...selection,
          'observation': observed,
        }),
        'busy',
      );
      await f.done('managedConfirmNoEffect', {
        ...selection,
        'reservation': mutation,
      });
      _expectDenied(
        await f.request('managedBegin', {
          ...selection,
          'observation': observed,
        }),
        'staleObservation',
      );
      _expectDenied(
        await f.request('managedCommit', {
          ...selection,
          'reservation': mutation,
          'payload': _replacement,
        }),
        'retiredReservation',
      );
      final next = await f.begin(selection, await f.observe(selection));
      await f.done('managedCommit', {
        ...selection,
        'reservation': next,
        'payload': _replacement,
      });
      await f.observe(selection, payload: _replacement);
      final manual = await f.request('readCapturedCredential', {
        ...selection,
        'slot': 'key',
      });
      expect(manual['secret'] == 'manual-value', isTrue);
      await f.settings.updateRecord(record, {'name': 'Changed'});
      _expectDenied(
        await f.request('managedRead', selection),
        'staleConfiguration',
      );
    },
  );

  test(
    'lost acknowledgments reconcile actual local state, not the external outcome',
    () async {
      await f.create('work');
      final selection = await f.select();
      final observed = await f.observe(selection);
      f.storage.loseWriteAck = true;
      _expectDenied(
        await f.request('managedBegin', {
          ...selection,
          'observation': observed,
        }),
        'reconciliationRequired',
      );
      _expectDenied(
        await f.request('managedRead', selection),
        'reconciliationRequired',
      );
      final interrupted = await f.observe(
        selection,
        state: 'interrupted',
        reconcile: true,
      );
      _expectDenied(
        await f.request('managedBegin', {
          ...selection,
          'observation': interrupted,
        }),
        'recoveryRequired',
      );
      final recovery = await f.begin(selection, interrupted, recovery: true);
      _expectDenied(
        await f.request('managedConfirmNoEffect', {
          ...selection,
          'reservation': recovery,
        }),
        'notAuthorized',
      );
      await f.done('managedAbandon', {...selection, 'reservation': recovery});
      final again = await f.begin(
        selection,
        await f.observe(selection, state: 'interrupted'),
        recovery: true,
      );
      f.storage.loseWriteAck = true;
      _expectDenied(
        await f.request('managedCommit', {
          ...selection,
          'reservation': again,
          'payload': _replacement,
        }),
        'reconciliationRequired',
      );
      _expectDenied(
        await f.request('managedCommit', {
          ...selection,
          'reservation': again,
          'payload': _replacement,
        }),
        'retiredReservation',
      );
      _expectDenied(
        await f.request('managedRead', selection),
        'reconciliationRequired',
      );
      await f.observe(selection, payload: _replacement, reconcile: true);
    },
  );

  test(
    'a record edit between verified admission and delivery abandons the grant',
    () async {
      final original = await f.create('work');
      final selection = await f.select();
      final gate = f.reader.beforeDelivery = _Gate();
      addTearDown(gate.release);
      final pending = f.request('managedBegin', {
        ...selection,
        'observation': await f.observe(selection),
      });
      await gate.expectEntered(pending);
      final current = await f.settings.updateRecord(original, {
        'name': 'Edited',
      });
      gate.release();
      _expectDenied(await pending, 'staleConfiguration');
      // Only current authority may recover; the caller never got the earlier grant.
      await f.service.observeInterruptedManaged(current, _managedSlot);
      f.reader.beforeDelivery = null;
      await f.observe(await f.select(), state: 'interrupted');
    },
  );

  test(
    'releasing one capture abandons its reservation but not a sibling reservation',
    () async {
      await f.create('work');
      await f.create('personal');
      final first = await f.select();
      final other = await f.select('personal');
      final removed = await f.begin(first, await f.observe(first));
      final kept = await f.begin(other, await f.observe(other));
      await f.release(first);
      _expectDenied(
        await f.request('managedConfirmNoEffect', {
          ...first,
          'reservation': removed,
        }),
        'staleConfiguration',
      );
      await f.done('managedCommit', {
        ...other,
        'reservation': kept,
        'payload': _replacement,
      });
      await f.observe(other, payload: _replacement);
      await f.observe({...other, 'recordId': 'work'}, state: 'interrupted');
    },
  );

  for (final retire in [false, true]) {
    final action = retire ? 'generation retirement' : 'capture release';
    for (final phase in [
      'association lock acquisition',
      'admission preflight',
      'admission write',
      'mutation delivery',
      'recovery delivery',
      'settlement preflight',
      'settlement write',
    ]) {
      test(
        '$action during $phase fences delivery and drains only admitted work',
        () async {
          final record = await f.create('work');
          final selection = await f.select();
          final sibling = await f.select();
          final recovery = phase == 'recovery delivery';
          if (recovery) {
            final mutation = await f.begin(
              selection,
              await f.observe(selection),
            );
            await f.done('managedAbandon', {
              ...selection,
              'reservation': mutation,
            });
          }
          final delivery = phase.endsWith('delivery');
          final acquiring = phase == 'association lock acquisition';
          final settlement = phase.startsWith('settlement');
          if (delivery) {
            final gate = f.reader.beforeDelivery = _Gate();
            addTearDown(gate.release);
          }
          final observed = await f.observe(
            selection,
            state: recovery ? 'interrupted' : 'ready',
          );
          final reservation = settlement
              ? await f.begin(selection, observed)
              : null;
          final gate =
              f.reader.beforeDelivery ??
              (acquiring
                  ? _Gate()
                  : f.storage.block(
                      phase.endsWith('write') ? 'write' : 'contains',
                    ));
          f.storage.calls.clear();
          Future<Map<String, Object?>> request() => settlement
              ? f.request('managedCommit', {
                  ...selection,
                  'reservation': reservation,
                  'payload': _replacement,
                })
              : f.request(recovery ? 'managedBeginRecovery' : 'managedBegin', {
                  ...selection,
                  'observation': observed,
                });
          final caller = Zone.current;
          if (acquiring) addTearDown(gate.release);
          final pending = acquiring
              ? IOOverrides.runZoned(
                  request,
                  createDirectory: (path) {
                    final real = caller.run(() => Directory(path));
                    return path == f.localStateRoot
                        ? _HeldDirectory(real, gate)
                        : real;
                  },
                )
              : request();
          await gate.expectEntered(pending);
          // A competing owner or duplicate settlement must not disturb the admitted lock.
          if (settlement) {
            _expectDenied(
              await f.request('managedAbandon', {
                ...selection,
                'reservation': reservation,
              }),
              'retiredReservation',
            );
          }
          Future<void>? closing;
          var drained = false;
          if (retire) {
            f.connection.revokeInfrastructureContext();
            closing = f.host.close().then((_) => drained = true);
          } else {
            await f.release(selection);
          }
          final fenced = retire
              ? 'generationUnavailable'
              : 'staleConfiguration';
          _expectDenied(await f.request('managedRead', selection), fenced);
          if (!acquiring) {
            // A retired caller cannot release exclusion while local work is
            // still in flight (including a verified but undelivered grant).
            await expectLater(
              f.service.readManaged(record, _managedSlot),
              throwsA(
                isA<RecordCredentialFailure>().having(
                  (failure) => failure.kind,
                  'kind',
                  RecordCredentialFailureKind.busy,
                ),
              ),
            );
          }
          expect(drained, isFalse);
          gate.release();
          _expectDenied(await pending, fenced);
          if (closing != null) await closing;
          expect(
            f.storage.calls.where((op) => op == 'write').length,
            (phase == 'mutation delivery' || phase.endsWith('write')) ? 1 : 0,
          );
          f.reader.beforeDelivery = null;
          // Prove that the trusted lock was released. Use the original Settings
          // owner even after backend retirement; no coordinator restart or retry.
          if (acquiring ||
              phase == 'settlement write' ||
              phase == 'admission preflight') {
            final ready = await f.service.readManaged(record, _managedSlot);
            expect(
              ready.secret!.reveal() == (settlement ? _replacement : _secret),
              isTrue,
            );
            if (!retire) {
              await f.observe(sibling, payload: ready.secret!.reveal());
            }
          } else {
            await f.service.observeInterruptedManaged(record, _managedSlot);
            if (!retire) await f.observe(sibling, state: 'interrupted');
          }
        },
      );
    }
  }

  test(
    'replacement generation cannot replay retired evidence or reservation',
    () async {
      await f.create('work');
      final oldScope = await f.select();
      final oldObservation = await f.observe(oldScope);
      final oldReservation = await f.begin(oldScope, oldObservation);
      await f.connection.close();
      await f.host.close();
      await f.startGeneration();
      final current = await f.select();
      f.storage.calls.clear();
      _expectDenied(await f.request('managedRead', oldScope), 'notAuthorized');
      _expectDenied(
        await f.request('managedBegin', {
          ...current,
          'observation': oldObservation,
        }),
        'staleObservation',
      );
      _expectDenied(
        await f.request('managedAbandon', {
          ...current,
          'reservation': oldReservation,
        }),
        'retiredReservation',
      );
      expect(f.storage.calls, isEmpty);
      final interrupted = await f.observe(current, state: 'interrupted');
      await f.done('managedForget', {...current, 'observation': interrupted});
      expect(f.storage.values, isEmpty);
    },
  );

  test(
    'observation bound includes allocations pending and draining across captures',
    () async {
      expect(BackendCredentialHost.maxManagedObservations, 32);
      await f.create('work');
      await f.create('personal', ready: false);
      final kept = await f.select('personal');
      final retiring = await f.select();
      final observations = {
        for (var i = 1; i < BackendCredentialHost.maxManagedObservations; i++)
          await f.observe(kept, state: 'notConfigured'),
      };
      expect(
        observations,
        hasLength(BackendCredentialHost.maxManagedObservations - 1),
      );
      final gate = f.storage.block('read');
      final pending = f.request('managedRead', retiring);
      await gate.expectEntered(pending);
      _expectDenied(await f.request('managedRead', kept), 'busy');
      await f.release(retiring);
      _expectDenied(await f.request('managedRead', kept), 'busy');
      gate.release();
      _expectDenied(await pending, 'staleConfiguration');
      await f.observe(kept, state: 'notConfigured');
      _expectDenied(await f.request('managedRead', kept), 'busy');
      await f.done('managedReleaseObservation', {
        ...kept,
        'observation': observations.first,
      });
      await f.observe(kept, state: 'notConfigured');
    },
  );

  test(
    'reservation bound includes pending grant and does not evict live reservations',
    () async {
      const limit = BackendCredentialHost.maxManagedReservations;
      expect(limit, 8);
      for (var i = 0; i <= limit; i++) {
        await f.create('r$i');
      }
      final kept = await f.select('r0');
      final retiring = await f.select('r${limit - 1}');
      final selections = [
        for (var i = 0; i <= limit; i++)
          i == limit - 1 ? retiring : {...kept, 'recordId': 'r$i'},
      ];
      final observations = [
        for (final scope in selections) await f.observe(scope),
      ];
      final retained = [
        for (var i = 0; i < limit - 1; i++)
          await f.begin(selections[i], observations[i]),
      ];
      final gate = f.storage.block('write');
      final pending = f.request('managedBegin', {
        ...retiring,
        'observation': observations[limit - 1],
      });
      await gate.expectEntered(pending);
      final last = {...selections.last, 'observation': observations.last};
      _expectDenied(await f.request('managedBegin', last), 'busy');
      await f.release(retiring);
      _expectDenied(await f.request('managedBegin', last), 'busy');
      gate.release();
      _expectDenied(await pending, 'staleConfiguration');
      await f.begin(selections.last, observations.last);
      for (var i = 0; i < retained.length; i++) {
        await f.done('managedConfirmNoEffect', {
          ...selections[i],
          'reservation': retained[i],
        });
      }
    },
  );

  test(
    'outstanding operation limit includes queued and draining calls',
    () async {
      const limit = BackendCredentialHost.maxManagedOperations;
      expect(limit, 16);
      await f.create('work');
      for (var i = 1; i <= limit; i++) {
        await f.create('r$i', ready: false);
      }
      final kept = await f.select('r$limit');
      final retiring = await f.select();
      final gate = f.storage.block('read');
      final blocked = f.request('managedRead', retiring);
      await gate.expectEntered(blocked);
      final queued = [
        for (var i = 1; i < limit; i++)
          f.observe({...kept, 'recordId': 'r$i'}, state: 'notConfigured'),
      ];
      _expectDenied(await f.request('managedRead', kept), 'busy');
      await f.release(retiring);
      _expectDenied(await f.request('managedRead', kept), 'busy');
      gate.release();
      _expectDenied(await blocked, 'staleConfiguration');
      expect((await Future.wait(queued)).toSet(), hasLength(limit - 1));
      await f.observe(kept, state: 'notConfigured');
    },
  );
}
