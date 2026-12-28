import 'dart:isolate';

import '../../core/app_logger.dart';
import '../../core/formatters.dart';
import '../cleaner_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 清理插件的执行入口；测试可以注入假实现，不碰真实磁盘。
abstract interface class CleanerActionRunner {
  List<CleanerCategory> categories();

  Future<Map<String, Object?>> scan(String id);

  Future<List<Map<String, Object?>>> clean(List<String> ids);
}

/// 真实清理执行器：扫描/删除放 isolate，失败回退主线程。
final class SystemCleanerActionRunner implements CleanerActionRunner {
  const SystemCleanerActionRunner();

  @override
  List<CleanerCategory> categories() => buildCleanerCategories();

  @override
  Future<Map<String, Object?>> scan(String id) async {
    try {
      return await Isolate.run(() => CleanerService.scanCategory(id));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Cleaner',
        'isolate 扫描 $id 失败，回退主线程重试',
        error: error,
        stackTrace: stackTrace,
      );
      return CleanerService.scanCategory(id);
    }
  }

  @override
  Future<List<Map<String, Object?>>> clean(List<String> ids) async {
    try {
      return await Isolate.run(() => CleanerService.cleanSelected(ids));
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Cleaner',
        'isolate 清理失败，回退主线程重试',
        error: error,
        stackTrace: stackTrace,
      );
      return CleanerService.cleanSelected(ids);
    }
  }
}

/// 清理动作的公共基类：只允许官方插件调用，并声明长任务超时。
abstract class CleanerActionHandler
    implements
        PluginActionHandler,
        PluginActionTimeoutAware,
        PluginActionPermissionAware {
  const CleanerActionHandler({this.runner = const SystemCleanerActionRunner()});

  final CleanerActionRunner runner;

  @override
  Set<String> get requiredPermissions => const <String>{'files'};
}

/// 扫描全部清理项：逐项上报结果，页面不用等全部扫完。
final class CleanerScanHandler extends CleanerActionHandler {
  const CleanerScanHandler({super.runner});

  @override
  String get id => 'cleaner.scan';

  @override
  Duration get timeout => const Duration(minutes: 5);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final categories = runner.categories();
    final results = <String, Map<String, Object?>>{};
    context.report(
      state: _scanState(
        categories: categories,
        results: results,
        scanning: true,
        progress: 0,
      ),
    );
    for (var index = 0; index < categories.length; index++) {
      if (context.isCancelled) {
        return PluginActionResult(
          state: _scanState(
            categories: categories,
            results: results,
            scanning: false,
            progress: categories.isEmpty ? 1 : index / categories.length,
          ),
          form: _scanForm(categories: categories, results: results),
          toast: '已取消扫描',
        );
      }
      final category = categories[index];
      results[category.id] = await runner.scan(category.id);
      context.report(
        state: _scanState(
          categories: categories,
          results: results,
          scanning: true,
          progress: (index + 1) / categories.length,
        ),
      );
    }
    return PluginActionResult(
      state: _scanState(
        categories: categories,
        results: results,
        scanning: false,
        progress: 1,
      ),
      form: _scanForm(categories: categories, results: results),
    );
  }
}

/// 清理选中的项目，完成后自动重新扫描。
final class CleanerCleanHandler extends CleanerActionHandler {
  const CleanerCleanHandler({super.runner});

  @override
  String get id => 'cleaner.clean';

  @override
  Duration get timeout => const Duration(minutes: 15);

