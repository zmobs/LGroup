import 'package:lgroup_app_kit/modules/dashboard/presentation/dashboard_card_ui.dart';
import 'package:lgroup_app_kit/services/music_player_service.dart';
import 'package:lgroup_app_kit/services/plugins/motto_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

/// 内置面板与旧版市场插件面板的通用卡片文档。
///
/// 这里只描述声明式组件树与通用动作，不写 Widget：卡片外观仍由
/// `PluginUiRenderer` + 数据大盘卡片宿主统一渲染。旧版座右铭市场包不带卡片时，
/// 由 `PluginDashboardBridge` 用这里的内置文档兜底。
PluginUiDocument _parseBuiltinCard(String label, Map<String, Object?> raw) {
  final result = parsePluginUiDocument(raw);
  final document = result.value;
  if (document == null) {
    throw StateError(
      '内置卡片 $label 校验失败：${result.issues.map((issue) => issue.toString()).join('; ')}',
    );
  }
  return document;
}

final PluginUiDocument _musicCard = _parseBuiltinCard(
  'music',
  <String, Object?>{
    'schemaVersion': 1,
    'onLoad': <String, Object?>{'action': 'music.status'},
    'root': <String, Object?>{
      'type': 'column',
      'gap': 'xs',
      'justify': 'center',
      'children': <Object?>[
        <String, Object?>{
          'type': 'row',
          'align': 'center',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': <String, Object?>{'bind': 'state.panel.title'},
              'size': 'small',
              'weight': 'bold',
              'tone': 'secondary',
              'flex': 1,
            },
          ],
        },
        <String, Object?>{
          'type': 'text',
          'text': '还没在播放音乐',
          'size': 'small',
          'tone': 'secondary',
          'align': 'center',
          'visibleIf': <String, Object?>{
            'path': 'state.music.empty',
            'equals': true,
          },
        },
        <String, Object?>{
          'type': 'row',
          'align': 'center',
          'gap': 'xs',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': <String, Object?>{'bind': 'state.music.title'},
              'size': 'body',
              'weight': 'bold',
              'maxLines': 1,
              'flex': 1,
            },
            <String, Object?>{
              'type': 'button',
              'label': '',
              'icon': 'previous',
              'tooltip': '上一首',
              'variant': 'text',
              'compact': true,
              'onTap': <String, Object?>{'action': 'music.previous'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '',
              'icon': <String, Object?>{'bind': 'state.music.playIcon'},
              'tooltip': '播放 / 暂停',
              'variant': 'text',
              'compact': true,
              'onTap': <String, Object?>{'action': 'music.toggle'},
            },
            <String, Object?>{
              'type': 'button',
              'label': '',
              'icon': 'next',
              'tooltip': '下一首',
              'variant': 'text',
              'compact': true,
              'onTap': <String, Object?>{'action': 'music.next'},
            },
          ],
          'visibleIf': <String, Object?>{
            'path': 'state.music.empty',
            'equals': false,
          },
        },
        <String, Object?>{
          'type': 'progress',
          'value': <String, Object?>{'bind': 'state.music.progress'},
          'thickness': 3,
          'visibleIf': <String, Object?>{
            'path': 'state.music.empty',
            'equals': false,
          },
        },
        <String, Object?>{
          'type': 'row',
          'justify': 'spaceBetween',
          'children': <Object?>[
            <String, Object?>{
              'type': 'text',
              'text': <String, Object?>{'bind': 'state.music.artist'},
              'size': 'small',
              'tone': 'secondary',
              'maxLines': 1,
              'flex': 1,
            },
            <String, Object?>{
              'type': 'text',
              'text': <String, Object?>{'bind': 'state.music.time'},
              'size': 'small',
              'tone': 'secondary',
            },
          ],
          'visibleIf': <String, Object?>{
            'path': 'state.music.empty',
            'equals': false,
          },
        },
      ],
    },
  },
);

const PluginDashboardTick _musicTick = PluginDashboardTick(
  action: 'music.status',
  intervalSeconds: 1,
);

/// 音乐「正在播放」面板的通用卡片绑定。
DashboardCardUiBinding musicDashboardCardBinding() {
  return DashboardCardUiBinding(
    pluginId: 'builtin.music',
    card: _musicCard,
    dispatcher: const MusicCardDispatcher(),
    tick: _musicTick,
  );
}

