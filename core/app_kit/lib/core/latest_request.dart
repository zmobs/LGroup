/// 防止过期的异步结果覆盖最新状态。
///
/// 调用 [next] 获取当前请求令牌，异步完成后用 [isCurrent] 判断是否仍然有效。
class LatestRequestGuard {
  int _token = 0;

  int next() => ++_token;

  bool isCurrent(int token) => token == _token;
}
