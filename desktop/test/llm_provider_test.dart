import 'package:dobuilder_app_kit/models/llm_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preset ids are unique and custom stays last', () {
    final ids = kLlmProviders.map((item) => item.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(kLlmProviders.last.custom, isTrue);
    expect(findLlmProvider('deepseek')?.baseUrl, isNotEmpty);
  });

  test('saved provider id wins over address matching', () {
    final provider = resolveLlmProvider(
      providerId: 'custom',
      baseUrl: 'https://api.deepseek.com/v1',
    );
    expect(provider.id, 'custom');
  });

  test('legacy config only carrying baseUrl resolves by address', () {
    final provider = resolveLlmProvider(
      providerId: '',
      baseUrl: 'https://api.deepseek.com/v1/',
    );
    expect(provider.id, 'deepseek');
  });

  test('unknown provider falls back to custom', () {
    final provider = resolveLlmProvider(
      providerId: 'missing',
      baseUrl: 'https://example.com/v1',
    );
    expect(provider.custom, isTrue);
  });
}
