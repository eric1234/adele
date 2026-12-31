import 'package:adele_ui/inspection_display.dart';
import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:adele_ui/session_accessory_bridge.dart';
import 'package:flutter/material.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';

Widget buildModelPresetSelector() => _ModelPresetSelector(
  readSessionAccessorySessionId(),
  ModelPresetSelectionServiceClient(
    OwningBackendRequestChannel(modelPresetSelectionServiceId),
  ),
);

class _ModelPresetSelector extends StatefulWidget {
  _ModelPresetSelector(this.sessionId, this.selections);

  final String sessionId;
  final ModelPresetSelectionServiceClient selections;

  @override
  State<_ModelPresetSelector> createState() => _ModelPresetSelectorState();
}

const _noPreset = 'No Model Preset';

class _ModelPresetSelectorState extends State<_ModelPresetSelector> {
  // The evaluator needs explicit initializers to box nullable fields.
  // ignore: avoid_init_to_null
  ModelPresetSelectionSnapshot? selection = null;
  // ignore: avoid_init_to_null
  bool? catalogComplete = null;
  List<String> ids = <String>[];
  Map<String, String> labels = <String, String>{};
  Map<String, ModelPresetSelectionChoice> presets =
      <String, ModelPresetSelectionChoice>{};
  bool reading = false;
  bool saving = false;
  bool expanded = false;
  bool unconfirmed = false;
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

  void clearObservation() {
    selection = null;
    catalogComplete = null;
    ids = <String>[];
    labels = <String, String>{};
    presets = <String, ModelPresetSelectionChoice>{};
  }

  Future<void> refresh() async {
    if (disposed || reading || saving) return;
    setState(() {
      reading = true;
    });
    final ModelPresetSelectionServiceClient client = widget.selections;
    // Resolution can write too. After either operation loses its reply, this
    // Refresh only reconciles storage; a later Refresh loads fresh metadata.
    if (unconfirmed) {
      final result = await settleOwningBackendOperation(
        client.readSessionSelection(widget.sessionId),
      );
      if (disposed) return;
      if (result[0] == true) {
        final next = result[1] as ModelPresetSelectionSnapshot;
        if (validSelection(next)) selection = next;
      }
    } else {
      final result = await settleOwningBackendOperation(
        client.resolveSessionSelection(widget.sessionId),
      );
      if (disposed) return;
      clearObservation();
      if (result[0] == true) {
        showResolution(result[1] as ModelPresetSelectionResolution);
      }
    }
    setState(() {
      unconfirmed = selection == null;
      if (ids.isEmpty) expanded = false;
      reading = false;
    });
  }

  // The interpreted client decodes wire types, not native DTO constructors.
  bool validSelection(ModelPresetSelectionSnapshot next) {
    final id = next.selectedPresetId;
    return next.sessionId == widget.sessionId &&
        next.revision >= 0 &&
        next.revision <= 2147483647 &&
        (id == null || (next.revision > 0 && validId(id)));
  }