  @override
  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  ) async {
    final categories = runner.categories();
    final ids = _selectedIds(categories, params);
    if (ids == null) {
      return const PluginActionResult.failure(
        '清理项参数不合法，请重新扫描后再试',
        code: 'bad_params',
      );
    }
    if (ids.isEmpty) {
      return const PluginActionResult.failure('请先选择要清理的项目', code: 'bad_params');
    }

    context.report(
      state: <String, Object?>{
        'cleaning': true,
        'cleaningCount': ids.length,
        'progress': 0,
      },
      toast: '开始清理 ${ids.length} 个清理项…',
    );

    try {
      final cleaned = await runner.clean(ids);
      var freedBytes = 0;
      var failed = 0;
      for (final result in cleaned) {
        freedBytes += result['freedBytes'] as int? ?? 0;
        failed += result['failed'] as int? ?? 0;
      }

      final results = <String, Map<String, Object?>>{};
      for (var index = 0; index < categories.length; index++) {
        final category = categories[index];
        results[category.id] = await runner.scan(category.id);
        context.report(
          state: <String, Object?>{
            'cleaning': true,
            'progress': (index + 1) / categories.length,
          },
        );
      }

      final freedLabel = formatBytes(freedBytes);
      return PluginActionResult(
        state: <String, Object?>{
          ..._scanState(
            categories: categories,
            results: results,
            scanning: false,
            progress: 1,
          ),
          'cleaning': false,
          'cleaningCount': 0,
          'lastFreedBytes': freedBytes,
          'lastFreedLabel': freedLabel,
          'lastFailed': failed,
        },
        form: _scanForm(categories: categories, results: results),
        toast: failed > 0
            ? '清理完成，释放 $freedLabel，$failed 个项目失败'
            : '清理完成，释放 $freedLabel',
      );
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Cleaner',
        '声明式插件清理失败',
        error: error,
        stackTrace: stackTrace,
      );
      return PluginActionResult(
        state: <String, Object?>{'cleaning': false, 'cleaningCount': 0},
        message: '清理失败：$error',
        code: 'cleaner_failed',
      );
    }
  }
}

/// 从 `selection`（按行布尔数组）或 `ids`（清理项 id 数组）解析选择。
///
/// 只接受当前目录里真实存在的清理项 id，插件不能传任意路径。
List<String>? _selectedIds(
  List<CleanerCategory> categories,
  Map<String, Object?> params,
) {
  final known = <String>{for (final category in categories) category.id};
  final rawIds = params['ids'];
  if (rawIds is List) {
    final result = <String>[];
    for (final item in rawIds) {
      if (item is! String || !known.contains(item) || result.contains(item)) {
        return null;
      }
      result.add(item);
    }
    return result;
  }
  final rawSelection = params['selection'];
  if (rawSelection is List) {
    final result = <String>[];
    for (var index = 0; index < categories.length; index++) {
      final selected =
          index < rawSelection.length && rawSelection[index] == true;
      if (selected) {
        result.add(categories[index].id);
      }
    }
    return result;
  }
  return null;
}

Map<String, Object?> _scanState({
  required List<CleanerCategory> categories,
  required Map<String, Map<String, Object?>> results,
  required bool scanning,
  required double progress,
}) {
  final rows = <Map<String, Object?>>[];
  var totalBytes = 0;
  var totalFiles = 0;
  var availableCount = 0;
  for (final category in categories) {
    final result = results[category.id];
    final bytes = result?['bytes'] as int? ?? 0;
    final fileCount = result?['fileCount'] as int? ?? 0;
    final denied = result?['denied'] as int? ?? 0;
    final exists = result?['exists'] as bool? ?? false;
    final error = result?['error'];
    final available = error == null && exists && bytes > 0;
    if (available) {
      availableCount++;
    }
    totalBytes += bytes;
    totalFiles += fileCount;
    rows.add(<String, Object?>{
      'id': category.id,
      'name': category.name,
      'description': category.description,
      'kind': category.kind.name,
      'requiresAdmin': category.requiresAdmin,
      'bytes': bytes,
      'fileCount': fileCount,
      'denied': denied,
      'exists': exists,
      'error': error,
      'available': available,
      'adminLabel': category.requiresAdmin ? '需管理员' : '普通权限',
      'statusLabel': error != null
          ? '扫描失败'
          : !exists
          ? '不存在'
          : bytes <= 0
          ? '无需清理'
          : denied > 0
          ? '部分不可读'
          : '可清理',
    });
  }
  return <String, Object?>{
    'categories': rows,
    'count': rows.length,
    'availableCount': availableCount,
    'totalBytes': totalBytes,
    'totalFiles': totalFiles,
    'totalLabel': formatBytes(totalBytes),
    'scanning': scanning,
    'cleaning': false,
    'progress': progress.clamp(0, 1),
    'selectAll': <bool>[for (final row in rows) row['available'] == true],
    'selectNone': <bool>[for (final _ in rows) false],
  };
}

Map<String, Object?> _scanForm({
  required List<CleanerCategory> categories,
  required Map<String, Map<String, Object?>> results,
}) {
  return <String, Object?>{
    'view': 'entries',
    'selected': <bool>[
      for (final category in categories)
        results[category.id]?['error'] == null &&
            (results[category.id]?['bytes'] as int? ?? 0) > 0,
    ],
  };
}