final PluginUiDocument
_mottoFallbackCard = _parseBuiltinCard('motto-fallback', <String, Object?>{
  'schemaVersion': 1,
  'onLoad': <String, Object?>{'action': 'motto.status'},
  'root': <String, Object?>{
    'type': 'column',
    'gap': 'xs',
    // 顶部对齐：标题行贴卡片顶端，画笔按钮落在真正的右上角；正文放在
    // 剩余空间里居中，避免整块内容浮在卡片垂直中间。
    'justify': 'start',
    // stretch 让子节点占满卡片宽度，内部 text 的 align: center 才真正居中。
    'align': 'stretch',
    'padding': 'sm',
    'children': <Object?>[
      // 页面槽位（168px）：标题行贴顶 + 正文在剩余空间居中。
      <String, Object?>{
        'type': 'row',
        // start 让画笔按钮与标题顶端对齐；默认的 center 会把按钮压在
        // 标题文字的垂直中线上，看起来像浮在卡片中间。
        'align': 'start',
        'gap': 'sm',
        'visibleIf': <String, Object?>{'path': 'env.compact', 'equals': false},
        'children': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{'bind': 'state.panel.title'},
            'size': 'small',
            'weight': 'bold',
            'tone': 'secondary',
            'flex': 1,
          },
          <String, Object?>{
            'type': 'button',
            'label': '',
            'icon': 'edit',
            'tooltip': '编辑座右铭',
            'variant': 'text',
            'size': 'xs',
            'onTap': <String, Object?>{'action': 'dashboard.open_settings'},
          },
        ],
      },
      <String, Object?>{
        'type': 'column',
        'flex': 1,
        'justify': 'center',
        'align': 'stretch',
        'gap': 'xs',
        'visibleIf': <String, Object?>{'path': 'env.compact', 'equals': false},
        'children': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': <String, Object?>{'bind': 'state.motto.text'},
            'size': 'title',
            'weight': 'medium',
            'align': 'center',
            'maxLines': 2,
            'transition': 'fade',
            'fontFamily': <String, Object?>{'bind': 'state.motto.fontFamily'},
            'fontSize': <String, Object?>{'bind': 'state.motto.fontSize'},
            'visibleIf': <String, Object?>{
              'path': 'state.motto.empty',
              'equals': false,
            },
          },
          <String, Object?>{
            'type': 'text',
            'text': '点击写下你的座右铭',
            'size': 'small',
            'tone': 'secondary',
            'align': 'center',
            'transition': 'fade',
            'visibleIf': <String, Object?>{
              'path': 'state.motto.empty',
              'equals': true,
            },
          },
        ],
      },
      // 顶部紧凑槽位（108px）：标题行放不下，正文与编辑按钮并排，
      // 整块在槽位里居中。
      <String, Object?>{
        'type': 'column',
        'flex': 1,
        'justify': 'center',
        'align': 'stretch',
        'gap': 'xs',
        'visibleIf': <String, Object?>{'path': 'env.compact', 'equals': true},
        'children': <Object?>[
          <String, Object?>{
            'type': 'row',
            'align': 'center',
            'gap': 'sm',
            'visibleIf': <String, Object?>{
              'path': 'state.motto.empty',
              'equals': false,
            },
            'children': <Object?>[
              <String, Object?>{
                'type': 'text',
                'text': <String, Object?>{'bind': 'state.motto.text'},
                'size': 'title',
                'weight': 'medium',
                'align': 'center',
                'maxLines': 2,
                'transition': 'fade',
                'fontFamily': <String, Object?>{
                  'bind': 'state.motto.fontFamily',
                },
                'fontSize': <String, Object?>{'bind': 'state.motto.fontSize'},
                'flex': 1,
              },
              <String, Object?>{
                'type': 'button',
                'label': '',
                'icon': 'edit',
                'tooltip': '编辑座右铭',
                'variant': 'text',
                'size': 'xs',
                'onTap': <String, Object?>{'action': 'dashboard.open_settings'},
              },
            ],
          },
          <String, Object?>{
            'type': 'text',
            'text': '点击写下你的座右铭',
            'size': 'small',
            'tone': 'secondary',
            'align': 'center',
            'transition': 'fade',
            'visibleIf': <String, Object?>{
              'path': 'state.motto.empty',
              'equals': true,
            },
          },
        ],
      },
    ],
  },
});

const PluginDashboardTick _mottoTick = PluginDashboardTick(
  action: 'motto.status',
  intervalSeconds: 1,
);

/// 旧版座右铭市场包（只带 ui.json）使用的通用卡片。
PluginUiDocument? builtinFallbackCard(String panelId) {
  return panelId == MottoService.pluginId ? _mottoFallbackCard : null;
}

/// 旧版卡片需要的宿主 tick；新版插件自带卡片时由插件自己声明。
PluginDashboardTick? builtinFallbackTick(String panelId) {
  return panelId == MottoService.pluginId ? _mottoTick : null;
}

