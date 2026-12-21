import 'package:dobuilder_app_kit/services/chat/remote_bot_agent.dart';
import 'package:flutter_test/flutter_test.dart';

/// `device_command` 的解释器按目标平台选择：Windows 分身没有预装 bash，
/// 用系统自带的 powershell；worker 侧引擎在 Windows 默认白名单里放行
/// powershell / pwsh（见 worker `RuntimePolicyFile.execInterpretersFor`）。
void main() {
  test('device_command 解释器按目标平台选择', () {
    expect(deviceCommandInterpreterFor('windows'), 'powershell');
    expect(deviceCommandInterpreterFor('Windows'), 'powershell');
    expect(deviceCommandInterpreterFor(' macos '), 'bash');
    expect(deviceCommandInterpreterFor('linux'), 'bash');
    expect(deviceCommandInterpreterFor(''), 'bash');
    expect(deviceCommandInterpreterFor('harmonyos'), 'bash');
  });
}
