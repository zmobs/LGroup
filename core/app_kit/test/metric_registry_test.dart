import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/core/metrics/metric_descriptor.dart';
import 'package:lgroup_app_kit/core/metrics/metric_registry.dart';
import 'package:lgroup_app_kit/core/metrics/metric_value.dart';

void main() {
  late MetricRegistry registry;

  setUp(() {
    registry = MetricRegistry(clock: () => DateTime(2026, 12, 28, 10));
  });

  tearDown(() async {
    registry.dispose();
  });

  test('register 读取初值，listenable 变化时重读并广播', () async {
    final source = ValueNotifier<bool>(false);
    final changes = <MetricChange>[];
    final subscription = registry.watch('vault.unlocked').listen(changes.add);

    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'vault.unlocked',
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(source.value),
        listenable: source,
      ),
    );

    expect(registry.boolValue('vault.unlocked'), isFalse);
    expect(registry.read('vault.unlocked')?.revision, 1);

    source.value = true;
    await pumpEventQueue();
    expect(registry.boolValue('vault.unlocked'), isTrue);
    expect(registry.read('vault.unlocked')?.revision, 2);

    // 晚订阅：先收到当前快照，再收到后续变化。
    final lateChanges = <MetricChange>[];
    final lateSubscription = registry
        .watch('vault.unlocked')
        .listen(lateChanges.add);
    await pumpEventQueue();
    expect(lateChanges, hasLength(1));
    expect(lateChanges.single.current.value, const MetricBool(true));

    source.value = false;
    await pumpEventQueue();
    expect(lateChanges.last.current.value, const MetricBool(false));
    expect(changes.last.current.value, const MetricBool(false));

    await subscription.cancel();
    await lateSubscription.cancel();
    source.dispose();
  });

  test('值相等时重复通知不递增 revision、不广播', () async {
    final source = ValueNotifier<int>(1);
    var notifications = 0;
    registry.addListener(() => notifications++);
    final changes = <MetricChange>[];
    final subscription = registry.watch('task.running').listen(changes.add);

    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'task.running',
          owner: 'task',
          label: '运行中任务数',
          kind: MetricKind.integer,
        ),
        read: () => MetricInt(source.value),
        listenable: source,
      ),
    );
    await pumpEventQueue();
    final revision = registry.read('task.running')!.revision;
    final before = notifications;

    // 通知了但读取值相同：不广播、不递增。
    source.notifyListeners();
    expect(registry.read('task.running')!.revision, revision);
    expect(notifications, before);

    source.value = 2;
    await pumpEventQueue();
    expect(registry.read('task.running')!.revision, revision + 1);
    expect(notifications, before + 1);
    expect(changes.last.current.value, const MetricInt(2));

    await subscription.cancel();
    source.dispose();
  });

  test('publish 需先声明，类型不符抛错，相同值忽略', () {
    expect(
      () => registry.publish('backup.auto.pending', const MetricBool(true)),
      throwsStateError,
    );

    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'backup.auto.pending',
          owner: 'backup',
          label: '备份待补跑',
          kind: MetricKind.boolean,
        ),
        read: () => const MetricBool(false),
      ),
    );
    expect(
      () => registry.publish('backup.auto.pending', const MetricInt(1)),
      throwsArgumentError,
    );

    registry.publish('backup.auto.pending', const MetricBool(true));
    expect(registry.boolValue('backup.auto.pending'), isTrue);
    final revision = registry.read('backup.auto.pending')!.revision;

    registry.publish('backup.auto.pending', const MetricBool(true));
    expect(registry.read('backup.auto.pending')!.revision, revision);
  });

  test('同 id 覆盖时清理旧监听，owner 变更后按新 owner 注销', () {
    final oldSource = ValueNotifier<bool>(false);
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'vault.unlocked',
          owner: 'vault',
          label: '旧来源',
          kind: MetricKind.boolean,
        ),
        read: () => MetricBool(oldSource.value),
        listenable: oldSource,
      ),
    );
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'vault.unlocked',
          owner: 'vault',
          label: '新来源',
          kind: MetricKind.boolean,
        ),
        read: () => const MetricBool(true),
      ),
    );
    expect(registry.boolValue('vault.unlocked'), isTrue);

    oldSource.value = false;
    expect(registry.boolValue('vault.unlocked'), isTrue);

    registry.unregisterOwner('vault');
    expect(registry.read('vault.unlocked'), isNull);
    oldSource.dispose();
  });

  test('描述符校验 id 归属前缀，publicOnly 过滤预留出口', () {
    expect(
      () => registry.register(
        MetricRegistration(
          descriptor: const MetricDescriptor(
            id: 'unlocked',
            owner: 'vault',
            label: '坏 id',
            kind: MetricKind.boolean,
          ),
          read: () => const MetricBool(false),
        ),
      ),
      throwsArgumentError,
    );

    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'vault.unlocked',
          owner: 'vault',
          label: '保险箱已解锁',
          kind: MetricKind.boolean,
        ),
        read: () => const MetricBool(false),
      ),
    );
    registry.register(
      MetricRegistration(
        descriptor: const MetricDescriptor(
          id: 'task.running',
          owner: 'task',
          label: '运行中任务数',
          kind: MetricKind.integer,
          exposeToPlugins: true,
        ),
        read: () => const MetricInt(0),
      ),
    );

    expect(registry.snapshots(), hasLength(2));
    final publicSnapshots = registry.snapshots(publicOnly: true);
    expect(publicSnapshots, hasLength(1));
    expect(publicSnapshots.single.descriptor.id, 'task.running');
  });
}
