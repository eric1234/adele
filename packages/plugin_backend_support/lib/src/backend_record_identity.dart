const backendRecordMaxLocalIdLength = 64;
const backendRecordMaxTypeIdLength = 256;

final _localIdentity = RegExp(r'[a-z][a-z0-9]*(?:-[a-z0-9]+)*');
final _portableDevice = RegExp(r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$');
final _publicId = RegExp(
  r'[a-z][a-z0-9]*(?:-[a-z0-9]+)*(\.[a-z][a-z0-9]*(?:-[a-z0-9]+)*)+',
);

bool backendRecordTypeId(Object? value) =>
    value is String &&
    value.length <= backendRecordMaxTypeIdLength &&
    _publicId.matchAsPrefix(value)?.end == value.length;

bool backendRecordLocalId(Object? value, {bool portable = false}) =>
    value is String &&
    value.length <= backendRecordMaxLocalIdLength &&
    _localIdentity.matchAsPrefix(value)?.end == value.length &&
    (!portable || !_portableDevice.hasMatch(value));
