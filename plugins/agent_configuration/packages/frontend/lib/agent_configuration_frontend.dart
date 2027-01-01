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
  void Function() recordChanged = () {};
  bool observing = false;
  int observation = 0;
  bool busy = false;
  bool pending = false;
  bool saving = false;
  bool expanded = false;
  bool needsReconciliation = false;
  bool disposed = false;

  @override
  void initState() {
    super.initState();
    recordChanged = () {
      refresh(false);
    };
    observing = subscribeSessionAccessoryRecordChanges(recordChanged);
    refresh(false);
  }

  @override
  void dispose() {
    disposed = true;
    unsubscribeSessionAccessoryRecordChanges(recordChanged);
    super.dispose();
  }

  Future<void> refresh(bool open) async {
    if (disposed) return;
    if (busy) {
      pending = true;
      return;
    }
    setState(() {
      busy = true;
    });
    // A failed read fences even automatic writes. Only a new request can
    // attempt recovery, and it must establish the stored baseline first.
    if (needsReconciliation) {
      pending = false;
      await reconcile();
      if (disposed) return;
      if (needsReconciliation) {
        finish();
        return;
      }
    }

    // Consume all demand up to admission, never a change during this call.
    pending = false;
    final AgentSelectionServiceClient client = widget.selections;
    final result = await settleOwningBackendOperation(
      client.resolveSessionSelection(widget.sessionId),
    );
    if (disposed) return;
    observation++;
    selection = null;
    clearCatalog();
    if (result[0] == true) {
      showResolution(result[1] as AgentSelectionResolution);
    }
    if (selection == null) {
      await reconcile();
      if (disposed) return;
    } else if (open) {
      expanded = true;
    }
    finish();
  }

  void clearCatalog() {
    catalogComplete = null;
    ids = <String>[];
    labels = <String, String>{};
  }

  // Either mutation may have committed. Read once without replaying it. A
  // raw read can reuse known choices after an update, never restore a failed
  // catalog observation or explain a conflicting selection outside that list.
  Future<void> reconcile() async {
    final AgentSelectionServiceClient client = widget.selections;
    final result = await settleOwningBackendOperation(
      client.readSessionSelection(widget.sessionId),
    );
    if (disposed) return;
    selection = null;
    if (result[0] == true) {
      final next = result[1] as AgentSelectionSnapshot;
      if (validSelection(next)) {
        selection = next;
        if (catalogComplete == true &&
            !labels.containsKey(next.selectedAgentId)) {
          clearCatalog();
        }
      }
    }
    needsReconciliation = selection == null;
  }

  void finish() {
    setState(() {
      if (needsReconciliation || ids.isEmpty) expanded = false;
      saving = false;
      busy = false;
    });
    if (pending) refresh(false);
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
    if (disposed || busy || ids.isEmpty || selection == null) return;
    if (expanded) {
      setState(() {
        expanded = false;
      });
    } else {
      refresh(true);
    }
  }

  Future<void> choose(
    String id,
    int offeredRevision,
    int offeredObservation,
  ) async {
    final current = selection;
    if (disposed || busy || !expanded || current == null) return;
    // Definitions can change without advancing the stored selection revision.
    if (observation != offeredObservation ||
        current.revision != offeredRevision) {
      return;
    }
    if (!labels.containsKey(id)) return;
    setState(() {
      busy = true;
      saving = true;
      expanded = false;
    });
    final AgentSelectionServiceClient client = widget.selections;
    final result = await settleOwningBackendOperation(
      client.updateSessionSelection(widget.sessionId, id, offeredRevision),
    );
    if (disposed) return;
    // The bridge does not distinguish a conflict from a lost acknowledgement.
    if (result[0] == true) {
      final next = result[1] as AgentSelectionSnapshot;
      if (validSelection(next) &&
          next.selectedAgentId == id &&
          next.revision == offeredRevision + 1) {
        selection = next;
        finish();
        return;
      }
    }
    await reconcile();
    if (!disposed) finish();
  }

  String selectedLabel(AgentSelectionSnapshot current) {
    final id = current.selectedAgentId;
    if (id == null) return 'Unresolved';
    return labels[id] ?? 'Unresolved Agent: $id';
  }

  Widget choice(
    String id,
    String label,
    int revision,
    int offeredObservation,
  ) => TextButton(
    onPressed: () => choose(id, revision, offeredObservation),
    child: Text(label),
  );

  Widget choices(
    List<String> offeredIds,
    Map<String, String> offeredLabels,
    int revision,
    int offeredObservation,
  ) => Container(
    constraints: BoxConstraints(maxHeight: 192),
    child: ListView.builder(
      primary: false,
      shrinkWrap: true,
      itemCount: offeredIds.length,
      itemBuilder: (BuildContext context, int index) {
        final id = offeredIds[index];
        return choice(id, offeredLabels[id]!, revision, offeredObservation);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final current = selection;
    // Keep the last confirmed empty presentation through background reads.
    if (observing &&
        catalogComplete == true &&
        ids.isEmpty &&
        current != null &&
        current.selectedAgentId == null) {
      return const SizedBox.shrink();
    }
    final widgets = <Widget>[];
    if (current != null && (ids.isNotEmpty || catalogComplete != true)) {
      final title = Text('Agent: ${selectedLabel(current)}');
      widgets.add(
        Row(
          children: [
            Expanded(
              flex: 3,
              child: busy || ids.isEmpty
                  ? title
                  : TextButton(onPressed: () => toggleChoices(), child: title),
            ),
          ],
        ),
      );
    }
    if (saving) widgets.add(Text('Saving selection...'));
    if (busy && current == null) widgets.add(Text('Loading Agents...'));
    if (!busy) {
      if (needsReconciliation) {
        widgets.add(Text('Agent selection is unavailable.'));
      }
      if (catalogComplete == null) {
        widgets.add(Text('Agent catalog is unavailable.'));
      } else if (catalogComplete == false) {
        widgets.add(Text('Agent catalog is incomplete.'));
      }
      if (!observing) {
        widgets.add(
          Text('Live Agent updates unavailable. Reopen the Session.'),
        );
      }
      if (!observing || needsReconciliation || catalogComplete != true) {
        widgets.add(
          TextButton(onPressed: () => refresh(false), child: Text('Retry')),
        );
      }
    }
    if (expanded && current != null) {
      widgets.add(choices(ids, labels, current.revision, observation));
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
