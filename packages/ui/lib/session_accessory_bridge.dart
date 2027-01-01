/// Reads the Session ID captured for this interpreted accessory, not the
/// window's current selection. No native Session or execution authority is
/// exposed. During accepted exit only this frozen display value is retained.
String readSessionAccessorySessionId() {
  throw UnsupportedError('Interpreted Session accessory bridge only.');
}

/// Subscribe to coalesced invalidations for this accessory's declared
/// `observesRecordTypes`. Returns false without a live observation grant.
/// No initial event, replay or record data: obtain fresh state separately.
/// Keep the same callback object to unsubscribe; subscribing it twice is safe.
bool subscribeSessionAccessoryRecordChanges(void Function() listener) {
  throw UnsupportedError('Interpreted Session accessory bridge only.');
}

/// Cancel this listener, including pending delivery. Unknown listeners are safe.
void unsubscribeSessionAccessoryRecordChanges(void Function() listener) {
  throw UnsupportedError('Interpreted Session accessory bridge only.');
}
