import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:test/test.dart';

void main() {
  test('record identities have value equality and distinct semantic types', () {
    final collection = RecordCollectionId('providers');
    final record = ConfigurationRecordId('providers');
    final field = RecordFieldId('providers');
    final slot = RecordCredentialSlotId('providers');
    final type = RecordTypeId('org.example.api');
    expect(collection, RecordCollectionId('providers'));
    expect(record, ConfigurationRecordId('providers'));
    expect(field, RecordFieldId('providers'));
    expect(slot, RecordCredentialSlotId('providers'));
    expect(type, RecordTypeId('org.example.api'));
    expect(collection, isNot(record));
    expect(record, isNot(field));
    expect(field, isNot(collection));
    expect(slot, isNot(field));
    expect(slot, isNot(record));
    expect(slot, isNot(collection));
    expect(type, isNot(PluginId(type.value)));
    expect(type, isNot(SettingId(type.value)));
    for (final pair in <(Object, Object)>[
      (collection, RecordCollectionId('providers')),
      (record, ConfigurationRecordId('providers')),
      (field, RecordFieldId('providers')),
      (slot, RecordCredentialSlotId('providers')),
      (type, RecordTypeId(type.value)),
    ]) {
      expect(pair.$1.hashCode, pair.$2.hashCode);
      expect({pair.$1, pair.$2}, hasLength(1));
    }
    expect(collection.toString(), collection.value);
    expect(record.toString(), record.value);
    expect(field.toString(), field.value);
    expect(slot.toString(), slot.value);
    expect(type.toString(), type.value);
  });

  test('local identities use bounded, exact lowercase ASCII grammar', () {
    for (final value in ['a', 'a1', 'a-1-b2', 'x' * 64, 'com0', 'lpt10']) {
      expect(RecordCollectionId(value).value, value);
      expect(ConfigurationRecordId(value).value, value);
      expect(RecordFieldId(value).value, value);
      expect(RecordCredentialSlotId(value).value, value);
    }
    for (final value in [
      '',
      'x' * 65,
      'A',
      '1a',
      '-a',
      'a-',
      'a--b',
      'a_b',
      'a.b',
      ' a',
      'a ',
      'a\n',
      'a\r',
      'a\u0000',
      'caf\u00e9',
      '../a',
      'a/b',
      r'a\b',
      'a:b',
      'a%2fb',
    ]) {
      expect(
        () => RecordCollectionId(value),
        throwsFormatException,
        reason: value,
      );
      expect(
        () => ConfigurationRecordId(value),
        throwsFormatException,
        reason: value,
      );
      expect(() => RecordFieldId(value), throwsFormatException, reason: value);
      expect(
        () => RecordCredentialSlotId(value),
        throwsFormatException,
        reason: value,
      );
    }
  });

  test('portable identities reject devices and their reserved aliases', () {
    for (final value in [
      'con',
      'prn',
      'aux',
      'nul',
      for (var number = 1; number <= 9; number++) ...[
        'com$number',
        'lpt$number',
      ],
      'CON',
      'Con',
      'nul.',
      'aux ',
      'con.txt',
      r'clock$',
      r'conin$',
      r'conout$',
      'com\u00b9',
      'lpt\u00b2',
      'com\u00b3',
    ]) {
      expect(
        () => RecordCollectionId(value),
        throwsFormatException,
        reason: value,
      );
      expect(
        () => ConfigurationRecordId(value),
        throwsFormatException,
        reason: value,
      );
    }
    expect(RecordFieldId('con').value, 'con');
    expect(RecordCredentialSlotId('con').value, 'con');
  });

  test('type identity uses public grammar and owner dot namespace', () {
    for (final id in ['', 'local', 'Org.example.api', 'org..example.api']) {
      expect(() => RecordTypeId(id), throwsFormatException);
    }
    for (final id in [
      'org.example',
      'org.example-other.api',
      'org.example2.api',
      'org.other.api',
    ]) {
      expect(() => _type(id: id), throwsArgumentError);
    }
    expect(_type(id: 'org.example.nested.api').owner, PluginId('org.example'));
  });

  test(
    'declarations copy ordered fields and preserve presentation metadata',
    () {
      final z = _field('z', const StringSettingType(), required: true);
      final a = _field('a', const BooleanSettingType());
      final input = <RecordFieldDefinition<Object>>[z, a];
      final type = _type(fields: input);
      input.clear();
      expect(type.fields, [z, a]);
      expect(() => type.fields.clear(), throwsUnsupportedError);
      expect(() => type.fields[0] = a, throwsUnsupportedError);
      expect(type.collection, RecordCollectionId('providers'));
      expect(type.collectionLabel, 'Providers');
      expect(type.label, '  API  ');
      expect(type.description, 'Type\nexplanation');
      expect(z.label, '  Field  ');
      expect(z.description, 'Field\nexplanation');
      expect(z.required, isTrue);
      expect(a.required, isFalse);
      expect(() => _type(fields: [z, z]), throwsArgumentError);
      expect(_type().fields, isEmpty);
      expect(type.displayField, isNull);
      expect(_type().displayField, isNull);
    },
  );

  final contributed = ContributedRecordFieldEditor(
    ExtensionId('org.example.editor'),
  );
  test('form behavior belongs directly to the declared record owner', () {
    final id = ExtensionId('org.example.form');
    expect(_type().formBehavior, isNull);
    expect(_type(formBehavior: id).formBehavior, id);
    for (final text in [
      'org.example',
      'org.example.child.form',
      'org.example-other.form',
      'org.other.form',
    ]) {
      expect(() => _type(formBehavior: ExtensionId(text)), throwsArgumentError);
    }
  });

  test('unsetLabel presents absence without adding a value or a default', () {
    final type = EnumSettingType([SettingEnumOption('one')]);
    final field = _field('choice', type, unsetLabel: 'Use default');
    expect(field.unsetLabel, 'Use default');
    expect(_field('choice', type).unsetLabel, isNull);
    expect(_type(fields: [field]).validate(_record, {}), isEmpty);
    expect(field.valueError('Use default'), isNotNull);
    expect(
      () => _field('choice', type, editor: contributed, unsetLabel: 'Default'),
      throwsArgumentError,
    );
    expect(
      () => _field('choice', type, required: true, unsetLabel: 'None'),
      throwsArgumentError,
    );
    expect(
      () => _field('choice', const StringSettingType(), unsetLabel: 'None'),
      throwsArgumentError,
    );
    for (final invalid in ['', ' ', 'No\nvalue']) {
      expect(
        () => _field('choice', type, unsetLabel: invalid),
        throwsArgumentError,
      );
    }
  });
  for (final editor in [null, RecordFieldEditor.markdown, contributed]) {
    test('${editor ?? 'no editor'} preserves strings and presence', () {
      for (final required in [false, true]) {
        final field = _field(
          'text',
          const StringSettingType(),
          required: required,
          editor: editor,
        );
        expect(field.editor, editor);
        final type = _type(fields: [field]);
        for (final value in [
          '',
          'org.example.unavailable',
          '  # Heading\r\n\r\n```unclosed\n',
        ]) {
          expect(type.validate(_record, {'text': value}), {'text': value});
        }
        if (required) {
          expect(
            () => type.validate(_record, {}),
            throwsA(_invalid('text', 'Required field is missing.')),
          );
        } else {
          expect(type.validate(_record, {}), isEmpty);
        }
        expect(
          () => type.validate(_record, {'text': null}),
          throwsA(_invalid('text', 'Expected a string.')),
        );
      }
    });
  }

  test('constrained fields distinguish absence from present invalid text', () {
    for (final required in [false, true]) {
      final field = _field(
        'name',
        StringSettingType.constrained(nonBlank: true),
        required: required,
      );
      final type = _type(fields: [field]);
      if (required) {
        expect(
          () => type.validate(_record, {}),
          throwsA(_invalid('name', 'Required field is missing.')),
        );
      } else {
        expect(type.validate(_record, {}), isEmpty);
      }
      const valid = {'name': '  Text\n'};
      expect(type.validate(_record, valid), valid);
      for (final (value, message) in [
        (null, 'Expected a string.'),
        ('', 'Must not be blank.'),
        ('\u00a0', 'Must not be blank.'),
      ]) {
        expect(field.valueError(value), message);
        expect(
          () => type.validate(_record, {'name': value}),
          throwsA(_invalid('name', message)),
        );
      }
    }
  });

  test('markdown rejects boolean, integer and string-enum fields', () {
    for (final type in <SettingType<Object>>[
      const BooleanSettingType(),
      IntegerSettingType(),
      EnumSettingType([SettingEnumOption('markdown')]),
    ]) {
      expect(_field('value', type).editor, isNull);
      expect(
        () => _field('value', type, editor: RecordFieldEditor.markdown),
        throwsA(isA<ArgumentError>().having((e) => e.name, 'name', 'editor')),
      );
    }
  });

  group('structured fields', () {
    final properties = <RecordFieldId, SettingType<Object>>{
      RecordFieldId('name'): const StringSettingType(),
      RecordFieldId('mode'): EnumSettingType([SettingEnumOption('simple')]),
      RecordFieldId('enabled'): const BooleanSettingType(),
      RecordFieldId('count'): IntegerSettingType(minimum: 0, maximum: 3),
    };
    final struct = StructuredRecordFieldType(properties);
    final field = _field('target', struct, required: true, editor: contributed);
    final type = _type(fields: [field]);
    const valid = {'count': 0, 'enabled': false, 'name': '', 'mode': 'simple'};

    test(
      'requires 1..16 scalar properties and a required, contributed field',
      () {
        final input = {
          for (var i = 0; i < 16; i++)
            RecordFieldId('k$i'): const StringSettingType(),
        };
        final declaration = StructuredRecordFieldType(input);
        input[RecordFieldId('extra')] = const StringSettingType();
        expect(() => StructuredRecordFieldType(input), throwsArgumentError);
        expect(declaration.properties.length, 16);
        expect(() => declaration.properties.clear(), throwsUnsupportedError);
        expect(() => StructuredRecordFieldType({}), throwsArgumentError);
        expect(
          () => _field('target', struct, editor: contributed),
          throwsArgumentError,
        );
        for (final editor in [null, RecordFieldEditor.markdown]) {
          expect(
            () => _field('target', struct, required: true, editor: editor),
            throwsArgumentError,
          );
        }
        expect(
          () => _type(fields: [field], displayField: field.id),
          throwsArgumentError,
        );
      },
    );

    test('validation snapshots the complete value in declaration order', () {
      final input = {...valid};
      final snapshot =
          type.validate(_record, {'target': input})['target']
              as Map<String, Object>;
      final fieldSnapshot = field.snapshotValue(input);
      input.clear();
      expect(snapshot.keys, ['name', 'mode', 'enabled', 'count']);
      expect(snapshot, valid);
      expect(fieldSnapshot, valid);
      expect(() => snapshot['name'] = 'other', throwsUnsupportedError);
      expect(() => fieldSnapshot.clear(), throwsUnsupportedError);
      expect(field.valueError(valid), isNull);
    });

    test('rejects incomplete, extra, null, nested or invalid components', () {
      for (final invalid in <Object?>[
        null,
        'not a map',
        [valid],
        {...valid}..remove('name'),
        {...valid, 'extra': true},
        {...valid, 1: 'bad key'}..remove('name'),
        {...valid, 'name': null},
        {
          ...valid,
          'name': {'nested': ''},
        },
        {...valid, 'name': <Object?>[]},
        {...valid, 'enabled': 0},
        {...valid, 'mode': 'other'},
        {...valid, 'count': 4},
        {...valid, 'count': 1.0},
      ]) {
        final error = field.valueError(invalid);
        expect(error, isNotNull);
        expect(() => field.snapshotValue(invalid), throwsArgumentError);
        expect(
          () => type.validate(_record, {'target': invalid}),
          throwsA(_invalid('target', error!)),
        );
      }
    });

    test('bounds structured strings in UTF-16 code units, not code points', () {
      final atLimit = '\u{1f600}' * (64 * 1024 ~/ 2);
      expect(field.snapshotValue({...valid, 'name': atLimit})['name'], atLimit);
      final tooLong = {...valid, 'name': '${atLimit}a'};
      const error = 'Property name exceeds 65536 UTF-16 code units.';
      expect(field.valueError(tooLong), error);
      expect(
        () => type.validate(_record, {'target': tooLong}),
        throwsA(_invalid('target', error)),
      );
      expect(
        _field('text', const StringSettingType()).valueError('${atLimit}a'),
        isNull,
      );
    });

    test(
      'attributes constrained component failures to the field and property',
      () {
        final selection = _field(
          'selection',
          StructuredRecordFieldType({
            RecordFieldId('provider'): StringSettingType.constrained(
              format: StringSettingFormat.adelePublicId,
            ),
            RecordFieldId('model'): StringSettingType.constrained(
              nonBlank: true,
              maxLength: 4,
              rejectAsciiControls: true,
            ),
          }),
          required: true,
          editor: contributed,
        );
        final declaration = _type(fields: [selection]);
        const value = {'provider': 'a.b', 'model': ' \u{1f680} '};
        expect(
          declaration.validate(_record, {'selection': value})['selection'],
          value,
        );
        for (final (property, invalid, reason) in [
          ('provider', 'private input', 'ADELE public ID'),
          ('model', ' \u00a0', 'blank'),
          ('model', '\u{1f680}\u{1f680}x', '4 UTF-16 code units'),
          ('model', 'a\x7fb', 'ASCII control'),
        ]) {
          final input = {...value, property: invalid};
          final error = selection.valueError(input);
          expect(
            error,
            allOf(
              contains('Property $property:'),
              contains(reason),
              isNot(contains(invalid)),
            ),
          );
          expect(
            () => selection.snapshotValue(input),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.message,
                'message',
                'Field selection: $error',
              ),
            ),
          );
          expect(
            () => declaration.validate(_record, {'selection': input}),
            throwsA(_invalid('selection', error!)),
          );
        }
      },
    );

    test('compares field snapshots by presence, keys and scalar values', () {
      expect(recordFieldValuesEqual(valid, field.snapshotValue(valid)), isTrue);
      expect(
        recordFieldValuesEqual(valid, {...valid, 'enabled': true}),
        isFalse,
      );
      expect(recordFieldValuesEqual({'x': 0}, {'y': 0}), isFalse);
      expect(recordFieldValuesEqual(valid, {}), isFalse);
      expect(recordFieldValuesEqual(valid, 'target'), isFalse);
      expect(recordFieldValuesEqual(false, false), isTrue);
      expect(recordFieldValuesEqual(null, null), isTrue);
      expect(recordFieldValuesEqual(null, ''), isFalse);
    });
  });

  test('a contributed editor does not change scalar validation', () {
    for (final (type, valid, invalid)
        in <(SettingType<Object>, Object, Object)>[
          (const StringSettingType(), '', false),
          (const BooleanSettingType(), false, 'false'),
          (IntegerSettingType(minimum: 1), 1, 0),
          (EnumSettingType([SettingEnumOption('one')]), 'one', 'two'),
        ]) {
      final field = _field('value', type, editor: contributed);
      final definition = _type(fields: [field]);
      expect(definition.validate(_record, {'value': valid}), {'value': valid});
      expect(
        () => definition.validate(_record, {'value': invalid}),
        throwsA(isA<InvalidRecordValue>()),
      );
    }
  });

  test('a contributed editor must be in the record type owner namespace', () {
    const owner = 'org.example.nested';
    RecordTypeDefinition withEditor(String id) => _type(
      id: '$owner.api',
      owner: owner,
      fields: [
        _field(
          'value',
          const BooleanSettingType(),
          editor: ContributedRecordFieldEditor(ExtensionId(id)),
        ),
      ],
    );
    expect(
      withEditor('$owner.ui-editor').fields.single.editor,
      ContributedRecordFieldEditor(ExtensionId('$owner.ui-editor')),
    );
    for (final id in [
      owner,
      '$owner.ui.editor',
      '$owner-other.editor',
      'org.example.editor',
      'org.other.editor',
    ]) {
      expect(() => withEditor(id), throwsArgumentError, reason: id);
    }
  });

  test(
    'credential slots are copied, ordered, immutable and duplicate-free',
    () {
      final z = _slot('z');
      final a = _slot('a', kind: RecordCredentialKind.managed);
      final slots = [z, a];
      final type = _type(credentialSlots: slots);
      slots.clear();
      expect(type.credentialSlots, [z, a]);
      expect(() => type.credentialSlots.clear(), throwsUnsupportedError);
      expect(() => type.credentialSlots[0] = a, throwsUnsupportedError);
      expect(type.fields, isEmpty);
      expect(type.validate(_record, {}), isEmpty);
      expect(_type().credentialSlots, isEmpty);
      expect(() => _type().credentialSlots.add(a), throwsUnsupportedError);
      expect(
        () => _type(credentialSlots: [a, _slot('a')]),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.name,
            'name',
            'credentialSlots',
          ),
        ),
      );
      expect(z.kind, RecordCredentialKind.secretText);
      expect(a.kind, RecordCredentialKind.managed);
    },
  );

  test('credential labels use bounded presentation text without coercion', () {
    for (final label in ['API key', '  Key  ', 'x' * 128, '\u00e9']) {
      expect(_slot('key', label: label).label, label);
    }
    for (final label in [
      '',
      ' ',
      '\t',
      'a\nb',
      'a\rb',
      'a\u0000b',
      'a\u007fb',
      'a\u0085b',
      'a\u009fb',
      'a\u2028b',
      'a\u2029b',
      'x' * 129,
    ]) {
      expect(
        () => _slot('key', label: label),
        throwsArgumentError,
        reason: label,
      );
    }
  });

  test('a presentation identifies one exact owned managed slot', () {
    RecordCredentialSlotDefinition managed(String slot, String presentation) =>
        _slot(
          slot,
          kind: RecordCredentialKind.managed,
          presentation: ExtensionId(presentation),
        );
    const id = 'org.example.status';
    final slot = managed('session', id);
    final type = _type(credentialSlots: [slot]);
    expect(type.credentialSlots.single.presentation, ExtensionId(id));
    expect(type.validate(_record, {}), isEmpty);
    expect(_slot('manual').presentation, isNull);
    expect(
      _slot('session', kind: RecordCredentialKind.managed).presentation,
      isNull,
    );
    expect(
      () => _slot('manual', presentation: ExtensionId(id)),
      throwsArgumentError,
    );
    expect(
      () => managed('session', 'org.example.${'a' * 256}'),
      throwsArgumentError,
    );
    for (final foreign in [
      'org.example',
      'org.example.sub.status',
      'org.example-other.status',
    ]) {
      expect(
        () => _type(credentialSlots: [managed('session', foreign)]),
        throwsArgumentError,
      );
    }
    expect(
      () => _type(credentialSlots: [slot, managed('other', id)]),
      throwsArgumentError,
    );
    expect(
      () => RecordCatalog([
        type,
        _type(id: 'org.example.other', credentialSlots: [slot]),
      ]),
      throwsArgumentError,
    );
    expect(
      RecordCatalog([
        type,
        _type(
          id: 'org.example.other',
          credentialSlots: [managed('session', 'org.example.other-status')],
        ),
      ]).definitions,
      hasLength(2),
    );
  });

  test('credential slots stay local to types and outside field values', () {
    final api = _type(
      fields: [_field('name', const StringSettingType(), required: true)],
      credentialSlots: [_slot('key'), _slot('token')],
    );
    final other = _type(
      id: 'org.example.other',
      credentialSlots: [_slot('key', label: 'Other key')],
    );
    final catalog = RecordCatalog([other, api]);
    expect(
      catalog.definition(api.id).credentialSlots.map((slot) => slot.id.value),
      ['key', 'token'],
    );
    expect(
      catalog.definition(other.id).credentialSlots.single.label,
      'Other key',
    );
    expect(api.fields.single.id, RecordFieldId('name'));
    final values = <String, Object?>{'name': 'Work', 'key': Object()};
    expect(api.validate(_record, values), {'name': 'Work'});
    expect(values, hasLength(2));
    expect(other.validate(_record, {}), isEmpty);
  });

  test(
    'display field references a required string without changing values',
    () {
      final name = _field('title', const StringSettingType(), required: true);
      final fields = <RecordFieldDefinition<Object>>[
        _field('enabled', const BooleanSettingType()),
        name,
      ];
      final type = _type(fields: fields, displayField: RecordFieldId('title'));
      fields.clear();
      expect(type.displayField, name.id);
      expect(type.fields.map((field) => field.id.value), ['enabled', 'title']);
      for (final value in ['', 'Work', '  ', 'Two\nlines\u0000']) {
        expect(type.validate(_record, {'title': value}), {'title': value});
      }
      expect(
        () => type.validate(_record, {}),
        throwsA(_invalid('title', 'Required field is missing.')),
      );
      expect(
        () => type.validate(_record, {'title': null}),
        throwsA(_invalid('title', 'Expected a string.')),
      );
    },
  );

  test('display field must reference a declared field', () {
    for (final fields in <List<RecordFieldDefinition<Object>>>[
      [],
      [_field('other', const StringSettingType(), required: true)],
    ]) {
      expect(
        () => _type(fields: fields, displayField: RecordFieldId('title')),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.name,
            'name',
            'displayField',
          ),
        ),
      );
    }
  });

  test('display field rejects optional strings and other scalar types', () {
    for (final scalar in <SettingType<Object>>[
      const StringSettingType(),
      const BooleanSettingType(),
      IntegerSettingType(),
      EnumSettingType([SettingEnumOption('name')]),
    ]) {
      for (final required in [false, true]) {
        if (required && scalar is StringSettingType) continue;
        expect(
          () => _type(
            fields: [_field('title', scalar, required: required)],
            displayField: RecordFieldId('title'),
          ),
          throwsA(
            isA<ArgumentError>().having(
              (error) => error.name,
              'name',
              'displayField',
            ),
          ),
          reason: '${scalar.runtimeType}, required=$required',
        );
      }
    }
  });

  group('initial filename', () {
    final source = _field('name', const StringSettingType(), required: true);
    final type = _type(fields: [source], filenameField: source.id);

    test(
      'only an explicit required ordinary string field can be the source',
      () {
        for (final field in <RecordFieldDefinition<Object>?>[
          null,
          _field('name', const StringSettingType()),
          _field('name', const BooleanSettingType(), required: true),
          _field('name', IntegerSettingType(), required: true),
          _field(
            'name',
            EnumSettingType([SettingEnumOption('a')]),
            required: true,
          ),
          _field(
            'name',
            StructuredRecordFieldType({
              RecordFieldId('a'): const StringSettingType(),
            }),
            required: true,
            editor: contributed,
          ),
        ]) {
          expect(
            () => _type(fields: [?field], filenameField: source.id),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.name,
                'name',
                'filenameField',
              ),
            ),
          );
        }
        final legacy = _type(fields: [source], displayField: source.id);
        expect(legacy.filenameField, isNull);
        expect(legacy.initialFileName(_record, {'name': 'Other'}), 'work.toml');
        expect(type.filenameField, source.id);
        expect(type.displayField, isNull);
      },
    );

    test('normalizes printable ASCII without changing the authored value', () {
      for (final (name, filename) in [
        ('OpenAI Work', 'openai-work.toml'),
        ('OPENAI WORK', 'openai-work.toml'),
        ('OpenAI -- Work', 'openai-work.toml'),
        ('OpenAI / Work', 'openai-work.toml'),
        ('  Architecture Reviewer  ', 'architecture-reviewer.toml'),
        ('GPT-5.4 Fast', 'gpt-5-4-fast.toml'),
        (r'../A\B?~', 'a-b.toml'),
        ('! LPT10 ', 'lpt10.toml'),
        ('${'a' * 62} / b!', '${'a' * 62}-b.toml'),
      ]) {
        final values = {'name': name};
        expect(type.initialFileName(_record, values), filename);
        expect(type.validate(_record, values), {'name': name});
      }
    });

    test(
      'rejects unusable stems only at creation and attributes the cause',
      () {
        for (final (name, reason) in [
          ('', 'letter'),
          ('  ', 'letter'),
          ('=/!', 'letter'),
          (' (3 Days)', 'letter'),
          for (final name in ['CON!', 'PRN', ' Aux ', 'NUL', 'COM1', 'LPT9'])
            (name, 'reserved'),
          ('${'a' * 63} / b', '64'),
          for (final invalid in [
            '\x00',
            '\t',
            '\n',
            '\x1f',
            '\x7f',
            '\u00e9',
            '\u212a',
            '\u{1f600}',
          ])
            ('A${invalid}B', 'printable ASCII'),
        ]) {
          final values = {'name': name};
          expect(type.validate(_record, values), values);
          expect(
            () => type.initialFileName(_record, values),
            throwsA(
              isA<InvalidRecordValue>()
                  .having((e) => e.collection, 'collection', type.collection)
                  .having((e) => e.recordId, 'recordId', _record)
                  .having((e) => e.fieldId, 'fieldId', source.id)
                  .having((e) => e.message, 'message', contains(reason)),
            ),
            reason: name,
          );
        }
      },
    );

    test('validates the source declaration before deriving the filename', () {
      final name = _field(
        'name',
        StringSettingType.constrained(maxLength: 4),
        required: true,
      );
      final type = _type(
        fields: [name],
        displayField: name.id,
        filenameField: name.id,
      );
      for (final (values, message) in <(Map<String, Object?>, String)>[
        ({}, 'Required field is missing.'),
        ({'name': null}, 'Expected a string.'),
        ({'name': 42}, 'Expected a string.'),
        ({'name': '   A!'}, 'Must be at most 4 UTF-16 code units.'),
      ]) {
        expect(
          () => type.initialFileName(_record, values),
          throwsA(_invalid('name', message)),
        );
      }
      expect(type.initialFileName(_record, {'name': ' A! '}), 'a.toml');
    });
  });

  test(
    'labels reuse presentation rules; description remains optional prose',
    () {
      for (final label in ['', ' ', 'a\nb', 'a\u0000b', 'a\u2028b']) {
        expect(() => _type(label: label), throwsArgumentError);
        expect(() => _type(collectionLabel: label), throwsArgumentError);
        expect(
          () => RecordFieldDefinition(
            id: RecordFieldId('x'),
            label: label,
            type: const StringSettingType(),
            required: false,
          ),
          throwsArgumentError,
        );
      }
      final field = RecordFieldDefinition(
        id: RecordFieldId('x'),
        label: 'X',
        type: const StringSettingType(),
        required: false,
      );
      expect(field.description, isNull);
    },
  );

  test(
    'known-field validation has no defaults, mutation, or unknown inspection',
    () {
      final type = _type(
        fields: [
          _field('z', const StringSettingType(), required: true),
          _field('a', const BooleanSettingType()),
          _field('absent', IntegerSettingType()),
        ],
      );
      final unknown = Object();
      final values = <String, Object?>{'unknown': unknown, 'a': false, 'z': ''};
      final validated = type.validate(_record, values);
      expect(validated, {'z': '', 'a': false});
      expect(validated.keys, ['z', 'a']);
      expect(values['unknown'], same(unknown));
      expect(values, hasLength(3));
      values['a'] = true;
      expect(validated['a'], isFalse);
      expect(() => validated.clear(), throwsUnsupportedError);
      expect(type.validate(_record, {'z': ' \n\u0000'})['z'], ' \n\u0000');
      expect(
        () => type.validate(_record, {}),
        throwsA(_invalid('z', 'Required field is missing.')),
      );
      expect(
        () => type.validate(_record, {'z': '', 'a': null}),
        throwsA(_invalid('a', 'Expected a boolean.')),
      );
    },
  );

  test('record scalars exactly reuse setting validation and messages', () {
    for (final (scalar, valid, failures)
        in <(SettingType<Object>, Object, Map<Object?, String>)>[
          (
            const BooleanSettingType(),
            false,
            {
              null: 'Expected a boolean.',
              'true': 'Expected a boolean.',
              1: 'Expected a boolean.',
            },
          ),
          (
            IntegerSettingType(minimum: 1, maximum: 3),
            2,
            {
              null: 'Expected a native Dart int.',
              2.0: 'Expected a native Dart int.',
              BigInt.one: 'Expected a native Dart int.',
              0: 'Must be at least 1.',
              4: 'Must be at most 3.',
            },
          ),
          (
            const StringSettingType(),
            '',
            {null: 'Expected a string.', true: 'Expected a string.'},
          ),
          (
            EnumSettingType([SettingEnumOption('stable', label: 'Display')]),
            'stable',
            {
              null: 'Expected a declared enum string.',
              'Display': 'Expected a declared enum string.',
              'other': 'Expected a declared enum string.',
            },
          ),
        ]) {
      final type = _type(fields: [_field('value', scalar, required: true)]);
      final setting = SettingDefinition(
        id: SettingId('org.example.value'),
        owner: SettingOwnerId('org.example'),
        label: 'Value',
        category: 'General',
        section: 'Values',
        type: scalar,
        defaultValue: valid,
      );
      expect(type.validate(_record, {'value': valid}), {'value': valid});
      for (final failure in failures.entries) {
        expect(
          () => type.validate(_record, {'value': failure.key}),
          throwsA(_invalid('value', failure.value)),
        );
        expect(
          () => setting.validate(failure.key),
          throwsA(
            isA<InvalidSettingValue>()
                .having((error) => error.id, 'id', setting.id)
                .having((error) => error.message, 'message', failure.value)
                .having(
                  (error) => error.toString(),
                  'diagnostic',
                  'InvalidSettingValue: ${setting.id}: ${failure.value}',
                ),
          ),
        );
      }
    }
    final integer = _type(fields: [_field('value', IntegerSettingType())]);
    for (final value in [-9223372036854775808, 9223372036854775807]) {
      expect(integer.validate(_record, {'value': value}), {'value': value});
    }
  });

  test(
    'catalog copies and sorts types and collections, not fields or labels',
    () {
      final z = _type(
        id: 'org.example.z',
        collection: 'accounts',
        collectionLabel: 'Accounts',
      );
      final a = _type(id: 'org.example.a');
      final input = [z, a];
      final catalog = RecordCatalog(input);
      input.clear();
      expect(catalog.definitions, [a, z]);
      expect(catalog.collections.map((id) => id.value), [
        'accounts',
        'providers',
      ]);
      expect(catalog.collectionLabel(a.collection), 'Providers');
      expect(catalog.definition(z.id), same(z));
      expect(() => catalog.definitions.clear(), throwsUnsupportedError);
      expect(() => catalog.collections.clear(), throwsUnsupportedError);
      expect(
        () => catalog.definition(RecordTypeId('org.example.unknown')),
        throwsA(isA<RecordTypeNotFound>()),
      );
      expect(
        () => catalog.collectionLabel(RecordCollectionId('unknown')),
        throwsArgumentError,
      );
      expect(RecordCatalog([]).definitions, isEmpty);
      expect(RecordCatalog([]).collections, isEmpty);
    },
  );

  test(
    'aggregation rejects duplicate types and conflicting collection labels',
    () {
      final type = _type(id: 'org.example.nested.api');
      final nested = _type(id: type.id.value, owner: 'org.example.nested');
      for (final definitions in [
        [type, type],
        [type, nested],
        [nested, type],
      ]) {
        expect(
          () => RecordCatalog(definitions),
          throwsA(
            isA<DuplicateRecordTypeId>()
                .having((error) => error.id, 'id', type.id)
                .having((error) => error.firstOwner, 'firstOwner', type.owner),
          ),
        );
      }
      final other = _type(
        id: 'org.example.other',
        collectionLabel: 'Different',
      );
      for (final definitions in [
        [type, other],
        [other, type],
      ]) {
        expect(
          () => RecordCatalog(definitions),
          throwsA(
            isA<ConflictingRecordCollectionLabel>()
                .having(
                  (error) => error.collection,
                  'collection',
                  type.collection,
                )
                .having((error) => error.first, 'first', 'Providers')
                .having((error) => error.second, 'second', 'Different'),
          ),
        );
      }
      expect(
        RecordCatalog([type, _type(id: 'org.example.other')]).collections,
        [type.collection],
      );
    },
  );

  test('record-wide failures do not pretend to identify a field', () {
    final error = InvalidRecordValue(
      RecordCollectionId('providers'),
      _record,
      null,
      'Bad header.',
    );
    expect(error.fieldId, isNull);
    expect(error.toString(), 'InvalidRecordValue: providers/work: Bad header.');
  });
}