/// 把旧版卡片的宿主动作包装到插件自身的调度器外面。
PluginActionDispatcher Function(PluginActionDispatcher delegate)?
builtinFallbackDispatcherWrapper(String panelId) {
  if (panelId != MottoService.pluginId) {
    return null;
  }
  return (delegate) => MottoCardDispatcher(delegate: delegate);
}

/// 音乐卡片的宿主动作：读播放内核并把状态写回 `state.music`。
class MusicCardDispatcher implements PluginActionDispatcher {
  const MusicCardDispatcher();

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    final service = MusicPlayerService.instance;
    if (!service.initialized) {
      if (action == 'music.status') {
        return PluginActionResult(state: _musicState(service));
      }
      return PluginActionResult(
        ok: false,
        code: 'not_ready',
        message: '音乐播放器尚未初始化',
        state: _musicState(service),
      );
    }
    switch (action) {
      case 'music.status':
        break;
      case 'music.toggle':
        await service.playPause();
      case 'music.previous':
        await service.seekToPrevious();
      case 'music.next':
        await service.seekToNext();
      default:
        return PluginActionResult.failure(
          '未知的音乐动作「$action」',
          code: 'action_unknown',
        );
    }
    return PluginActionResult(state: _musicState(service));
  }

  static Map<String, Object?> _musicState(MusicPlayerService service) {
    if (!service.initialized) {
      return <String, Object?>{'music': _emptyState()};
    }
    final track = service.currentTrack;
    if (track == null) {
      return <String, Object?>{'music': _emptyState()};
    }
    final player = service.player;
    final position = player.position;
    final duration = player.duration ?? Duration.zero;
    final total = duration.inMilliseconds;
    final ratio = total > 0
        ? (position.inMilliseconds / total).clamp(0.0, 1.0)
        : 0.0;
    final playing = service.playing;
    return <String, Object?>{
      'music': <String, Object?>{
        'empty': false,
        'title': track.title,
        'artist': track.artistOrUnknown,
        'progress': ratio,
        'time': '${_format(position)} / ${_format(duration)}',
        'playing': playing,
        'playIcon': playing ? 'pause' : 'play',
      },
    };
  }

  static Map<String, Object?> _emptyState() {
    return <String, Object?>{
      'empty': true,
      'title': '',
      'artist': '',
      'progress': 0.0,
      'time': '',
      'playing': false,
      'playIcon': 'play',
    };
  }

  static String _format(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60);
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

/// 座右铭旧版卡片的宿主动作：推进轮播并把当前文案/样式写回 `state.motto`。
class MottoCardDispatcher implements PluginActionDispatcher {
  MottoCardDispatcher({
    this.delegate,
    MottoService? service,
    DateTime Function()? now,
  }) : _service = service ?? MottoService.instance,
       _now = now ?? DateTime.now;

  final PluginActionDispatcher? delegate;
  final MottoService _service;
  final DateTime Function() _now;

  String? _signature;
  DateTime? _since;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    if (action != 'motto.status') {
      final delegate = this.delegate;
      if (delegate == null) {
        return PluginActionResult.failure(
          '未注册的动作「$action」',
          code: 'action_unknown',
        );
      }
      return delegate.dispatch(action, params, reporter: reporter);
    }
    final service = _service;
    await service.load();
    return PluginActionResult(
      state: _status(service, compact: params['compact'] == true),
    );
  }

  Map<String, Object?> _status(MottoService service, {required bool compact}) {
    final mottos = service.mottos;
    final style = service.style;
    final empty = mottos.isEmpty;
    String text = '';
    if (!empty) {
      final interval = service.intervalSeconds < 1
          ? 1
          : service.intervalSeconds;
      final signature =
          '${mottos.join('\u0000')}|$interval|${style.fontFamily ?? ''}';
      final now = _now();
      if (_signature != signature || _since == null || now.isBefore(_since!)) {
        _signature = signature;
        _since = now;
      }
      final elapsed = now.difference(_since!);
      final index =
          (elapsed.inMilliseconds ~/ (interval * 1000)) % mottos.length;
      text = mottos[index];
    }
    return <String, Object?>{
      'motto': <String, Object?>{
        'empty': empty,
        'text': text,
        'fontFamily': style.fontFamily,
        // 卡片槽位是定高的（顶部 108px / 页面 168px），字号必须按槽位封顶，
        // 否则用户选 32px 时正文会整块溢出到卡片外面。
        'fontSize': _cardFontSize(style.fontSize, compact: compact),
        'intervalSeconds': service.intervalSeconds,
      },
    };
  }

  /// 卡片里可用的字号上限：紧凑槽位 16px，页面槽位 22px。
  static double _cardFontSize(double? size, {required bool compact}) {
    final limit = compact ? 16.0 : 22.0;
    final value = size ?? limit;
    if (value < 10) {
      return 10;
    }
    return value > limit ? limit : value;
  }
}
