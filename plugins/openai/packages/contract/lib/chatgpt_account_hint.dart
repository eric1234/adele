/// A bounded, single-line display/login hint, not proof of account ownership.
bool isChatGptAccountHint(String value) {
  if (value.length > 254 ||
      RegExp(r'[\p{C}\p{Z}]', unicode: true).hasMatch(value)) {
    return false;
  }
  final at = value.indexOf('@');
  return at > 0 && at < value.length - 1 && at == value.lastIndexOf('@');
}