final _record = ConfigurationRecordId('work');

Matcher _invalid(String field, String message) => isA<InvalidRecordValue>()
    .having(
      (error) => error.collection,
      'collection',
      RecordCollectionId('providers'),
    )
    .having((error) => error.recordId, 'recordId', _record)
    .having((error) => error.fieldId, 'fieldId', RecordFieldId(field))
    .having((error) => error.message, 'message', message)
    .having(
      (error) => error.toString(),
      'diagnostic',
      'InvalidRecordValue: providers/work: $field: $message',
    );

RecordFieldDefinition<T> _field<T extends Object>(
  String id,
  RecordFieldType<T> type, {
  bool required = false,
  RecordFieldEditor? editor,
  String? unsetLabel,
}) => RecordFieldDefinition(
  id: RecordFieldId(id),
  label: '  Field  ',
  description: 'Field\nexplanation',
  type: type,
  required: required,
  editor: editor,
  unsetLabel: unsetLabel,
);

RecordTypeDefinition _type({
  String id = 'org.example.api',
  String owner = 'org.example',
  String collection = 'providers',
  String collectionLabel = 'Providers',
  String label = '  API  ',
  Iterable<RecordFieldDefinition<Object>> fields = const [],
  RecordFieldId? displayField,
  RecordFieldId? filenameField,
  ExtensionId? formBehavior,
  Iterable<RecordCredentialSlotDefinition> credentialSlots = const [],
}) => RecordTypeDefinition(
  id: RecordTypeId(id),
  owner: PluginId(owner),
  collection: RecordCollectionId(collection),
  collectionLabel: collectionLabel,
  label: label,
  description: 'Type\nexplanation',
  fields: fields,
  displayField: displayField,
  filenameField: filenameField,
  formBehavior: formBehavior,
  credentialSlots: credentialSlots,
);

RecordCredentialSlotDefinition _slot(
  String id, {
  String label = 'API key',
  RecordCredentialKind kind = RecordCredentialKind.secretText,
  ExtensionId? presentation,
}) => RecordCredentialSlotDefinition(
  id: RecordCredentialSlotId(id),
  label: label,
  kind: kind,
  presentation: presentation,
);
