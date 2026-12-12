/// A component-local association between durable IDs and live runtime objects.
final class LiveObjectRegistry<Id extends Object, Value extends Object> {
  final Map<Id, ({Value value, int revision})> _objects = {};
  int _revision = 0;

  int get length => _objects.length;

  bool contains(Id id) => _objects.containsKey(id);

  void bind(Id id, Value value) {
    if (_objects.containsKey(id)) {
      throw StateError('A live object is already bound for $id.');
    }
    _objects[id] = (value: value, revision: ++_revision);
  }

  /// Local to this registry. Unbinding and rebinding even the very same
  /// instance invalidates observations made under its earlier binding.
  int? bindingRevision(Id id) => _objects[id]?.revision;

  Value resolve(Id id) {
    final Value? value = _objects[id]?.value;
    if (value == null) {
      throw StateError('No live object is bound for $id.');
    }
    return value;
  }

  Value? unbind(Id id) => _objects.remove(id)?.value;

  void clear() => _objects.clear();
}
