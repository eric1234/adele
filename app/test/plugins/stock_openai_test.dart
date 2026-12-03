import 'package:adele_desktop/plugins/temporary_chatgpt_selection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'product selection defaults without interpreting backend configuration',
    () {
      expect(
        stockChatGptProviderId.value,
        'dev.adele.openai.chatgpt-experimental',
      );
      for (final Map<String, String> environment in <Map<String, String>>[
        <String, String>{},
        <String, String>{'OPENAI_API_KEY': 'unrelated-api-key'},
        <String, String>{'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE': ' \t '},
        <String, String>{'ADELE_OPENAI_CHATGPT_ENDPOINT': 'https://[invalid'},
        <String, String>{'ADELE_OPENAI_CHATGPT_MODEL': ' \t '},
        <String, String>{'ADELE_OPENAI_CHATGPT_TEST_MODEL': 'live-test-only'},
      ]) {
        expect(
          StockChatGptConfiguration.fromEnvironment(environment).model,
          'gpt-6-astra',
        );
      }
    },
  );

  test('product selection snapshots only the requested model', () {
    final Map<String, String> environment = <String, String>{
      'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE': '/private/credential file.json',
      'ADELE_OPENAI_CHATGPT_MODEL': 'explicit-model',
      'ADELE_OPENAI_CHATGPT_CLIENT_ID': 'invalid\nclient',
      'ADELE_OPENAI_CHATGPT_OAUTH_ISSUER': 'https://[invalid',
      'ADELE_OPENAI_CHATGPT_REDIRECT_URI': 'https://[invalid',
      'ADELE_OPENAI_CHATGPT_ENDPOINT': 'https://[invalid',
      'OPENAI_API_KEY': 'not-chatgpt',
      'ADELE_OPENAI_CHATGPT_ACCESS_TOKEN': 'not-public-configuration',
    };
    final StockChatGptConfiguration configuration =
        StockChatGptConfiguration.fromEnvironment(environment);
    environment.clear();
    expect(configuration.model, 'explicit-model');
  });
}
