import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:workspace_demo_contract/workspace_demo_contract.dart';

const String workspaceDemoBridgeSource = '''
final class WorkspaceDemoViewData {
  const WorkspaceDemoViewData({required this.names, required this.uris, required this.cancelled});
  final List<String> names;
  final List<String> uris;
  final bool cancelled;
}

final class WorkspaceDemoTextData {
  const WorkspaceDemoTextData(this.value, {this.cancelled = false});
  final String value;
  final bool cancelled;
}

Future<WorkspaceDemoViewData> loadWorkspaceDemoDirectory() {
  throw UnsupportedError('Bridge function.');
}

Future<WorkspaceDemoTextData> loadWorkspaceDemoText(String uri) {
  throw UnsupportedError('Bridge function.');
}
''';

class FakeWorkspaceDemoService implements WorkspaceDemoService {
  @override
  Future<DirectoryListing> listDirectory(ResourceRef directory) async {
    return DirectoryListing(
      directory: directory,
      entries: <DirectoryEntry>[
        DirectoryEntry(
          resource: ResourceRef(uri: Uri.parse('file:///demo/first.txt')),
          name: 'first.txt',
          kind: DirectoryEntryKind.file,
        ),
        DirectoryEntry(
          resource: ResourceRef(uri: Uri.parse('file:///demo/notes.txt')),
          name: 'notes.txt',
          kind: DirectoryEntryKind.file,
        ),
      ],
    );
  }

  @override
  Future<TextFileContents> readTextFile(ResourceRef file) async {
    return TextFileContents(
      resource: file,
      text: file.uri.path.endsWith('notes.txt')
          ? 'typed backend text'
          : 'first text',
    );
  }
}
