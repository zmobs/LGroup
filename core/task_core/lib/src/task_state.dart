/// 任务状态：跨宿主契约里唯一的状态集合。
///
/// 这个枚举是「CLI 能按 id 判断」的前提：
/// - [id]（即 [name]）稳定，写进 JSON 的 `state` 字段，**下过盘、对外发过就不再改**；
/// - [label] 是给人看的中文，可能调整，脚本不要匹配它。
///
/// 集合是两个宿主状态的并集：
/// - 主终端 `TaskStatus` 的全部取值；
/// - 无头 agent 独有、主终端暂不产生的 [timeout]（执行超时）。
///
/// 不用 `failed` + `errorCode` 折叠超时的原因：分身控制台已经按超时单独展示，
/// 折叠会让用户看到的状态退化成「失败」，而契约的第一职责是描述现实。
/// 需要「失败」布尔判断的调用方用 [isFailure]，它把 [timeout] 一起算进去。
enum TaskState {
  /// 已登记但还没开始（计划任务等待下一次触发、刚入队的派发任务）。
  pending,

  /// 已触发，正在准备执行环境（创建进程 / 装配权限）。
  starting,

  /// 正在执行。
  running,

  /// 已请求停止，等待资源释放。
  stopping,

  /// 正常结束。
  succeeded,

  /// 执行失败。
  failed,

  /// 用户取消。
  cancelled,

  /// 到达触发点但未执行（应用没开、条件不满足、上一次还没结束）。
  skipped,

  /// 执行超时（目前只有无头 agent 产生）。
  timeout;

  /// 稳定标识，写进 JSON 的 `state` 字段。
  String get id => name;

  /// 展示文案；只用于界面与日志，不要拿它做逻辑判断。
  String get label => switch (this) {
    TaskState.pending => '待开始',
    TaskState.starting => '启动中',
    TaskState.running => '运行中',
    TaskState.stopping => '正在退出',
    TaskState.succeeded => '成功',
    TaskState.failed => '失败',
    TaskState.cancelled => '已取消',
    TaskState.skipped => '已跳过',
    TaskState.timeout => '超时',
  };

  /// 有执行体在手（不算还没开始的 [pending]）。
  bool get isActive =>
      this == TaskState.starting ||
      this == TaskState.running ||
      this == TaskState.stopping;

  /// 已登记但还没开始。
  bool get isPending => this == TaskState.pending;

  /// 终态：不会再变化。[pending] 不算。
  bool get isFinished => !isActive && !isPending;

  bool get isSuccess => this == TaskState.succeeded;

  /// 失败语义（含超时），供「成功/失败」二分的调用方使用。
  bool get isFailure => this == TaskState.failed || this == TaskState.timeout;

  bool get isCancelled => this == TaskState.cancelled;

  /// 解析状态 id；认不出来返回 null，由调用方决定兜底成什么。
  ///
  /// 兼容旧写法：`success` → [succeeded]、`canceled` → [cancelled]。
  static TaskState? tryParse(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value.trim()) {
      'pending' || 'queued' => TaskState.pending,
      'starting' => TaskState.starting,
      'running' => TaskState.running,
      'stopping' => TaskState.stopping,
      'succeeded' || 'success' => TaskState.succeeded,
      'failed' => TaskState.failed,
      'cancelled' || 'canceled' => TaskState.cancelled,
      'skipped' => TaskState.skipped,
      // worker 的确认超时也归到超时；契约不新增状态，避免 UI/CLI 再多一个分支。
      'timeout' || 'expired' => TaskState.timeout,
      _ => null,
    };
  }

  /// 解析历史 JSON 里的中文状态文案。
  ///
  /// 只用于读旧数据（旧 `tasks.list` 的 `status` 是中文标签），新写入一律用 [id]。
  static TaskState? tryParseLabel(Object? value) {
    if (value is! String) {
      return null;
    }
    return switch (value.trim()) {
      '待开始' || '排队中' => TaskState.pending,
      '启动中' => TaskState.starting,
      '运行中' || '执行中' => TaskState.running,
      '正在退出' => TaskState.stopping,
      '成功' || '已完成' => TaskState.succeeded,
      '失败' => TaskState.failed,
      '已取消' => TaskState.cancelled,
      '已跳过' => TaskState.skipped,
      '超时' => TaskState.timeout,
      _ => null,
    };
  }
}
