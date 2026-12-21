import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/models/project_capability.dart';
import 'package:dobuilder_app_kit/models/project_record.dart';

ProjectRecord _record([Map<String, CapabilityState> states = const {}]) {
  return ProjectRecord(
    path: 'D:/p/demo',
    name: 'demo',
    lastOpenedAt: DateTime(2026, 1, 1),
    capabilityStates: states,
  );
}

void main() {
  test('buildState 命中规范 key build.<env>', () {
    final record = _record({
      'build.debug': const CapabilityState(
        fingerprint: 'fp-new',
        completedAt: 2,
      ),
    });
    final state = record.buildState(
      stateKey: 'build.debug',
      legacyKey: 'debug',
    );
    expect(state?.fingerprint, 'fp-new');
  });

  test('规范 key 缺失时回退旧能力 id 指纹', () {
    final record = _record({
      'pack': const CapabilityState(fingerprint: 'fp-old', completedAt: 1),
    });
    final state = record.buildState(stateKey: 'build.pack', legacyKey: 'pack');
    expect(state?.fingerprint, 'fp-old');
  });

  test('规范 key 优先于旧 key', () {
    final record = _record({
      'pack': const CapabilityState(fingerprint: 'fp-old', completedAt: 1),
      'build.pack': const CapabilityState(
        fingerprint: 'fp-new',
        completedAt: 2,
      ),
    });
    final state = record.buildState(stateKey: 'build.pack', legacyKey: 'pack');
    expect(state?.fingerprint, 'fp-new');
  });

  test('两者都缺失时返回 null', () {
    final record = _record();
    expect(
      record.buildState(stateKey: 'build.release', legacyKey: 'release'),
      isNull,
    );
  });
}
