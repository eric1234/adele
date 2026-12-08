import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:test/test.dart';

void main() {
  final uri = Uri.parse(
    'https://auth.example.test/authorize?response_type=code&state=a%20b',
  );

  for (final (platform, executable) in [
    ('linux', 'xdg-open'),
    ('macos', 'open'),
  ]) {
    test(
      '$platform passes the entire URL as one argument to $executable',
      () async {
        final calls = <(String, List<String>)>[];
        await DesktopOpenAiBrowserLauncher(
          operatingSystem: platform,
          processStarter: (command, arguments) async =>
              calls.add((command, arguments)),
        ).open(uri);

        final (command, arguments) = calls.single;
        expect(command, executable);
        expect(arguments, [uri.toString()]);
      },
    );
  }

  test('Windows opens the URL natively without spawning a command', () async {
    final opened = <Uri>[];
    await DesktopOpenAiBrowserLauncher(
      operatingSystem: 'windows',
      processStarter: (_, _) => fail('Windows must not spawn a command.'),
      windowsUrlOpener: (value) async => opened.add(value),
    ).open(uri);

    expect(opened, [uri]);
  });
}
