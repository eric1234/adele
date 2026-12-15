/// Projects only reported classifications and counts from a terminal Response.
/// Never infer defaults, cache usage or reasoning reuse from other fields.
Map<String, Object?> openAiResponseObservations(Map<String, Object?> response) {
  final reasoning = _object(response['reasoning']);
  final diagnostics = _object(response['prompt_cache_diagnostics']);
  final type = _classification(diagnostics?['type'], const {
    'cache_hit',
    'cache_miss',
    'comparison_response_not_found',
    'unavailable',
  });
  final usage = _object(response['usage']);
  final input = _object(usage?['input_tokens_details']);
  final writes = _object(input?['cache_write_tokens_details']);

  return <String, Object?>{
    'reasoningEffort': ?_classification(reasoning?['effort'], const {
      'none',
      'minimal',
      'low',
      'medium',
      'high',
      'xhigh',
      'max',
    }),
    'reasoningContext': ?_classification(reasoning?['context'], const {
      'current_turn',
      'all_turns',
    }),
    'serviceTier': ?_classification(response['service_tier'], const {
      'auto',
      'default',
      'flex',
      'scale',
      'priority',
      'fast',
      'ultrafast',
    }),
    ..._transformationCounts(response['input_transformations']),
    'promptCacheDiagnosticType': ?type,
    if (type == 'cache_miss') ...{
      'promptCacheDiagnosticReason':
          ?_classification(diagnostics?['reason'], const {
            'model_changed',
            'prompt_cache_key_changed',
            'service_tier_changed',
            'tools_changed',
            'text_format_changed',
            'reasoning_effort_changed',
            'verbosity_changed',
            'context_compacted',
            'input_changed',
          }),
      'comparisonReusableTokens': ?_tokens(
        diagnostics?['comparison_reusable_tokens'],
      ),
      'cacheMissedTokens': ?_tokens(diagnostics?['cache_missed_tokens']),
    },
    'cacheWriteTtl30mTokens': ?_tokens(writes?['ttl_30m_tokens']),
    'cacheWriteTtl12hTokens': ?_tokens(writes?['ttl_12h_tokens']),
  };
}

Map<String, Object?>? _object(Object? value) =>
    value is Map<String, Object?> ? value : null;

// Bound work before hashing and return the local constant, never provider text.
String? _classification(Object? value, Set<String> allowed) =>
    value is String && value.length <= 32 ? allowed.lookup(value) : null;

int? _tokens(Object? value) =>
    value is int && value >= 0 && value <= 0x7fffffff ? value : null;

Map<String, int> _transformationCounts(Object? value) {
  // A partial traversal must not look like a complete (or empty) report.
  if (value is! List<Object?> || value.length > 4096) return const {};
  const removalKeys = {
    'prefix_mismatch': 'reasoningRemovedPrefixMismatchCount',
    'end_user_mismatch': 'reasoningRemovedEndUserMismatchCount',
    'model_mismatch': 'reasoningRemovedModelMismatchCount',
    'organization_mismatch': 'reasoningRemovedOrganizationMismatchCount',
    'turn_boundary': 'reasoningRemovedTurnBoundaryCount',
  };
  final counts = <String, int>{};
  for (final item in value) {
    if (item is! Map<String, Object?> ||
        item['type'] != 'reasoning' ||
        item['action'] != 'removed') {
      return const {};
    }
    final reason = item['reason'];
    if (reason is! String || reason.length > 32) return const {};
    final key = removalKeys[reason];
    if (key == null) return const {};
    counts[key] = (counts[key] ?? 0) + 1;
  }
  // The only documented transformation is a reasoning item removal.
  return {
    'inputTransformationCount': value.length,
    'reasoningRemovedCount': value.length,
    ...counts,
  };
}
