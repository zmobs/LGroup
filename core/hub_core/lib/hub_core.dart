/// LGroup 主终端 Hub 内核（纯 Dart）。
///
/// 协议帧在 `package:lgroup_chat_core/lgroup_chat_core.dart`（`hub_protocol.dart`）；
/// 这里提供本地存储、幂等命令、daemon 骨架与控制端点，以及测试用的 Fake 实现。
library;

export 'src/attachment/hub_attachment_store.dart';
export 'src/attachment/hub_blob_service.dart';
export 'src/attachment/hub_blob_staging.dart';
export 'src/attachment/hub_blob_staging_coordinator.dart';
export 'src/attachment/hub_blob_staging_frames.dart';
export 'src/attachment/hub_blob_staging_peer.dart';
export 'src/backup/hub_backup_crypto.dart';
export 'src/backup/hub_backup_service.dart';
export 'src/chat/hub_chat_runtime.dart';
export 'src/chat/hub_client_frame_dispatcher.dart';
export 'src/cli/hub_cli.dart';
export 'src/commands/command_dedupe.dart';
export 'src/daemon/control_client.dart';
export 'src/daemon/control_endpoint.dart';
export 'src/daemon/control_server.dart';
export 'src/daemon/hub_daemon.dart';
export 'src/daemon/hub_event_bus.dart';
export 'src/daemon/hub_logger.dart';
export 'src/daemon/single_instance_lock.dart';
export 'src/host/hub_host_migration.dart';
export 'src/hub_paths.dart';
export 'src/hub_version.dart';
export 'src/link/hub_handshake.dart';
export 'src/link/hub_keys.dart';
export 'src/link/hub_lan_link.dart';
export 'src/link/hub_link_manager.dart';
export 'src/link/hub_link_session.dart';
export 'src/link/hub_pairing_service.dart';
export 'src/link/hub_peer_store.dart';
export 'src/link/hub_relay_link.dart';
export 'src/orchestrator/llm_client.dart';
export 'src/orchestrator/llm_config_store.dart';
export 'src/orchestrator/llm_orchestrator.dart';
export 'src/orchestrator/local_capability_bridge.dart';
export 'src/room/hub_bot_store.dart';
export 'src/room/hub_memory_store.dart';
export 'src/room/hub_room.dart';
export 'src/room/hub_run_store.dart';
export 'src/roster/hub_device_store.dart';
export 'src/storage/hub_database.dart';
export 'src/storage/hub_satellite_store.dart';
export 'src/storage/schema.dart';
export 'src/task/hub_run_engine.dart';
export 'src/task/hub_task_engine.dart';
export 'src/task/hub_task_policy.dart';
export 'src/task/hub_task_projection.dart';
export 'src/task/hub_task_store.dart';
export 'src/testing/fake_hub.dart' show FakeHub, FakePeer;
