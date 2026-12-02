import 'dart:async';
import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../../app/test/support/prepared_console_fixture.dart';
import '../../../../../../app/test/support/prepared_terminal_installation.dart';

void main() {
  final repositoryRoot = Directory.current.parent.parent.parent.parent;
  late Directory temporary;
  late PreparedPluginCatalog catalog;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('prepared-console-');
    catalog = await prepareTerminalInstallation(
      repositoryRoot: repositoryRoot,
      temporary: temporary,
    );
  });
  tearDownAll(() => temporary.delete(recursive: true));

  late PreparedConsoleFixture fixture;
  setUp(() async {
    fixture = PreparedConsoleFixture();
    await fixture.frontends.start(catalog);
    await nextEventTurn();
  });
  tearDown(() => fixture.close());

  test(
    'Console-action Command uses canonical context and shares Terminal numbering',
    () async {
      final command = CommandResolver(fixture.extensions).discover().single;
      final console = fixture.extensions.discover(consoleContributions).single;
      expect(command.id, CommandId('$terminalPluginId.new-terminal'));
      expect(command.label, console.value.actions.single.label);
      expect(command.availability, CommandAvailability.hidden);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      fixture.controller.setSession(
        Session(
          id: fixture.sessionA.id,
          taskId: fixture.sessionA.taskId,
          strategyId: fixture.sessionA.strategyId,
        ),
      );
      expect(command.availability, CommandAvailability.hidden);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      fixture.controller.setSession(fixture.sessionA);
      fixture.controller.setVisible(false);
      fixture.host.environmentAvailable = false;
      expect(command.availability, CommandAvailability.disabled);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      fixture.host.environmentAvailable = true;
      for (var i = 0; i < 3; i++) {
        expect(command.availability, CommandAvailability.enabled);
        expect(
          command.binding.value.availability(),
          CommandAvailability.enabled,
        );
      }
      expect(fixture.controller.visible, isFalse);
      expect(fixture.provider.restores, 0);
      expect(fixture.provider.requests, isEmpty);
      expect(fixture.owners, isEmpty);

      await command.invoke();
      expect(fixture.controller.visible, isTrue);
      expect(fixture.controller.selectedTab!.metadata.title, 'Terminal 1');
      expect(fixture.provider.requests.single.$1, fixture.additional.id);
      expect(
        fixture.provider.requests.single.$2.launchKind,
        EnvironmentTerminalLaunchKind.defaultShell,
      );
      expect(fixture.terminals.forEnvironment(fixture.primary.id), isEmpty);
      await fixture.createTerminal();
      expect(fixture.controller.selectedTab!.metadata.title, 'Terminal 2');
      fixture.controller.setVisible(false);
      await command.invoke();
      expect(fixture.controller.selectedTab!.metadata.title, 'Terminal 3');
      expect(fixture.controller.eligibleTabs, hasLength(3));
      expect(fixture.provider.requests.map((request) => request.$1), [
        fixture.additional.id,
        fixture.additional.id,
        fixture.additional.id,
      ]);
      expect(fixture.provider.restores, 1);
      expect(fixture.controller.warning, isNull);
    },
  );

  test(
    'live close cancellation preserves authority; accepted close releases once',
    () async {
      await fixture.createTerminal();
      final tab = fixture.controller.selectedTab!;
      final owner = fixture.owners.single;
      var prompts = 0;
      await fixture.controller.closeTab(tab, (message) async {
        prompts++;
        expect(message.message, contains('may have running work'));
        return false;
      });
      expect(fixture.provider.closes, isEmpty);
      expect(owner.write('still live', isActive: () => true), isTrue);
      await nextEventTurn();
      expect(fixture.provider.writes, [('resource-1', 'still live')]);
      final confirmation = Completer<bool>();
      final closing = fixture.controller.closeTab(tab, (_) {
        prompts++;
        return confirmation.future;
      });
      expect(
        fixture.controller.closeTab(
          tab,
          (_) async => throw StateError('duplicate'),
        ),
        same(closing),
      );
      fixture.provider.output('resource-1', '\x1b]2;renamed\x07');
      await nextEventTurn();
      expect(tab.metadata.title, 'renamed');
      confirmation.complete(true);
      await closing;
      expect(prompts, 2);
      expect(fixture.provider.closes, ['resource-1']);
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.owners, isEmpty);
      expect(owner.surface.isDisposed, isTrue);
    },
  );

  test(
    'hidden title/exit waits for successful cleanup and removes once',
    () async {
      await fixture.createTerminal();
      final tab = fixture.controller.selectedTab!;
      final owner = fixture.owners.single;
      fixture.controller.setSession(null);
      fixture.provider.output('resource-1', '\x1b]2;hidden');
      fixture.provider.output('resource-1', ' title\x1b\\');
      await nextEventTurn();
      expect(tab.metadata.title, 'hidden title');
      fixture.provider.cleanup = Completer<void>();
      fixture.provider.complete('resource-1', exitCode: 9);
      await nextEventTurn();
      expect(owner.shellCompleted, isTrue);
      expect(owner.cleanupPending, isTrue);
      expect(tab.isActive, isTrue);
      fixture.provider.cleanup!.complete();
      await nextEventTurn();
      expect(tab.isActive, isFalse);
      expect(fixture.owners, isEmpty);
      expect(owner.surface.isDisposed, isTrue);
      fixture.controller.setSession(fixture.sessionA);
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.provider.closes, ['resource-1']);
      expect(fixture.controller.warning, isNull);
    },
  );
}
