/// LGroup 主终端 Hub 内核（纯 Dart）。
///
/// 协议帧在 `package:lgroup_chat_core/lgroup_chat_core.dart`（`hub_protocol.dart`）；
/// 这里提供本地存储、幂等命令、daemon 骨架与控制端点，以及测试用的 Fake 实现。
library;

export 'src/cli/hub_cli.dart';
export 'src/commands/command_dedupe.dart';
export 'src/daemon/control_client.dart';
export 'src/daemon/control_endpoint.dart';
export 'src/daemon/control_server.dart';
export 'src/daemon/hub_daemon.dart';
export 'src/daemon/hub_logger.dart';
export 'src/daemon/single_instance_lock.dart';
export 'src/hub_paths.dart';
export 'src/hub_version.dart';
export 'src/storage/hub_database.dart';
export 'src/storage/schema.dart';
export 'src/testing/fake_hub.dart' show FakeHub, FakePeer;