  bool validId(String id) =>
      id.length <= 64 &&
      RegExp(r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$').hasMatch(id) &&
      !RegExp(r'^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$').hasMatch(id);

  bool validChoice(ModelPresetSelectionChoice choice) {
    final provider = choice.model.providerId;
    final model = choice.model.modelId;
    final effort = choice.reasoningEffort;
    return validId(choice.presetId) &&
        provider.length <= 1024 &&
        RegExp(
          r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*(\.[a-z][a-z0-9]*(?:-[a-z0-9]+)*)+$',
        ).hasMatch(provider) &&
        model.length <= 1024 &&
        model.trim().isNotEmpty &&
        !RegExp(r'[\x00-\x1f\x7f]').hasMatch(model) &&
        (effort == null ||
            RegExp(
              r'^(none|minimal|low|medium|high|xhigh|max)$',
            ).hasMatch(effort));
  }

  void showResolution(ModelPresetSelectionResolution snapshot) {
    final next = snapshot.selection;
    if (!validSelection(next)) return;
    final nextIds = <String>[];
    final names = <String, String>{};
    final definitions = <String, ModelPresetSelectionChoice>{};
    final counts = <String, int>{};
    final qualifiedLabels = <String, bool>{};
    for (final preset in snapshot.choices) {
      final id = preset.presetId;
      if (!validChoice(preset) || definitions.containsKey(id)) return;
      final name = preset.name.trim();
      final label = name.isEmpty
          ? id
          : compactDisplayText(name, maximumCharacters: 40);
      nextIds.add(id);
      definitions[id] = preset;
      names[id] = label;
      counts[label] = (counts[label] ?? 0) + 1;
      qualifiedLabels['$label ($id)'] = true;
    }
    final selectedId = next.selectedPresetId;
    if (snapshot.isComplete) {
      if (selectedId == null) {
        if (nextIds.isNotEmpty) return;
      } else if (!definitions.containsKey(selectedId)) {
        return;
      }
    }
    for (final id in nextIds) {
      final label = names[id]!;
      // An authored name can itself look like another choice's qualified label.
      if (label == _noPreset ||
          counts[label]! > 1 ||
          qualifiedLabels.containsKey(label)) {
        names[id] = '$label ($id)';
      }
    }
    selection = next;
    labels = names;
    presets = definitions;
    ids = nextIds;
    catalogComplete = snapshot.isComplete;
  }

  void toggleChoices() {
    if (disposed ||
        reading ||
        saving ||
        unconfirmed ||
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
        unconfirmed ||
        current == null) {
      return;
    }
    // Old buttons may survive a frame. They cannot borrow a newer baseline.
    if (current.revision != offeredRevision) return;
    if (!presets.containsKey(id)) return;
    setState(() {
      saving = true;
      expanded = false;
    });
    final ModelPresetSelectionServiceClient client = widget.selections;
    final result = await settleOwningBackendOperation(
      client.updateSessionSelection(widget.sessionId, id, offeredRevision),
    );
    if (disposed) return;
    // Failure could be a conflict or a lost reply after commit. Only a fresh
    // selection read can re-enable choices; never replay the requested ID.
    unconfirmed = true;
    if (result[0] == true) {
      final next = result[1] as ModelPresetSelectionSnapshot;
      if (validSelection(next) &&
          next.selectedPresetId == id &&
          next.revision == offeredRevision + 1) {
        selection = next;
        unconfirmed = false;
      }
    }
    if (unconfirmed) clearObservation();
    setState(() {
      saving = false;
    });
  }

  String selectedLabel(ModelPresetSelectionSnapshot current) {
    final id = current.selectedPresetId;
    if (id == null) return catalogComplete == true ? _noPreset : 'Unresolved';
    return labels[id] ?? 'Unresolved Model Preset: $id';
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

  void addDetails(List<Widget> widgets, String? id) {
    if (id == null) return;
    final preset = presets[id];
    if (preset == null) return;
    final provider = compactDisplayText(
      preset.model.providerId,
      maximumCharacters: 40,
    );
    final model = compactDisplayText(
      preset.model.modelId,
      maximumCharacters: 40,
    );
    final effort = preset.reasoningEffort ?? 'unspecified';
    widgets.add(Text('Configured provider: $provider'));
    widgets.add(Text('Configured model: $model'));
    widgets.add(Text('Requested effort: $effort'));
  }

  @override
  Widget build(BuildContext context) {
    final current = selection;
    final widgets = <Widget>[];
    final header = <Widget>[];
    if (current != null) {
      final title = Text('Model Preset: ${selectedLabel(current)}');
      header.add(
        Expanded(
          // The pinned eval bridge does not supply Flutter's default flex.
          flex: 1,
          child: reading || saving || unconfirmed || ids.isEmpty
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
      widgets.add(Text('Loading Model Presets...'));
    } else {
      if (saving) widgets.add(Text('Saving selection...'));
      if (current == null) {
        widgets.add(Text('Model Preset selection is unavailable.'));
      } else {
        addDetails(widgets, current.selectedPresetId);
      }
      if (catalogComplete == null) {
        widgets.add(
          Text(
            current == null
                ? 'Model Preset catalog is unavailable.'
                : 'Refresh to load Model Preset choices.',
          ),
        );
      } else if (catalogComplete == false) {
        widgets.add(Text('Model Preset catalog is incomplete.'));
      } else if (ids.isEmpty) {
        widgets.add(
          Text(
            'No Model Presets configured. Create Model Presets in Global Settings.',
          ),
        );
      }
      if (unconfirmed) {
        widgets.add(
          Text('Change not confirmed. Refresh to check the current selection.'),
        );
      }
      if (expanded && !saving && !unconfirmed && current != null) {
        widgets.add(choices(ids, labels, current.revision));
      }
    }
    widgets.add(Text('Model Preset changes apply to newly prepared Runs.'));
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
