import 'dart:async';

import 'package:flutter/material.dart';

import '../data/app_config.dart';
import '../models/llm_agent.dart';
import '../models/llm_config.dart';
import '../models/llm_provider.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../services/llm/llm_provider_catalog.dart';
import '../services/llm/llm_service.dart';

const String _kCustomModelValue = '__custom__';

Future<LlmConfig?> showLlmConfigDialog(
  BuildContext context, {
  required LlmAgentId agent,
  LlmConfig initial = const LlmConfig(),
  AppConfig? appConfig,
}) {
  return showDialog<LlmConfig>(
    context: context,
    builder: (dialogContext) {
      return LlmConfigDialog(
        agent: agent,
        initial: initial,
        appConfig: appConfig ?? AppConfig.instance,
      );
    },
  );
}

class LlmConfigDialog extends StatefulWidget {
  const LlmConfigDialog({
    super.key,
    required this.agent,
    this.initial = const LlmConfig(),
    required this.appConfig,
  });

  /// 这份配置写给哪个内置 agent。
  final LlmAgentId agent;
  final LlmConfig initial;
  final AppConfig appConfig;

  @override
  State<LlmConfigDialog> createState() => _LlmConfigDialogState();
}

class _LlmConfigDialogState extends State<LlmConfigDialog> {
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late String _providerId;
  late bool _customModel;

  bool _obscureKey = true;
  bool _providerTouched = false;
  bool _saving = false;
  bool _testing = false;
  String? _error;
  String? _testMessage;
  bool _testPassed = false;

  LlmProvider get _provider =>
      LlmProviderCatalog.instance.find(_providerId) ?? kCustomLlmProvider;

  @override
  void initState() {
    super.initState();
    LlmProviderCatalog.instance.addListener(_handleCatalogChanged);
    unawaited(LlmProviderCatalog.instance.ensureLoaded());
    final provider = LlmProviderCatalog.instance.resolve(
      providerId: widget.initial.providerId,
      baseUrl: widget.initial.baseUrl,
    );
    _providerId = provider.id;
    final savedModel = widget.initial.model.trim();
    final defaultModel = provider.models.isEmpty
        ? ''
        : provider.models.first.id;
    final model = savedModel.isNotEmpty ? savedModel : defaultModel;
    _customModel =
        provider.models.isEmpty ||
        !provider.models.any((item) => item.id == model);
    _baseUrlController = TextEditingController(
      text: provider.custom ? widget.initial.baseUrl : provider.baseUrl,
    );
    _apiKeyController = TextEditingController(text: widget.initial.apiKey);
    _modelController = TextEditingController(text: model);
  }

