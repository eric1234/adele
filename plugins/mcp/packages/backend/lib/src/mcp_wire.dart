part of 'mcp_discovery.dart';

typedef _Json = Map<String, Object?>;

/// Untrusted catalog data, not a grant or an executable model tool.
final class McpTool {
  McpTool._(_Json tool)
    : name = _identifier(tool['name']),
      title = _optional<String>(tool, 'title'),
      description = _optional<String>(tool, 'description'),
      inputSchema = _schema(tool['inputSchema']),
      outputSchema = tool.containsKey('outputSchema')
          ? _schema(tool['outputSchema'])
          : null,
      annotations = _optional<_Json>(tool, 'annotations'),
      execution = _optional<_Json>(tool, 'execution') {
    _optional<_Json>(tool, '_meta');
    _validateIcons(tool);
    if (annotations case final hints?) {
      _optional<String>(hints, 'title');
      for (final key in const [
        'readOnlyHint',
        'destructiveHint',
        'idempotentHint',
        'openWorldHint',
      ]) {
        _optional<bool>(hints, key);
      }
    }
    if (execution case final constraints?) {
      final support = _optional<String>(constraints, 'taskSupport');
      if (support != null &&
          !const {'forbidden', 'optional', 'required'}.contains(support)) {
        throw McpDiscoveryFailure.malformed;
      }
    }
  }

  final String name;
  final String? title;
  final String? description;
  final Map<String, Object?> inputSchema;
  final Map<String, Object?>? outputSchema;
  final Map<String, Object?>? annotations;
  final Map<String, Object?>? execution;
}

_Json _object(Object? value) {
  if (value is! _Json) throw McpDiscoveryFailure.malformed;
  return value;
}

String _identifier(Object? value) {
  if (value is! String || value.trim().isEmpty) {
    throw McpDiscoveryFailure.malformed;
  }
  return value;
}

// Omission is distinct from an explicit null on the wire.
T? _optional<T extends Object>(_Json object, String key) {
  if (!object.containsKey(key)) return null;
  final value = object[key];
  if (value is! T) throw McpDiscoveryFailure.malformed;
  return value;
}

void _strings(_Json object, String key) {
  final items = _optional<List<Object?>>(object, key);
  if (items != null && items.any((item) => item is! String)) {
    throw McpDiscoveryFailure.malformed;
  }
}

// Check the MCP Tool wire shape, not the vocabulary of the schema dialect.
_Json _schema(Object? value) {
  final schema = _object(value);
  if (schema['type'] != 'object') throw McpDiscoveryFailure.malformed;
  _optional<String>(schema, r'$schema');
  _strings(schema, 'required');
  _objectValues(schema, 'properties');
  return schema;
}

void _objectValues(_Json object, String key) {
  final entries = _optional<_Json>(object, key);
  if (entries != null && entries.values.any((value) => value is! _Json)) {
    throw McpDiscoveryFailure.malformed;
  }
}

void _validateIcons(_Json object) {
  final icons = _optional<List<Object?>>(object, 'icons');
  if (icons == null) return;
  for (final entry in icons) {
    final icon = _object(entry);
    _identifier(icon['src']);
    _optional<String>(icon, 'mimeType');
    _strings(icon, 'sizes');
    final theme = _optional<String>(icon, 'theme');
    if (theme != null && theme != 'light' && theme != 'dark') {
      throw McpDiscoveryFailure.malformed;
    }
  }
}

bool _validateInitialization(_Json result) {
  if (_identifier(result['protocolVersion']) != _version) {
    throw McpDiscoveryFailure.incompatibleVersion;
  }
  final info = _object(result['serverInfo']);
  _identifier(info['name']);
  _identifier(info['version']);
  _optional<String>(info, 'title');
  _optional<String>(info, 'description');
  _optional<String>(info, 'websiteUrl');
  _validateIcons(info);
  _optional<String>(result, 'instructions');

  final capabilities = _object(result['capabilities']);
  _objectValues(capabilities, 'experimental');
  _optional<_Json>(capabilities, 'logging');
  _optional<_Json>(capabilities, 'completions');
  for (final key in const ['tools', 'resources', 'prompts']) {
    if (_optional<_Json>(capabilities, key) case final capability?) {
      _optional<bool>(capability, 'listChanged');
      if (key == 'resources') _optional<bool>(capability, 'subscribe');
    }
  }
  if (_optional<_Json>(capabilities, 'tasks') case final tasks?) {
    _optional<_Json>(tasks, 'list');
    _optional<_Json>(tasks, 'cancel');
    if (_optional<_Json>(tasks, 'requests') case final requests?) {
      if (_optional<_Json>(requests, 'tools') case final tools?) {
        _optional<_Json>(tools, 'call');
      }
    }
  }
  return capabilities.containsKey('tools');
}

_Json _result(Uint8List bytes, String id) {
  final message = _object(_decode(bytes));
  if (message['jsonrpc'] != '2.0' ||
      message['id'] != id ||
      message.containsKey('method') ||
      message.containsKey('params') ||
      message.containsKey('result') == message.containsKey('error')) {
    throw McpDiscoveryFailure.malformed;
  }
  if (message.containsKey('error')) {
    final error = _object(message['error']);
    if (error['code'] is! int || error['message'] is! String) {
      throw McpDiscoveryFailure.malformed;
    }
    throw McpDiscoveryFailure.rpc;
  }
  final result = _object(message['result']);
  _optional<_Json>(result, '_meta');
  return result;
}

Object? _decode(Uint8List bytes) {
  // Bound nesting before allocating the JSON tree. Structural ASCII cannot
  // occur inside a multibyte UTF-8 sequence. Leave syntax checking to the SDK.
  var depth = 0;
  var quoted = false;
  var members = 0;
  for (var i = 0; i < bytes.length; i++) {
    final byte = bytes[i];
    if (quoted && byte == 0x5c) {
      i++; // escaped character
    } else if (byte == 0x22) {
      quoted = !quoted;
    } else if (!quoted) {
      switch (byte) {
        case 0x7b || 0x5b: // { [
          if (++depth > _maxDepth) throw McpDiscoveryFailure.limit;
        case 0x7d || 0x5d: // } ]
          depth--;
        case 0x3a: // :
          members++;
      }
    }
  }
  // Revive bottom-up so every retained subtree is already owned and frozen.
  final Object? decoded = jsonDecode(
    utf8.decode(bytes),
    reviver: (_, value) {
      if (value is _Json) {
        members -= value.length;
        return Map<String, Object?>.unmodifiable(value);
      }
      if (value is List<Object?>) return List<Object?>.unmodifiable(value);
      if (value is num && !value.isFinite) throw McpDiscoveryFailure.malformed;
      return value;
    },
  );
  // A duplicate key would otherwise silently replace a value (even an ID).
  if (members != 0) throw McpDiscoveryFailure.malformed;
  return decoded;
}
