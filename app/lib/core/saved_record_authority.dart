part of 'global_settings_service.dart';

/// App-private presentation admission, separate from edit and credential access.
extension SavedRecordPresentations on GlobalSettingsService {
  ValueListenable<bool>? savedRecordAuthority(
    RecordView record,
    RecordTypeDefinition type,
    RecordCredentialSlotDefinition slot,
  ) {
    final authority = record._presentation;
    if (authority == null ||
        !authority.value ||
        !identical(_identity, record._owner) ||
        record.type != type.id ||
        record.collection != type.collection ||
        !identical(records.definition(record.type), type) ||
        slot.kind != RecordCredentialKind.managed ||
        slot.presentation == null ||
        !type.credentialSlots.any((declared) => identical(declared, slot))) {
      return null;
    }
    return authority;
  }

  RecordView _recordView(_RecordValues saved) {
    final mutation = saved.mutation;
    final authority = mutation == null
        ? null
        : _worker._savedRecords.issue(
            _owner,
            saved,
            mutation.$1,
            current:
                _closing == null &&
                _worker._failure == null &&
                !_recordLoads.containsKey(saved.collection) &&
                (_worker._mutationEpochs[mutation.$1] ?? 0) == mutation.$2,
          );
    return RecordView._(_identity, saved, authority);
  }
}

final class _SavedRecordAuthority extends ChangeNotifier
    implements ValueListenable<bool> {
  _SavedRecordAuthority(
    this.owner,
    this.collection,
    this.revision,
    this.marker,
  );

  final int owner;
  final RecordCollectionId collection;
  final int revision;
  final int marker;
  bool _current = true;
  @override
  bool get value => _current;

  void _notifyRetired() => notifyListeners();
}

// Only current, presentation-eligible worker revisions are retained. No path,
// document, association or protected material is needed on the UI isolate.
final class _SavedRecordAuthorities {
  final _current = <_SavedRecordAuthority>{};

  _SavedRecordAuthority issue(
    int owner,
    _RecordValues record,
    int marker, {
    required bool current,
  }) {
    final authority = _SavedRecordAuthority(
      owner,
      record.collection,
      record.revision,
      marker,
    ).._current = current;
    if (current) _current.add(authority);
    return authority;
  }

  void retireWhere(bool Function(_SavedRecordAuthority) matches) {
    final retired = _current.where(matches).toList();
    _current.removeAll(retired);
    // A withdrawal callback may try another slot synchronously.
    for (final authority in retired) {
      authority._current = false;
    }
    for (final authority in retired) {
      authority._notifyRetired();
    }
  }
}