  @override
  void dispose() {
    LlmProviderCatalog.instance.removeListener(_handleCatalogChanged);
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  void _handleCatalogChanged() {
    if (!mounted) {
      return;
    }
    final initialId = widget.initial.providerId.trim();
    if (!_providerTouched &&
        _providerId == kCustomLlmProvider.id &&
        initialId.isNotEmpty &&
        initialId != kCustomLlmProvider.id) {
      final resolved = LlmProviderCatalog.instance.find(initialId);
      if (resolved != null) {
        _providerId = resolved.id;
        if (!resolved.custom) {
          _baseUrlController.text = resolved.baseUrl;
        }
      }
    }
    setState(() {});
  }

  void _applyProvider(String id) {
    final provider = LlmProviderCatalog.instance.find(id) ?? kCustomLlmProvider;
    _providerTouched = true;
    setState(() {
      _providerId = provider.id;
      if (!provider.custom) {
        _baseUrlController.text = provider.baseUrl;
      }
      if (provider.models.isNotEmpty) {
        _customModel = false;
        _modelController.text = provider.models.first.id;
      } else {
        _customModel = true;
      }
      _error = null;
      _testMessage = null;
      _testPassed = false;
    });
  }

  void _applyModel(String value) {
    if (value == _kCustomModelValue) {
      setState(() {
        _customModel = true;
        _error = null;
        _testMessage = null;
        _testPassed = false;
      });
      return;
    }
    setState(() {
      _customModel = false;
      _modelController.text = value;
      _error = null;
      _testMessage = null;
      _testPassed = false;
    });
  }

  LlmConfig? _validatedConfig() {
    final provider = _provider;
    final baseUrl = provider.custom
        ? _baseUrlController.text.trim()
        : provider.baseUrl;
    final model = _modelController.text.trim();
    final uri = Uri.tryParse(baseUrl);
    if (baseUrl.isEmpty ||
        uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      setState(() {
        _error = '请选择供应商，或为自定义供应商填写有效的 API 地址';
        _testMessage = null;
      });
      return null;
    }
    if (model.isEmpty) {
      setState(() {
        _error = '请选择或填写模型名称';
        _testMessage = null;
      });
      return null;
    }
    return LlmConfig(
      providerId: provider.id,
      baseUrl: baseUrl,
      apiKey: _apiKeyController.text.trim(),
      model: model,
    );
  }

  Future<void> _testConnection() async {
    if (_saving || _testing) {
      return;
    }
    final config = _validatedConfig();
    if (config == null) {
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _testMessage = null;
    });
    final service = LlmService();
    try {
      await service.ping(
        config: config,
        agent: widget.agent,
        timeout: const Duration(seconds: 10),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _testing = false;
        _testPassed = true;
        _testMessage = '连接成功，模型可用';
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Llm',
        '测试大模型连接失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _testing = false;
        _testPassed = false;
        _testMessage = '连接失败：$error';
      });
    } finally {
      service.close();
    }
  }

  Future<void> _save() async {
    if (_saving || _testing) {
      return;
    }

    final config = _validatedConfig();
    if (config == null) {
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _testMessage = null;
    });
    try {
      await widget.appConfig.writeLlmAgentConfig(widget.agent, config);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(config);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Llm',
        '保存大模型配置失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = '保存失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selectedModel =
        _provider.models.any((item) => item.id == _modelController.text)
        ? _modelController.text
        : _provider.models.isEmpty
        ? null
        : _provider.models.first.id;

    return AlertDialog(
      title: Text('${widget.agent.label}：大模型配置'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '选择供应商后会自动填入接口地址，并从推荐模型里挑选；'
                '模型列表只做推荐，也可以手填。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              _FieldLabel(label: '供应商'),
              const SizedBox(height: 6),
              InputDecorator(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.cloud_outlined, size: 18),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _providerId,
                    items: <DropdownMenuItem<String>>[
                      for (final provider
                          in LlmProviderCatalog.instance.selectableProviders(
                            includeId: _providerId,
                          ))
                        DropdownMenuItem<String>(
                          value: provider.id,
                          child: Text(
                            provider.custom || provider.enabled
                                ? provider.label
                                : '${provider.label}（已隐藏）',
                          ),
                        ),
                    ],
                    onChanged: _saving || _testing
                        ? null
                        : (value) {
                            if (value != null) {
                              _applyProvider(value);
                            }
                          },
                  ),
                ),
              ),
              if (_provider.custom) ...[
                const SizedBox(height: 14),
                _FieldLabel(label: 'API 地址'),
                const SizedBox(height: 6),
                TextField(
                  controller: _baseUrlController,
                  enabled: !_saving && !_testing,
                  style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                  decoration: const InputDecoration(
                    hintText: 'https://api.example.com/v1',
                    prefixIcon: Icon(Icons.link_rounded, size: 18),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              _FieldLabel(label: 'API 密钥（可选）'),
              const SizedBox(height: 6),
              TextField(
                controller: _apiKeyController,
                enabled: !_saving && !_testing,
                obscureText: _obscureKey,
                enableSuggestions: false,
                autocorrect: false,
                style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                decoration: InputDecoration(
                  hintText: '本地模型可以不填写',
                  prefixIcon: const Icon(Icons.key_outlined, size: 18),
                  suffixIcon: IconButton(
                    tooltip: _obscureKey ? '显示密钥' : '隐藏密钥',
                    onPressed: () {
                      setState(() => _obscureKey = !_obscureKey);
                    },
                    icon: Icon(
                      _obscureKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 18,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              _FieldLabel(label: '模型'),
              const SizedBox(height: 6),
              if (_provider.models.isNotEmpty && !_customModel)
                InputDecorator(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.memory_rounded, size: 18),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: selectedModel,
                      items: <DropdownMenuItem<String>>[
                        for (final item in _provider.models)
                          DropdownMenuItem<String>(
                            value: item.id,
                            child: Text(item.label),
                          ),
                        const DropdownMenuItem<String>(
                          value: _kCustomModelValue,
                          child: Text('自定义…'),
                        ),
                      ],
                      onChanged: _saving || _testing
                          ? null
                          : (value) {
                              if (value != null) {
                                _applyModel(value);
                              }
                            },
                    ),
                  ),
                )
              else
                TextField(
                  controller: _modelController,
                  enabled: !_saving && !_testing,
                  style: const TextStyle(fontSize: AppTextSizes.bodyLarge),
                  decoration: const InputDecoration(
                    hintText: '例如 gpt-4o-mini、deepseek-chat',
                    prefixIcon: Icon(Icons.memory_rounded, size: 18),
                  ),
                ),
              if (_provider.models.isNotEmpty && _customModel)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _saving || _testing
                        ? null
                        : () => _applyModel(_provider.models.first.id),
                    child: const Text('从推荐列表选择'),
                  ),
                ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: scheme.error,
                  ),
                ),
              ],
              if (_testMessage != null) ...[
                const SizedBox(height: 14),
                Text(
                  _testMessage!,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    color: _testPassed ? scheme.primary : scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                '这份配置只给「${widget.agent.label}」使用，另一个 agent 可以配不同的模型。'
                'API 密钥保存在本机配置文件中，不会随备份上传。',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.55,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving || _testing
              ? null
              : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: _saving || _testing ? null : _testConnection,
          child: Text(_testing ? '测试中…' : '测试连接'),
        ),
        FilledButton(
          onPressed: _saving || _testing ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontSize: AppTextSizes.body,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}
