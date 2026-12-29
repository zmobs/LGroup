import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../models/llm_agent.dart';
import '../models/llm_provider.dart';
import '../models/llm_source.dart';
import '../services/llm/llm_provider_catalog.dart';
import '../services/llm/llm_service.dart';

const String _kCustomModelValue = '__custom__';

/// 新增 / 编辑一个代理源；返回填好的 [LlmSource]（id 保留传入值，由调用方落盘）。
Future<LlmSource?> showLlmSourceDialog(
  BuildContext context, {
  required LlmSource initial,
}) {
  return showDialog<LlmSource>(
    context: context,
    builder: (dialogContext) => LlmSourceDialog(initial: initial),
  );
}

/// 代理源编辑对话框：名称 + 供应商级联（地址 / 推荐模型）+ Key。
///
/// 与 agent 配置对话框同一套校验与「测试连接」体验；区别是这里多一个
/// 「名称」字段，且保存动作由调用方完成（对话框只返回值）。
class LlmSourceDialog extends StatefulWidget {
  const LlmSourceDialog({super.key, required this.initial});

  final LlmSource initial;

  @override
  State<LlmSourceDialog> createState() => _LlmSourceDialogState();
}

class _LlmSourceDialogState extends State<LlmSourceDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late String _providerId;
  late bool _customModel;

  bool _obscureKey = true;
  bool _providerTouched = false;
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
    _nameController = TextEditingController(text: widget.initial.name);
    _baseUrlController = TextEditingController(
      text: provider.custom ? widget.initial.baseUrl : provider.baseUrl,
    );
    _apiKeyController = TextEditingController(text: widget.initial.apiKey);
    _modelController = TextEditingController(text: model);
  }

  @override
  void dispose() {
    LlmProviderCatalog.instance.removeListener(_handleCatalogChanged);
    _nameController.dispose();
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

  Future<void> _copyField(String value, String label) async {
    final text = value.trim();
    if (text.isEmpty) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) {
      return;
    }
    context.showAppMessage('$label 已复制');
  }

  Widget _copyButton(String Function() valueBuilder, String label) {
    return IconButton(
      tooltip: '复制$label',
      visualDensity: VisualDensity.compact,
      icon: const Icon(Icons.content_copy_rounded, size: 18),
      onPressed: () => unawaited(_copyField(valueBuilder(), label)),
    );
  }

  LlmSource? _validatedSource() {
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
    return LlmSource(
      id: widget.initial.id,
      name: _nameController.text.trim(),
      providerId: provider.id,
      baseUrl: baseUrl,
      apiKey: _apiKeyController.text.trim(),
      model: model,
      keySalt: _apiKeyController.text.trim().isEmpty
          ? ''
          : widget.initial.keySalt,
    );
  }

  Future<void> _testConnection() async {
    if (_testing) {
      return;
    }
    final source = _validatedSource();
    if (source == null) {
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
        config: source.toLlmConfig(),
        agent: LlmAgentId.chat,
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
        '测试代理源连接失败',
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

  void _save() {
    final source = _validatedSource();
    if (source == null) {
      return;
    }
    Navigator.of(context).pop(source);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.initial.name.isEmpty ? '新增代理源' : '编辑代理源'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '代理源是可复用的接入配置：槽位绑定一个源即可发起请求，'
                '同一份源可以服务多个槽位。地址需是 OpenAI 兼容接口。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.6,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: '名称',
                  hintText: '例如：主力源 / 审核专用（不填按「源 N」展示）',
                  prefixIcon: const Icon(
                    Icons.bookmark_border_rounded,
                    size: 18,
                  ),
                  suffixIcon: _copyButton(() => _nameController.text, '名称'),
                ),
              ),
              const SizedBox(height: 14),
              _FieldLabel(label: '供应商'),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _providerId,
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.cloud_outlined, size: 18),
                      ),
                      items: [
                        for (final provider
                            in LlmProviderCatalog.instance.selectableProviders(
                              includeId: _providerId,
                            ))
                          DropdownMenuItem(
                            value: provider.id,
                            child: Text(
                              provider.custom || provider.enabled
                                  ? provider.label
                                  : '${provider.label}（已隐藏）',
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          _applyProvider(value);
                        }
                      },
                    ),
                  ),
                  _copyButton(() => _provider.label, '供应商'),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _baseUrlController,
                enabled: _provider.custom,
                decoration: InputDecoration(
                  labelText: 'API 地址',
                  hintText: 'https://api.example.com/v1',
                  prefixIcon: const Icon(Icons.link_rounded, size: 18),
                  suffixIcon: _copyButton(
                    () => _baseUrlController.text,
                    'API 地址',
                  ),
                  helperText: _provider.custom
                      ? '程序会自动在末尾拼接 /chat/completions'
                      : '由供应商预设，不可编辑',
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _apiKeyController,
                obscureText: _obscureKey,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  prefixIcon: const Icon(Icons.key_rounded, size: 18),
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _copyButton(() => _apiKeyController.text, 'API Key'),
                      IconButton(
                        tooltip: _obscureKey ? '显示明文' : '隐藏明文',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          _obscureKey
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                        onPressed: () =>
                            setState(() => _obscureKey = !_obscureKey),
                      ),
                    ],
                  ),
                  helperText: '保存时由保险箱加密；本地模型可留空',
                ),
              ),
              const SizedBox(height: 14),
              if (!_customModel)
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _modelController.text,
                        decoration: const InputDecoration(
                          labelText: '模型',
                          prefixIcon: Icon(Icons.memory_rounded, size: 18),
                        ),
                        items: [
                          for (final item in _provider.models)
                            DropdownMenuItem(
                              value: item.id,
                              child: Text(item.label),
                            ),
                          const DropdownMenuItem(
                            value: _kCustomModelValue,
                            child: Text('自定义…'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            _applyModel(value);
                          }
                        },
                      ),
                    ),
                    _copyButton(() => _modelController.text, '模型名称'),
                  ],
                )
              else
                TextField(
                  controller: _modelController,
                  decoration: InputDecoration(
                    labelText: '模型',
                    prefixIcon: const Icon(Icons.memory_rounded, size: 18),
                    suffixIcon: _copyButton(
                      () => _modelController.text,
                      '模型名称',
                    ),
                  ),
                ),
              if (!_customModel) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => _applyModel(_kCustomModelValue),
                    child: const Text('使用自定义模型'),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _testing
                        ? null
                        : () => unawaited(_testConnection()),
                    icon: _testing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.network_check_rounded, size: 16),
                    label: const Text('测试连接'),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _testMessage ?? '',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: _testPassed ? scheme.primary : scheme.error,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _testing ? null : _save,
          child: const Text('保存源'),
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
        fontSize: AppTextSizes.small,
        fontWeight: FontWeight.w600,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
