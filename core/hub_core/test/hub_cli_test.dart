import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_cli_');
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('version / 帮助 / 用法错误退出码', () async {
    final out = StringBuffer();
    final err = StringBuffer();
    expect(await runHubCli(<String>['version'], out: out, err: err), 0);
    expect(out.toString(), contains('lgroup-hub $kHubCoreVersion'));

    final helpOut = StringBuffer();
    expect(
      await runHubCli(<String>['--help'], out: helpOut, err: StringBuffer()),
      0,
    );
    expect(helpOut.toString(), contains('lgroup-hub serve'));

    final emptyOut = StringBuffer();
    expect(await runHubCli(<String>[], out: emptyOut, err: StringBuffer()), 64);

    final badOut = StringBuffer();
    final badErr = StringBuffer();
    expect(await runHubCli(<String>['bogus'], out: badOut, err: badErr), 64);
    expect(badErr.toString(), contains('未知命令'));
  });

  test('未运行时 status / shutdown / invoke 返回 2', () async {
    final dir = temp.path;
    for (final args in <List<String>>[
      <String>['status', '--data-dir', dir],
      <String>['shutdown', '--data-dir', dir],
      <String>['invoke', 'hub.ping', '--data-dir', dir],
    ]) {
      final out = StringBuffer();
      final err = StringBuffer();
      expect(
        await runHubCli(args, out: out, err: err),
        2,
        reason: '$args',
      );
      expect(err.toString(), contains('未运行'));
    }
  });

  test('运行中 status / invoke / shutdown 走真实控制端点', () async {
    final paths = HubPaths(temp.path);
    final daemon = HubDaemon(paths: paths);
    await daemon.start(primaryTerminalId: 'term_cli');
    addTearDown(() async {
      await daemon.stop();
    });

    final dir = temp.path;
    final statusOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['status', '--data-dir=$dir'],
        out: statusOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(statusOut.toString(), contains('"service": "lgroup-hub"'));
    expect(statusOut.toString(), contains(daemon.identity!.hubId));

    final pingOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['invoke', 'hub.ping', '--data-dir', dir],
        out: pingOut,
        err: StringBuffer(),
      ),
      0,
    );
    expect(pingOut.toString(), contains('"pong": true'));

    final badArgsErr = StringBuffer();
    expect(
      await runHubCli(
        <String>['invoke', 'hub.ping', '--args', '[1]', '--data-dir', dir],
        out: StringBuffer(),
        err: badArgsErr,
      ),
      64,
    );
    expect(badArgsErr.toString(), contains('JSON 对象'));

    final shutdownOut = StringBuffer();
    expect(
      await runHubCli(
        <String>['shutdown', '--data-dir', dir],
        out: shutdownOut,
        err: StringBuffer(),
      ),
      0,
    );
    await daemon.done.timeout(const Duration(seconds: 5));
    expect(paths.endpointFile.existsSync(), isFalse);

    final afterOut = StringBuffer();
    final afterErr = StringBuffer();
    expect(
      await runHubCli(
        <String>['status', '--data-dir', dir],
        out: afterOut,
        err: afterErr,
      ),
      2,
    );
  });
}
