import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/app_logger.dart';

/// 应用技能包里的一个动作：只描述「怎么调用」，真正校验仍由 AppInvokeSpec 负责。
class AppSkillAction {
  const AppSkillAction({
    required this.id,
    required this.label,
    required this.description,
    required this.parameters,
    this.write = false,
    this.sessionResumable = false,
  });

  final String id;
  final String label;
  final String description;
  final Map<String, dynamic> parameters;
  final bool write;
  final bool sessionResumable;

  static AppSkillAction? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final id = map['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    return AppSkillAction(
      id: id,
      label: '${map['label'] ?? id}',
      description: '${map['description'] ?? ''}',
      parameters: map['parameters'] is Map
          ? Map<String, dynamic>.from(map['parameters'] as Map)
          : const <String, dynamic>{},
      write: map['write'] == true,
      sessionResumable: map['sessionResumable'] == true,
    );
  }
}

/// 一个应用的结构化技能描述 + 使用指南。
class AppSkill {
  const AppSkill({
    required this.appId,
    required this.name,
    required this.version,
    required this.defaultAction,
    required this.actions,
    required this.summary,
    required this.risk,
    required this.guide,
    this.limits = const <String>[],
    this.platforms = const <String>[],
    this.source = 'builtin',
  });

  final String appId;
  final String name;
  final String version;
  final String defaultAction;
  final List<AppSkillAction> actions;
  final String summary;
  final String risk;
  final String guide;
  final List<String> limits;
  final List<String> platforms;

  /// `builtin` / `runtime` / `local`：覆盖层优先级依次为 local > runtime > builtin。
  final String source;

  AppSkill withGuide(String value, String newSource) => AppSkill(
    appId: appId,
    name: name,
    version: version,
    defaultAction: defaultAction,
    actions: actions,
    summary: summary,
    risk: risk,
    guide: value,
    limits: limits,
    platforms: platforms,
    source: newSource,
  );

  static AppSkill? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final map = Map<String, dynamic>.from(value);
    final appId = map['appId'];
    if (appId is! String || appId.isEmpty) {
      return null;
    }
    final actions = <AppSkillAction>[];
    if (map['actions'] is List) {
      for (final item in map['actions'] as List) {
        final action = AppSkillAction.tryParse(item);
        if (action != null) {
          actions.add(action);
        }
      }
    }
    return AppSkill(
      appId: appId,
      name: '${map['name'] ?? appId}',
      version: '${map['version'] ?? '0'}',
      defaultAction: '${map['defaultAction'] ?? ''}',
      actions: actions,
      summary: '${map['summary'] ?? ''}',
      risk: '${map['risk'] ?? 'write'}',
      guide: '${map['guide'] ?? ''}',
      limits: [
        for (final item
            in map['limits'] is List ? map['limits'] as List : const [])
          '$item',
      ],
      platforms: [
        for (final item
            in map['platforms'] is List ? map['platforms'] as List : const [])
          '$item',
      ],
    );
  }
}

/// 应用技能仓库的本地消费者。
///
/// 内置快照来自构建时 assets；运行时可用 `skills/` 覆盖，`skills.local/` 再覆盖
/// 运行时版本。技能文本是提示词内容，**绝不接受被控设备推送**。
class AppSkillService {
  AppSkillService({this.dataDirectory});

  static const String assetPrefix = 'dobuilder-app-skills';
  final Directory? dataDirectory;

  final Map<String, AppSkill> _skills = <String, AppSkill>{};
  bool _loaded = false;

  List<AppSkill> get skills => List<AppSkill>.unmodifiable(_skills.values);

  AppSkill? skill(String appId) => _skills[appId.trim()];

