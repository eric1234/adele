import 'dart:convert';
import 'dart:io';

import 'package:adele_desktop/editor/native_markdown_view.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:adele_desktop/editor/rich_document_markdown.dart';
import 'package:appflowy_editor/appflowy_editor.dart' as rich;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'prepared_normal_product.dart';

const gitDiffCheckArguments = <String, Object?>{
  'program': 'git',
  'arguments': ['diff', '--check'],
  'workingDirectory': '',
  'timeoutSeconds': 5,
};

Finder chatMessageText(String text) => find.descendant(
  of: find.byType(NativeMarkdownView),
  matching: find.text(text, findRichText: true),
);

NativeRichDocumentEditor composerOwner(WidgetTester tester) =>
    tester.widget<NativeRichDocumentEditorView>(composer()).editor;

rich.AppFlowyEditor composerNative(WidgetTester tester) =>
    tester.widget<rich.AppFlowyEditor>(
      find.descendant(
        of: composer(),
        matching: find.byType(rich.AppFlowyEditor),
      ),
    );

rich.EditorState composerState(WidgetTester tester) =>
    composerNative(tester).editorState;

String composerMarkdown(WidgetTester tester) =>
    composerOwner(tester).snapshot()['markdown']! as String;

String plainMarkdown(String text) {
  final document = rich.Document(
    root: rich.pageNode(children: [rich.paragraphNode(text: text)]),
  );
  try {
    return RichDocumentMarkdown.encode(document);
  } finally {
    document.dispose();
  }
}

Future<void> enterComposer(WidgetTester tester, String text) async {
  await pumpUntil(
    tester,
    () => composer().evaluate().isNotEmpty && composerState(tester).editable,
  );
  await tester.ensureVisible(composer());
  final native = composerNative(tester);
  final state = native.editorState;
  expect(state.document.root.children, hasLength(1));
  native.focusNode!.requestFocus();
  state.selection = rich.Selection.single(
    path: [0],
    startOffset: 0,
    endOffset: state.document.root.children.single.delta!.length,
  );
  await composerFrames(tester);
  await composerInput(tester, text);
  expect(state.document.root.children.single.delta!.toPlainText(), text);
  expect(composerMarkdown(tester), plainMarkdown(text));
}

Future<void> composerInput(WidgetTester tester, String text) async {
  expect(tester.testTextInput.hasAnyClients, isTrue);
  final previous = TextEditingValue.fromJSON(
    tester.testTextInput.editingState!,
  );
  final range = previous.selection;
  final value = TextEditingValue(
    text: previous.text.replaceRange(range.start, range.end, text),
    selection: TextSelection.collapsed(offset: range.start + text.length),
  );
  // AppFlowy need not echo the platform's update back to the mock input client.
  tester.testTextInput.editingState = value.toJSON();
  tester.testTextInput.updateEditingValue(value);
  await composerFrames(tester);
}

Future<void> sendChat(WidgetTester tester, String prompt) async {
  await enterComposer(tester, prompt);
  await tap(tester, 'Send');
}

void rethrowEndpointFailure(List<(Object, StackTrace)> failures) {
  if (failures.isNotEmpty) {
    final (error, stack) = failures.first;
    Error.throwWithStackTrace(error, stack);
  }
}

Map<String, Object?> userInput(String text) => {
  'type': 'message',
  'role': 'user',
  'content': [
    {'type': 'input_text', 'text': plainMarkdown(text)},
  ],
};
Map<String, Object?> assistantMessage(String id, String text) => {
  'type': 'message',
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
  ],
};
void writeResponseOutput(HttpResponse response, Map<String, Object?> item) =>
    writeResponseEvent(response, {
      'type': 'response.output_item.done',
      'item': item,
    });
void writeResponseEvent(HttpResponse response, Map<String, Object?> event) =>
    response.write('data: ${jsonEncode(event)}\n\n');

Map<String, Object?> responseFunctionCall(
  String callId,
  String name,
  Map<String, Object?> arguments,
) => {
  'type': 'function_call',
  'id': 'fc_$callId',
  'call_id': callId,
  'name': name,
  'arguments': jsonEncode(arguments),
  'status': 'completed',
};

String toolOutput(Map<String, Object?> body, String callId) =>
    (body['input']! as List<Object?>).cast<Map<String, Object?>>().singleWhere(
          (item) =>
              item['type'] == 'function_call_output' &&
              item['call_id'] == callId,
        )['output']!
        as String;
