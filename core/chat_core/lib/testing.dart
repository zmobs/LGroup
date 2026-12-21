/// 聊天内核的测试替身。
///
/// 只给测试用：不要在应用代码里 import 这个入口（它带 `dart:io` 服务器实现）。
/// 主工程的 `test/support/fake_chat_server.dart` 只是这里的 re-export，
/// 保证 Flutter 侧测试与 `dart test` 下的 core 测试跑同一个假服务端。
library;

export 'src/testing/fake_chat_server.dart';