  Future<void> load() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    try {
      final catalogText = await rootBundle.loadString(
        '$assetPrefix/catalog.json',
      );
      final decoded = jsonDecode(catalogText);
      final entries = decoded is Map && decoded['apps'] is List
          ? decoded['apps'] as List
          : const <Object>[];
      for (final entry in entries) {
        if (entry is! Map) {
          continue;
        }
        final appId = entry['appId'];
        final relative = entry['skill'];
        if (appId is! String || relative is! String) {
          continue;
        }
        final skill = await _loadSkill(appId, relative);
        if (skill != null) {
          _skills[appId] = skill;
        }
      }
    } catch (error) {
      AppLogger.instance.warn('AppSkills', '读取内置技能快照失败', error: error);
    }
  }

  Future<AppSkill?> _loadSkill(String appId, String relative) async {
    final runtimeRoot = dataDirectory == null
        ? null
        : Directory('${dataDirectory!.path}${Platform.pathSeparator}skills');
    final runtimeFile = runtimeRoot == null
        ? null
        : File('${runtimeRoot.path}${Platform.pathSeparator}$relative');
    final builtinAsset = '$assetPrefix/$relative';
    Map<String, dynamic>? decoded;
    var source = 'builtin';
    if (runtimeFile != null && await runtimeFile.exists()) {
      try {
        decoded = jsonDecode(
          await runtimeFile.readAsString(),
        ) as Map<String, dynamic>;
        source = 'runtime';
      } catch (error) {
        AppLogger.instance.warn(
          'AppSkills',
          '运行时技能包解析失败，回退内置版：$appId',
          error: error,
        );
      }
    }
    decoded ??= jsonDecode(
      await rootBundle.loadString(builtinAsset),
    ) as Map<String, dynamic>;
    final skill = AppSkill.tryParse(decoded);
    if (skill == null) {
      return null;
    }
    final guide = await _loadGuide(appId, skill.guide, relative, runtimeRoot);
    return skill.withGuide(guide, source);
  }

  Future<String> _loadGuide(
    String appId,
    String guideName,
    String skillRelative,
    Directory? runtimeRoot,
  ) async {
    // 用户覆盖层优先：它是纯本机文本，可编辑、可删掉恢复默认。
    if (dataDirectory != null && guideName.isNotEmpty) {
      final local = File(
        '${dataDirectory!.path}${Platform.pathSeparator}skills.local'
        '${Platform.pathSeparator}$appId${Platform.pathSeparator}$guideName',
      );
      if (await local.exists()) {
        try {
          return (await local.readAsString()).trim();
        } catch (_) {
          // 读失败就退回内置版，不让坏文件堵住模型。
        }
      }
    }
    if (runtimeRoot != null && guideName.isNotEmpty) {
      final directory = File(skillRelative).parent;
      final runtime = File(
        '${runtimeRoot.path}${Platform.pathSeparator}'
        '${directory.path}${Platform.pathSeparator}$guideName',
      );
      if (await runtime.exists()) {
        try {
          return (await runtime.readAsString()).trim();
        } catch (_) {}
      }
    }
    final base = skillRelative.substring(
      0,
      skillRelative.length - 'skill.json'.length,
    );
    try {
      final text = await rootBundle.loadString('$assetPrefix/$base$guideName');
      // 全文 ≤4KB：超出部分截断，避免一次把上下文撑爆。
      return text.length > 4096 ? text.substring(0, 4096) : text;
    } catch (error) {
      AppLogger.instance.warn('AppSkills', '技能指南缺失：$appId', error: error);
      return '';
    }
  }

  /// 常驻在工具说明里的短卡（≤200 字）：场景、动作、参数摘要、安装状态。
  String shortCard(
    AppSkill skill, {
    required bool installed,
    String version = '',
  }) {
    final actions = skill.actions
        .map((action) => '${action.id}(${action.write ? '写' : '读'})')
        .join('、');
    final buffer = StringBuffer(
      '${skill.name} ${skill.version}：${skill.summary}'
      '${actions.isEmpty ? '' : ' 动作：$actions'}'
      ' 设备：${installed ? '已安装' : '未安装'}',
    );
    if (version.isNotEmpty) {
      buffer.write(' $version');
    }
    final text = buffer.toString();
    return text.length > 200 ? text.substring(0, 200) : text;
  }
}
