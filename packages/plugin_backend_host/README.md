# Plugin Backend Host

`plugin_backend_host` is the internal shared AOT process that loads one external
Dart isolate group per running backend. The [process entrypoint](bin/adele_backend_host.dart)
reads framed commands from stdin, reserves stdout for protocol frames, and
writes diagnostics to stderr. [`AdeleBackendHost`](lib/src/backend_host.dart)
owns isolate ports, routing and cleanup. This is neither a sandbox nor one OS
process per plugin.

The [runtime connection](../plugin_runtime/lib/src/backend_connection.dart)
launches this process and owns the application side of each connection. Plugin
authors use [public backend support](../plugin_backend_support/README.md), not
this executable. The shared host does not discover installations, choose stock
plugins, resolve configuration, grant services or own live registries.

## Trace a backend startup

1. `startPlugin` supplies the artifact URI, plugin ID and runtime-issued
   generation. The host passes the argument strings to `Isolate.spawnUri`
   without interpreting them. Before spawning, it validates and copies the
   explicit settings map and nonsecret records list (even when empty), plus
   `startupManagedCapture` if supplied. Fresh plain containers cross the isolate
   boundary. The bootstrap carries the default configuration context and a
   required infrastructure context even when the runtime grants no services.
   The [settings](test/backend_settings_test.dart) and [records tests](test/backend_records_test.dart)
   distinguish malformed start data from a failure inside plugin code.
2. `_PluginIsolate.start` waits for a command port and an exact backend protocol
   match, watching for an error, early exit or timeout. The host validates the
   backend's capability and extension advertisements and forwards them on
   `pluginReady` for that connection. Either list may be omitted, meaning none
   of that kind; neither supplies the plugin's identity. If the handshake fails,
   the host cleans up that isolate, not its peers. [Readiness is not registration](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#from-readiness-to-registration).

## Follow a call across the host

Forward unary calls and server streams map a runtime request ID to the target
isolate's request ID. An optional invocation context on a forward unary request
travels separately from the payload and configured route. For reverse calls,
the host stamps the plugin ID and generation from the **sending isolate**, and
maps replies back to that isolate, never to a new occupant of the same plugin
ID. Reverse unary requests and stream opens share a strictly increasing ID
sequence per generation. Streams use one-item credit and explicit cancellation.
Reverse replies bypass the lifecycle queue so stopping one plugin does not
block a response another plugin is waiting for.

Routing is not authorization. The runtime checks the context, generation and
allowed service; an [invocation grant](../../docs/architecture/contracts-and-capabilities/operation-authority.md)
lasts for an operation, while an [infrastructure grant](../../docs/architecture/contracts-and-capabilities/infrastructure-access.md)
belongs to a generation. For wire changes, check the [shared frame codec](../plugin_runtime/lib/src/backend_host_protocol.dart)
and [partial, batched and oversized frame tests](test/frame_codec_test.dart).
Rebuild runtime, host and plugin snapshots together: [exact version matches](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy)
do not guarantee compatibility with earlier development artifacts.

## Stop and diagnose failures

- **One call or stream.** An oversized unary plugin result becomes a bounded
  `response_too_large` reply; an unencodable result is `response_encoding_failed`.
  Neither retires the plugin. A malformed, correlated reverse unary reply gets
  `invalid_host_response` without logging its payload. A bad forward stream
  item can fail just its stream if the producer settles cancellation; ignoring
  that cancellation past the cleanup deadline retires the isolate.
- **One generation.** Unexpected isolate exit reports `pluginFailed` with its
  pending request IDs and removes its reverse routes. Other backends stay
  usable. A same-ID restart has fresh ports and cannot inherit late replies.
  On deliberate stop, the host removes reverse routes, cancels active forward
  streams and requests shutdown. **Acknowledgement is not exit**: the host has
  separate deadlines for the reply and the isolate's exit. It kills an isolate
  that misses either and reports `pluginStopped` only after observing exit. The
  [real AOT lifecycle and routing tests](test/plugin_termination_test.dart)
  exercise crash, restart, cancellation and an isolate that acknowledges but hangs.
- **Shared process.** Corrupt stdin framing or loss of the host affects all its
  connections. For example, a runtime reply on a live reverse stream naming
  the wrong generation is a shared protocol failure; malformed reverse calls
  from a backend retire only that isolate. `shutdownHost`
  stops the backends before `hostStopped`; stdin EOF also runs full cleanup,
  without that reply. The [EOF test](test/stdin_eof_test.dart) closes stdin
  while a backend is active and waits for the process to exit.

The focused repository target is `dart tools/adele.dart test --target plugin_backend_host`.
