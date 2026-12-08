import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

abstract interface class OpenAiBrowserLauncher {
  Future<void> open(Uri uri);
}

typedef OpenAiBrowserProcessStarter =
    Future<void> Function(String executable, List<String> arguments);
typedef OpenAiWindowsUrlOpener = Future<void> Function(Uri uri);

final class DesktopOpenAiBrowserLauncher implements OpenAiBrowserLauncher {
  const DesktopOpenAiBrowserLauncher({
    String? operatingSystem,
    OpenAiBrowserProcessStarter? processStarter,
    OpenAiWindowsUrlOpener? windowsUrlOpener,
  }) : _operatingSystem = operatingSystem,
       _processStarter = processStarter,
       _windowsUrlOpener = windowsUrlOpener;

  final String? _operatingSystem;
  final OpenAiBrowserProcessStarter? _processStarter;
  final OpenAiWindowsUrlOpener? _windowsUrlOpener;

  @override
  Future<void> open(Uri uri) async {
    final String operatingSystem = _operatingSystem ?? Platform.operatingSystem;
    if (operatingSystem == 'windows') {
      await (_windowsUrlOpener ?? _openWithWindowsShell)(uri);
      return;
    }
    final (String, List<String>) command = switch (operatingSystem) {
      'macos' => ('open', <String>[uri.toString()]),
      _ => ('xdg-open', <String>[uri.toString()]),
    };
    await (_processStarter ?? _startDetached)(command.$1, command.$2);
  }
}

Future<void> _startDetached(String executable, List<String> arguments) async {
  await Process.start(executable, arguments, mode: ProcessStartMode.detached);
}

Future<void> _openWithWindowsShell(Uri uri) async {
  final HRESULT comResult = CoInitializeEx(COINIT_APARTMENTTHREADED);
  if (comResult.isError && comResult != RPC_E_CHANGED_MODE) {
    throw WindowsException(comResult);
  }
  final bool uninitializeCom = comResult.isOk;
  final PWSTR encodedUri = uri.toString().toPwstr(allocator: calloc);
  final Pointer<SHELLEXECUTEINFO> info = calloc<SHELLEXECUTEINFO>();
  try {
    info.ref
      ..cbSize = sizeOf<SHELLEXECUTEINFO>()
      // Dart console isolates have no Windows message loop.
      ..fMask =
          0x00000100 // SEE_MASK_NOASYNC
      ..lpFile = encodedUri
      ..nShow = SW_SHOWNORMAL;
    final Win32Result<bool> result = ShellExecuteEx(info);
    if (!result.value) {
      throw WindowsException(result.error.toHRESULT());
    }
  } finally {
    calloc.free(info);
    calloc.free(encodedUri);
    if (uninitializeCom) CoUninitialize();
  }
}
