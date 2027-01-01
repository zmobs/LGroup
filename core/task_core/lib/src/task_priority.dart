/// 任务调度优先级：值越大越先被队列取出。
enum TaskPriority {
  low(0),
  normal(1),
  high(2);

  const TaskPriority(this.weight);

  final int weight;

  static TaskPriority fromId(Object? value) {
    final text = value is String ? value.trim().toLowerCase() : '';
    return switch (text) {
      'high' => TaskPriority.high,
      'low' => TaskPriority.low,
      _ => TaskPriority.normal,
    };
  }
}
