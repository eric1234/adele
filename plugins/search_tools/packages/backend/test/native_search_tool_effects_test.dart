import 'package:agent_kernel/agent_kernel.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

import '../../../../../app/test/support/native_tool_effects.dart';

void main() {
  registerNativeToolEffects(const SearchToolsPlugin().activate, const {
    'search': (ToolEffect.sourceRead, {'pattern': 'needle'}),
    'glob': (ToolEffect.sourceRead, {'pattern': '**/*.dart'}),
  });
}
