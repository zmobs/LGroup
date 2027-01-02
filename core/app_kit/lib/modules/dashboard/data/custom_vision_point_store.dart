import 'dart:convert';
import 'dart:io';

import '../../../core/app_logger.dart';
import '../../../core/atomic_file.dart';
import '../domain/custom_vision_point.dart';

/// 自定义观测点列表的本地 JSON 存储。
class CustomVisionPointStore {
  CustomVisionPointStore(this.dataDirectory);

  final Directory dataDirectory;

  File get file => File(
    '${dataDirectory.path}${Platform.pathSeparator}vision'
    '${Platform.pathSeparator}custom_points.json',
  );

  Future<List<CustomVisionPoint>> load() async {
    try {
      if (!await file.exists()) {
        return const <CustomVisionPoint>[];
      }
      final decoded = jsonDecode(await file.readAsString());
      final rawList = decoded is Map ? decoded['points'] : decoded;
      if (rawList is! List) {
        return const <CustomVisionPoint>[];
      }
      return <CustomVisionPoint>[
        for (final item in rawList)
          if (CustomVisionPoint.fromJson(item) != null)
            CustomVisionPoint.fromJson(item)!,
      ];
    } catch (error) {
      AppLogger.instance.warn('Vision', '读取自定义观测点失败', error: error);
      return const <CustomVisionPoint>[];
    }
  }

  Future<void> save(List<CustomVisionPoint> points) async {
    await writeStringAtomically(
      file,
      jsonEncode(<String, Object?>{
        'version': 1,
        'points': <Object?>[for (final point in points) point.toJson()],
      }),
    );
  }
}
