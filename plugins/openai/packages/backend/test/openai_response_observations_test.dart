import 'package:openai_model_provider_backend/src/openai_response_observations.dart';
import 'package:test/test.dart';

const _private = 'synthetic-untrusted-value';

Map<String, Object?> _removed(String reason) => {
  'id': '$_private-$reason',
  'type': 'reasoning',
  'action': 'removed',
  'reason': reason,
};

Map<String, Object?> _usage(Object? details) => {
  'input_tokens_details': {
    'cached_tokens': 42,
    'cache_write_tokens_details': details,
  },
};

void main() {
  test(
    'projects only fixed classifications and counts, never IDs or content',
    () {
      final reported = openAiResponseObservations({
        'id': _private,
        'model': _private,
        'prompt_cache_key': _private,
        'prompt_cache_options': {'comparison_response_id': _private},
        'reasoning': {
          'effort': 'xhigh',
          'context': 'all_turns',
          'summary': _private,
        },
        'service_tier': 'priority',
        'input_transformations': [
          _removed('prefix_mismatch'),
          _removed('end_user_mismatch'),
          _removed('model_mismatch'),
          _removed('organization_mismatch'),
          _removed('turn_boundary'),
          {
            ..._removed('prefix_mismatch'),
            'id': _private,
            'content': [_private],
          },
        ],
        'prompt_cache_diagnostics': {
          'type': 'cache_miss',
          'reason': 'tools_changed',
          'comparison_response_id': _private,
          'comparison_reusable_tokens': 5629,
          'cache_missed_tokens': 1200,
          _private: {'id': _private},
        },
        'usage': _usage({
          'ttl_30m_tokens': 128,
          'ttl_12h_tokens': 64,
          _private: 7,
        }),
      });
      expect(reported, {
        'reasoningEffort': 'xhigh',
        'reasoningContext': 'all_turns',
        'serviceTier': 'priority',
        'inputTransformationCount': 6,
        'reasoningRemovedCount': 6,
        'reasoningRemovedPrefixMismatchCount': 2,
        'reasoningRemovedEndUserMismatchCount': 1,
        'reasoningRemovedModelMismatchCount': 1,
        'reasoningRemovedOrganizationMismatchCount': 1,
        'reasoningRemovedTurnBoundaryCount': 1,
        'promptCacheDiagnosticType': 'cache_miss',
        'promptCacheDiagnosticReason': 'tools_changed',
        'comparisonReusableTokens': 5629,
        'cacheMissedTokens': 1200,
        'cacheWriteTtl30mTokens': 128,
        'cacheWriteTtl12hTokens': 64,
      });
    },
  );

  test('distinguishes empty and zero from missing or unrelated evidence', () {
    expect(openAiResponseObservations({}), isEmpty);
    expect(
      openAiResponseObservations({
        'reasoning': {'context': 'auto'},
        'input_transformations': null,
        'prompt_cache_options': {'ttl': '30m'},
        'usage': {
          'input_tokens_details': {'cache_write_tokens': 0, 'cached_tokens': 0},
        },
      }),
      isEmpty,
    );
    expect(
      openAiResponseObservations({
        'reasoning': {'effort': 'none', 'context': 'current_turn'},
        'input_transformations': <Object?>[],
        'prompt_cache_diagnostics': {
          'type': 'cache_miss',
          'reason': 'input_changed',
          'comparison_reusable_tokens': 0,
          'cache_missed_tokens': 0,
        },
        'usage': _usage({'ttl_30m_tokens': 0, 'ttl_12h_tokens': 0}),
      }),
      {
        'reasoningEffort': 'none',
        'reasoningContext': 'current_turn',
        'inputTransformationCount': 0,
        'reasoningRemovedCount': 0,
        'promptCacheDiagnosticType': 'cache_miss',
        'promptCacheDiagnosticReason': 'input_changed',
        'comparisonReusableTokens': 0,
        'cacheMissedTokens': 0,
        'cacheWriteTtl30mTokens': 0,
        'cacheWriteTtl12hTokens': 0,
      },
    );
  });

  test('only a documented miss admits a reason or comparison counters', () {
    for (final type in [
      'cache_hit',
      'comparison_response_not_found',
      'unavailable',
      _private,
      null,
    ]) {
      expect(
        openAiResponseObservations({
          'prompt_cache_diagnostics': {
            'type': type,
            'reason': 'tools_changed',
            'comparison_reusable_tokens': 10,
            'cache_missed_tokens': 5,
          },
        }),
        <String, Object?>{
          if (type != null && type != _private)
            'promptCacheDiagnosticType': type,
        },
      );
    }
  });

  test(
    'recognizes the documented cache miss reasons without a baseline count',
    () {
      for (final reason in [
        'model_changed',
        'prompt_cache_key_changed',
        'service_tier_changed',
        'tools_changed',
        'text_format_changed',
        'reasoning_effort_changed',
        'verbosity_changed',
        'context_compacted',
        'input_changed',
      ]) {
        expect(
          openAiResponseObservations({
            'prompt_cache_diagnostics': {
              'type': 'cache_miss',
              'reason': reason,
              'cache_missed_tokens': 1,
            },
          }),
          {
            'promptCacheDiagnosticType': 'cache_miss',
            'promptCacheDiagnosticReason': reason,
            'cacheMissedTokens': 1,
          },
        );
      }
    },
  );

  test('never reports partial counts for invalid or oversized lists', () {
    final valid = _removed('prefix_mismatch');
    for (final invalid in <Object?>[
      null,
      _private,
      <String, Object?>{},
      {...valid, 'type': _private},
      {...valid, 'action': 'kept'},
      {
        ...valid,
        'reason': {'prefix_mismatch': 1},
      },
      _removed(_private),
    ]) {
      expect(
        openAiResponseObservations({
          'input_transformations': [valid, invalid],
          'service_tier': 'default',
        }),
        {'serviceTier': 'default'},
      );
    }
    expect(
      openAiResponseObservations({
        'input_transformations': List.filled(4097, valid),
      }),
      isEmpty,
    );
  });

  test('rejects malformed containers, nested values and unknown labels', () {
    for (final invalid in <Object?>[
      null,
      -1,
      _private,
      [_private],
      {_private: _private},
    ]) {
      expect(
        openAiResponseObservations({
          'reasoning': invalid,
          'service_tier': invalid,
          'input_transformations': invalid,
          'prompt_cache_diagnostics': invalid,
          'usage': invalid,
        }),
        isEmpty,
      );
      expect(
        openAiResponseObservations({
          'reasoning': {'effort': invalid, 'context': invalid},
          'service_tier': ' priority ',
          'prompt_cache_diagnostics': {'type': 'cache_miss', 'reason': invalid},
          'usage': _usage(invalid),
        }),
        {'promptCacheDiagnosticType': 'cache_miss'},
      );
    }
  });

  test(
    'drops malformed counters independently, without coercion or clamping',
    () {
      for (final invalid in <Object?>[
        null,
        -1,
        0x80000000,
        2.0,
        1.5,
        double.nan,
        '1',
        true,
        [1],
        {'value': 1},
      ]) {
        expect(
          openAiResponseObservations({
            'prompt_cache_diagnostics': {
              'type': 'cache_miss',
              'comparison_reusable_tokens': invalid,
              'cache_missed_tokens': 0,
            },
            'usage': _usage({'ttl_30m_tokens': 42, 'ttl_12h_tokens': invalid}),
          }),
          {
            'promptCacheDiagnosticType': 'cache_miss',
            'cacheMissedTokens': 0,
            'cacheWriteTtl30mTokens': 42,
          },
        );
      }
    },
  );
}
