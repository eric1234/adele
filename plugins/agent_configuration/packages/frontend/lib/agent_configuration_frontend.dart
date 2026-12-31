import 'package:adele_ui/inspection_display.dart';
import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:adele_ui/session_accessory_bridge.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:flutter/material.dart';

Widget buildAgentSelector() => _AgentSelector(
  readSessionAccessorySessionId(),
  AgentSelectionServiceClient(
    OwningBackendRequestChannel(agentSelectionServiceId),
  ),
);

class _AgentSelector extends StatefulWidget {
  _AgentSelector(this.sessionId, this.selections);

  final String sessionId;
  final AgentSelectionServiceClient selections;

  @override
  State<_AgentSelector> createState() => _AgentSelectorState();
}

class _AgentSelectorState extends State<_AgentSelector> {
  // The evaluator needs explicit initializers to box nullable fields.
  // ignore: avoid_init_to_null
  AgentSelectionSnapshot? selection = null;
  // ignore: avoid_init_to_null
  bool? catalogComplete = null;
  List<String> ids = <String>[];
  Map<String, String> labels = <String, String>{};
  bool reading = false;
  bool saving = false;
  bool expanded = false;
  bool needsReconciliation = false;
  bool disposed = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }

  Future<void> refresh() async {
    if (disposed || reading || saving) return;
    setState(() {
      reading = true;
    });
    final AgentSelectionServiceClient client = widget.selections;
    // Both resolution and explicit selection may have committed despite a
    // failure. Reconciliation consumes this Refresh; never resolve as a retry.
    if (needsReconciliation) {
      final result = await settleOwningBackendOperation(
        client.readSessionSelection(widget.sessionId),
      );
      if (disposed) return;
      selection = null;
      if (result[0] == true) {
        final next = result[1] as AgentSelectionSnapshot;
        if (validSelection(next)) selection = next;
      }
    } else {
      final result = await settleOwningBackendOperation(
        client.resolveSessionSelection(widget.sessionId),
      );
      if (disposed) return;
      selection = null;
      catalogComplete = null;
      ids = <String>[];
      labels = <String, String>{};
      if (result[0] == true) {
        showResolution(result[1] as AgentSelectionResolution);
      }
    }
    setState(() {
      needsReconciliation = selection == null;
      if (needsReconciliation || ids.isEmpty) expanded = false;
      reading = false;
    });
  }

  // The interpreted client decodes wire types, not native DTO constructors.
  bool validSelection(AgentSelectionSnapshot next) {
    final id = next.selectedAgentId;
    return next.sessionId == widget.sessionId &&
        next.revision >= 0 &&
        next.revision <= 2147483647 &&
        (id == null || (next.revision > 0 && validId(id)));
  }

  bool validId(String id) =>
      id.length <= 64 &&
      RegExp(r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$').hasMatch(id) &&
      !RegExp(r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$').hasMatch(id);

  void showResolution(AgentSelectionResolution snapshot) {
    final next = snapshot.selection;
    if (!validSelection(next)) return;
    final nextIds = <String>[];
    final names = <String, String>{};
    final counts = <String, int>{};
    for (final agent in snapshot.choices) {
      if (!validId(agent.id) || names.containsKey(agent.id)) return;
      final name = agent.name.trim();
      // Text.maxLines/overflow are not exposed by the pinned Flutter bridge.
      final label = name.isEmpty
          ? agent.id
          : compactDisplayText(name, maximumCharacters: 40);
      nextIds.add(agent.id);
      names[agent.id] = label;
      counts[label] = (counts[label] ?? 0) + 1;
    }
    final selectedId = next.selectedAgentId;
    if (snapshot.isComplete) {
      if (selectedId == null) {
        if (nextIds.isNotEmpty) return;
      } else if (!names.containsKey(selectedId)) {
        return;
      }
    }
    for (final id in nextIds) {
      final name = names[id]!;
      if (counts[name]! > 1 || name == 'No Agent' || name.endsWith('...')) {
        names[id] = '$name ($id)';
      }
    }
    selection = next;
    labels = names;
    ids = nextIds;
    catalogComplete = snapshot.isComplete;
  }

  void toggleChoices() {
    if (disposed ||
        reading ||
        saving ||
        needsReconciliation ||
        ids.isEmpty ||
        selection == null) {
      return;
    }
    setState(() {
      expanded = !expanded;
    });
    if (expanded) refresh();
  }

  Future<void> choose(String id, int offeredRevision) async {
    final current = selection;
    if (disposed ||
        reading ||
        saving ||
        !expanded ||
        needsReconciliation ||
        current == null) {
      return;
    }
    // A callback from the previous frame cannot borrow a newer baseline.
    if (current.revision != offeredRevision) return;
    if (!labels.containsKey(id)) return;
    setState(() {
      saving = true;
      expanded = false;
    });
    final AgentSelectionServiceClient client = widget.selections;
    final result = await settleOwningBackendOperation(
      client.updateSessionSelection(widget.sessionId, id, offeredRevision),
    );
    if (disposed) return;
    // The eval settlement bridge intentionally withholds native failure codes.
    // A conflict and a lost acknowledgement both require an authoritative read;
    // neither permits replay. No requested ID is retained for a later attempt.
    needsReconciliation = true;
    if (result[0] == true) {
      final next = result[1] as AgentSelectionSnapshot;
      if (validSelection(next) &&
          next.selectedAgentId == id &&
          next.revision == offeredRevision + 1) {
        selection = next;
        needsReconciliation = false;
      }
    }
    setState(() {
      saving = false;
    });
  }

  String selectedLabel(AgentSelectionSnapshot current) {
    final id = current.selectedAgentId;
    if (id == null) return catalogComplete == true ? 'No Agent' : 'Unresolved';
    return labels[id] ?? 'Unresolved Agent: $id';
  }

  Widget choice(String id, String label, int revision) =>
      TextButton(onPressed: () => choose(id, revision), child: Text(label));

  Widget choices(
    List<String> offeredIds,
    Map<String, String> offeredLabels,
    int revision,
  ) => Container(
    constraints: BoxConstraints(maxHeight: 192),
    child: ListView.builder(
      primary: false,
      shrinkWrap: true,
      itemCount: offeredIds.length,
      itemBuilder: (BuildContext context, int index) {
        final id = offeredIds[index];
        return choice(id, offeredLabels[id]!, revision);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final current = selection;
    final widgets = <Widget>[];
    final header = <Widget>[];
    if (current != null) {
      final title = Text('Agent: ${selectedLabel(current)}');
      header.add(
        Expanded(
          flex: 3,
          child: reading || saving || needsReconciliation || ids.isEmpty
              ? title
              : TextButton(onPressed: () => toggleChoices(), child: title),
        ),
      );
    }
    if (!reading && !saving) {
      header.add(
        TextButton(onPressed: () => refresh(), child: Text('Refresh')),
      );
    }
    if (header.isNotEmpty) widgets.add(Row(children: header));
    if (reading) {
      widgets.add(Text('Loading Agents...'));
    } else {
      if (saving) widgets.add(Text('Saving selection...'));
      if (current == null) widgets.add(Text('Agent selection is unavailable.'));
      if (catalogComplete == null) {
        widgets.add(
          Text(
            current == null
                ? 'Agent catalog is unavailable.'
                : 'Refresh to load Agent choices.',
          ),
        );
      } else if (catalogComplete == false) {
        widgets.add(Text('Agent catalog is incomplete.'));
      } else if (ids.isEmpty) {
        widgets.add(
          Text('No Agents configured. Create Agents in Global Settings.'),
        );
      }
      if (needsReconciliation) {
        widgets.add(
          Text('Change not confirmed. Refresh to check the current selection.'),
        );
      }
      if (expanded && !saving && !needsReconciliation && current != null) {
        widgets.add(choices(ids, labels, current.revision));
      }
    }
    return SizedBox(
      width: 300,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: widgets,
      ),
    );
  }
}
