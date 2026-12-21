/// 观测点执行器：宿主负责具体采集，内核不关心网络、进程或文件。
library;

import 'observation_point.dart';
import 'snapshot.dart';

abstract class ObservationExecutor {
  /// 选中或需要采集时调用；重复调用应幂等。
  Future<void> start(ObservationPoint point);

  /// 不再需要时调用；重复调用应幂等。
  Future<void> stop(ObservationPoint point);

  /// 拉取一次并返回观测点级结果集。
  Future<ObservationSnapshot> fetch(ObservationPoint point);
}
