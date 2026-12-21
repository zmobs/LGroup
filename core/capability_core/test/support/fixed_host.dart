import 'package:dobuilder_capability_core/capability_core.dart';

/// 固定目录 + 固定环境：golden / 文档测试共用，保证输出可复现。
CapabilityHost buildFixedHost({bool includeUnavailable = true}) {
  final registry = CapabilityRegistry();
  registry.registerAll(<CapabilityDescriptor>[
    CapabilityDescriptor(
      spec: CapabilitySpec(
        id: 'os.info',
        namespace: CapabilityNamespace.os,
        trust: CapabilityTrust.system,
        title: '主机信息',
        summary: '读取主机名、平台、CPU 数量、内存与磁盘容量，以及非回环 IPv4 地址。只读。',
        description:
            '读取本机基础信息，不执行命令、不读取进程命令行。'
            '脚本可通过 app.os.info() 调用。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        examples: const <CapabilityExample>[
          CapabilityExample(
            title: '读取主机信息',
            cli: 'dobuilder-agent cap invoke os.info',
            script: 'const info = await app.os.info()',
          ),
        ],
        errors: const <String>[CapabilityErrorCodes.failed],
        platforms: const <String>{'windows', 'macos', 'linux'},
        exposures: const <CapabilityExposure>{
          CapabilityExposure.cli,
          CapabilityExposure.script,
          CapabilityExposure.remote,
        },
        scriptPath: const <String>['os', 'info'],
        aliases: const <String>['device.info'],
      ),
      run: (context, args) async => const CapabilityResult.ok(
        message: 'ok',
        data: <String, Object?>{'hostname': 'demo-host', 'platform': 'macos'},
      ),
    ),
    CapabilityDescriptor(
      spec: CapabilitySpec(
        id: 'os.power.shutdown',
        namespace: CapabilityNamespace.os,
        trust: CapabilityTrust.system,
        title: '关机',
        summary: '安排这台设备在指定延迟后关机；Windows/Linux 可用 cancel 撤销，macOS 不可撤销。',
        description: '调用系统关机命令。延迟 5~600 秒，默认 5 秒；执行前必须由本机或服务端确认。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'action': <String, dynamic>{
              'type': 'string',
              'enum': <String>[
                'shutdown',
                'restart',
                'lock',
                'logout',
                'cancel',
              ],
              'description': '要执行的电源动作',
            },
            'delaySeconds': <String, dynamic>{
              'type': 'integer',
              'description': '5~600，默认 5',
            },
          },
          'required': <String>['action'],
        },
        examples: const <CapabilityExample>[
          CapabilityExample(
            title: '5 秒后关机',
            args: <String, dynamic>{'action': 'shutdown', 'delaySeconds': 60},
            cli:
                'dobuilder-agent cap invoke os.power.shutdown '
                "--args '{\"action\":\"shutdown\",\"delaySeconds\":60}' "
                '--confirmed',
          ),
        ],
        errors: const <String>[
          CapabilityErrorCodes.unsupportedPlatform,
          CapabilityErrorCodes.denied,
          CapabilityErrorCodes.failed,
        ],
        platforms: const <String>{'windows', 'macos', 'linux'},
        risk: CapabilityRisk.destructive,
        write: true,
        exposures: const <CapabilityExposure>{
          CapabilityExposure.cli,
          CapabilityExposure.remote,
        },
        approval: ApprovalPolicy.localOrServer,
        aliases: const <String>['system.power'],
        toolName: 'os_power_shutdown',
      ),
      run: (context, args) async => const CapabilityResult.ok(
        message: '已安排关机',
        data: <String, Object?>{'scheduledInSeconds': 60},
      ),
    ),
    CapabilityDescriptor(
      spec: CapabilitySpec(
        id: 'builtin.qr.generate',
        namespace: CapabilityNamespace.builtin,
        trust: CapabilityTrust.firstParty,
        title: '生成二维码',
        summary: '把文本编码成 PNG 二维码；返回字节或写入指定路径。',
        description: '纯 Dart 生成二维码，Flutter 页面只负责预览与保存。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'text': <String, dynamic>{
              'type': 'string',
              'description': '要编码的文本',
            },
            'size': <String, dynamic>{
              'type': 'integer',
              'description': '像素边长，默认 512',
            },
          },
          'required': <String>['text'],
        },
        examples: const <CapabilityExample>[
          CapabilityExample(
            title: '生成 512px 二维码',
            args: <String, dynamic>{'text': 'https://example.com'},
            cli:
                'dobuilder-agent cap invoke builtin.qr.generate '
                "--args '{\"text\":\"https://example.com\"}'",
          ),
        ],
        errors: const <String>[
          CapabilityErrorCodes.invalidArguments,
          CapabilityErrorCodes.failed,
        ],
        exposures: const <CapabilityExposure>{
          CapabilityExposure.cli,
          CapabilityExposure.script,
          CapabilityExposure.remote,
          CapabilityExposure.ui,
        },
        scriptPath: const <String>['qr', 'generate'],
      ),
      run: (context, args) async => const CapabilityResult.ok(
        message: 'ok',
        data: <String, Object?>{'format': 'png'},
      ),
    ),
    CapabilityDescriptor(
      spec: CapabilitySpec(
        id: 'native.screen.capture',
        namespace: CapabilityNamespace.native,
        trust: CapabilityTrust.system,
        title: '截屏',
        summary: '抓取整个桌面；需要屏幕录制权限与桌面会话。',
        description:
            'Windows 用 GDI，macOS 用 screencapture，Linux 用 grim。'
            'Flutter 的选区浮层是另一个 ui 会话。',
        parameters: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'path': <String, dynamic>{
              'type': 'string',
              'description': '保存路径，省略时返回字节',
            },
          },
        },
        examples: const <CapabilityExample>[
          CapabilityExample(
            title: '截取全屏',
            cli: 'dobuilder-agent cap invoke native.screen.capture',
          ),
        ],
        errors: const <String>[
          CapabilityErrorCodes.permissionMissing,
          CapabilityErrorCodes.noDesktopSession,
          CapabilityErrorCodes.failed,
        ],
        platforms: const <String>{'windows', 'macos', 'linux'},
        permissions: const <String>{'screen-recording'},
        exposures: const <CapabilityExposure>{
          CapabilityExposure.cli,
          CapabilityExposure.ui,
        },
        requiresDesktopSession: true,
      ),
      run: (context, args) async => const CapabilityResult.failure(
        CapabilityErrorCodes.permissionMissing,
        message: '缺少屏幕录制权限',
      ),
    ),
  ]);
  return CapabilityHost(
    registry: registry,
    environment: const CapabilityEnvironment(
      platform: 'macos',
      permissions: <String>{},
      desktopSession: true,
      daemonPresent: true,
      terminalLabel: '办公室 Mac',
      agentVersion: '0.1.0+abc1234.20261214',
      mode: 'daemon',
    ),
  );
}
