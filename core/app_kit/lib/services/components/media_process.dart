import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 启动子进程的可注入入口：测试里替换成不真正执行的分派器。
typedef MediaProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

Future<Process> startMediaProcess(String executable, List<String> arguments) {
  // Windows 的 CreateProcess 不能直接执行 .bat/.cmd，需要走 shell；
  // 真正的 ffmpeg 是 exe，这条分支只服务于测试替身。
  final isBatch =
      Platform.isWindows &&
      RegExp(r'\.(bat|cmd)$', caseSensitive: false).hasMatch(executable);
  return Process.start(
    executable,
    arguments,
    runInShell: isBatch,
    workingDirectory: p.dirname(executable),
  );
}

/// 参数不合法（由插件传入导致）：带稳定的错误码，供页面区分「参数错」与「没装组件」。
final class MediaArgumentException implements Exception {
  const MediaArgumentException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

/// 一次转码请求：只接受结构化白名单字段，argv 由宿主拼装。
final class MediaTranscodeRequest {
  const MediaTranscodeRequest({
    required this.input,
    required this.output,
    this.copy = false,
    this.startSec = 0,
    this.durationSec = 0,
    this.videoCodec = '',
    this.audioCodec = '',
    this.crf,
    this.preset = '',
    this.scale = '',
  });

  final String input;
  final String output;
  final bool copy;
  final num startSec;
  final num durationSec;
  final String videoCodec;
  final String audioCodec;
  final int? crf;
  final String preset;
  final String scale;

  static const Set<String> _presets = <String>{
    'ultrafast',
    'superfast',
    'veryfast',
    'faster',
    'fast',
    'medium',
    'slow',
    'slower',
    'veryslow',
  };

  static final RegExp _scalePattern = RegExp(
    r'^(-?\d{1,5}|-2):(-?\d{1,5}|-2)$',
  );

  /// 从动作参数解析；任何未知/越界值都直接拒绝，不做“猜一个”。
  factory MediaTranscodeRequest.fromParams(Map<String, Object?> params) {
    final input = _absolutePath(params['input'], 'input');
    final output = _absolutePath(params['output'], 'output');
    if (p.normalize(input) == p.normalize(output)) {
      throw const MediaArgumentException('invalid_output', '输入与输出不能是同一个文件');
    }

    final copy = params['copy'];
    if (copy != null && copy is! bool) {
      throw const MediaArgumentException('invalid_copy', 'copy 必须是布尔值');
    }
    final startSec = _nonNegativeNumber(params['startSec'], 'startSec');
    final durationSec = _nonNegativeNumber(
      params['durationSec'],
      'durationSec',
    );

    final videoCodec = _stringOf(params['videoCodec']);
    if (videoCodec.isNotEmpty &&
        videoCodec != 'copy' &&
        videoCodec != 'none' &&
        !videoEncoderChains.containsKey(videoCodec)) {
      throw MediaArgumentException(
        'invalid_video_codec',
        'videoCodec 只支持 ${<String>[...videoEncoderChains.keys, 'copy', 'none'].join(' / ')}',
      );
    }

    final audioCodec = _stringOf(params['audioCodec']);
    if (audioCodec.isNotEmpty &&
        audioCodec != 'copy' &&
        audioCodec != 'none' &&
        !audioEncoderChains.containsKey(audioCodec)) {
      throw MediaArgumentException(
        'invalid_audio_codec',
        'audioCodec 只支持 ${<String>[...audioEncoderChains.keys, 'copy', 'none'].join(' / ')}',
      );
    }

    final rawCrf = params['crf'];
    int? crf;
    if (rawCrf != null) {
      if (rawCrf is! int || rawCrf < 0 || rawCrf > 51) {
        throw const MediaArgumentException('invalid_crf', 'crf 必须是 0~51 的整数');
      }
      crf = rawCrf;
    }

    final preset = _stringOf(params['preset']);
    if (preset.isNotEmpty && !_presets.contains(preset)) {
      throw MediaArgumentException(
        'invalid_preset',
        'preset 只支持 ${_presets.join(' / ')}',
      );
    }

    final scale = _stringOf(params['scale']);
    if (scale.isNotEmpty && !_scalePattern.hasMatch(scale)) {
      throw const MediaArgumentException(
        'invalid_scale',
        'scale 必须是「宽:高」形式，如 1280:-2 或 -2:720',
      );
    }

    return MediaTranscodeRequest(
      input: input,
      output: output,
      copy: copy == true,
      startSec: startSec,
      durationSec: durationSec,
      videoCodec: videoCodec,
      audioCodec: audioCodec,
      crf: crf,
      preset: preset,
      scale: scale,
    );
  }

  /// 归一化后的结构化参数；传给插件提供者时只带白名单字段。
  Map<String, Object?> toParams() {
    return <String, Object?>{
      'input': input,
      'output': output,
      'copy': copy,
      'startSec': startSec,
      'durationSec': durationSec,
      'videoCodec': videoCodec,
      'audioCodec': audioCodec,
      if (crf != null) 'crf': crf,
      'preset': preset,
      'scale': scale,
    };
  }

  /// 每个视频别名按「首选到兜底」排列：先 LGPL 软件编码，再平台硬件编码。
  ///
  /// 顺序固定，便于日志与页面解释；实际可用的那个由 `ffmpeg -encoders` 探测决定。
  static const Map<String, List<String>> videoEncoderChains =
      <String, List<String>>{
        'h264': <String>[
          'libopenh264',
          'h264_videotoolbox',
          'h264_nvenc',
          'h264_qsv',
          'h264_amf',
        ],
        'hevc': <String>[
          'libkvazaar',
          'hevc_videotoolbox',
          'hevc_nvenc',
          'hevc_qsv',
          'hevc_amf',
        ],
        'vp9': <String>['libvpx-vp9'],
        'av1': <String>['libsvtav1', 'libaom-av1'],
      };

  static const Map<String, List<String>> audioEncoderChains =
      <String, List<String>>{
        'aac': <String>['aac'],
        'opus': <String>['libopus', 'opus'],
        'mp3': <String>['libmp3lame', 'libshine'],
      };

  /// 当前请求使用的视频别名（`h264` / `hevc` / `vp9` / `av1` / `copy` / `none`）。
  String get resolvedVideoAlias => videoCodec.isEmpty ? 'h264' : videoCodec;

  /// 当前请求使用的音频别名（`aac` / `opus` / `mp3` / `copy` / `none`）。
  String get resolvedAudioAlias => audioCodec.isEmpty ? 'aac' : audioCodec;

  /// 拼装 argv：固定前缀 + 白名单参数，绝不接受调用方自带参数。
  ///
  /// [videoEncoder] / [audioEncoder] 是探测后实际选中的编码器名；不传时用链条首选，
  /// 便于没有探测能力的调用方保持旧行为。
  List<String> buildArguments({String? videoEncoder, String? audioEncoder}) {
    final args = <String>[
      '-hide_banner',
      '-nostdin',
      '-y',
      '-progress',
      'pipe:1',
      '-nostats',
    ];
    if (startSec > 0) {
      args.addAll(<String>['-ss', startSec.toString()]);
    }
    if (durationSec > 0) {
      args.addAll(<String>['-t', durationSec.toString()]);
    }
    args.addAll(<String>['-i', input]);

    if (copy) {
      args.addAll(<String>['-c', 'copy']);
    } else {
      final video = resolvedVideoAlias;
      if (video == 'none') {
        args.add('-vn');
      } else if (video == 'copy') {
        args.addAll(<String>['-c:v', 'copy']);
      } else {
        final encoder = videoEncoder ?? videoEncoderChains[video]!.first;
        args.addAll(_videoEncoderArgs(encoder));
        if (scale.isNotEmpty) {
          args.addAll(<String>['-vf', 'scale=$scale']);
        }
      }

      final audio = resolvedAudioAlias;
      if (audio == 'none') {
        args.add('-an');
      } else if (audio == 'copy') {
        args.addAll(<String>['-c:a', 'copy']);
      } else {
        args.addAll(<String>[
          '-c:a',
          audioEncoder ?? audioEncoderChains[audio]!.first,
        ]);
      }
    }

    args.add(output);
    return args;
  }

  /// 各编码器的质量参数：只对确认支持的编码器下参数，其余走默认值。
  ///
  /// 不猜：libopenh264 不认 `-crf`、`-preset`；硬件编码器的质量参数各不相同，
  /// 统一不传，避免「参数不合法」把任务直接失败。
  List<String> _videoEncoderArgs(String encoder) {
    final args = <String>['-c:v', encoder];
    final isSoft = encoder.startsWith('lib');
    if (!isSoft) {
      return args;
    }
    switch (encoder) {
      case 'libvpx-vp9':
        args.addAll(<String>['-b:v', '0']);
        if (crf != null) {
          args.addAll(<String>['-crf', '$crf']);
        }
      case 'libsvtav1':
        if (crf != null) {
          args.addAll(<String>['-crf', '$crf']);
        }
      case 'libkvazaar':
        if (crf != null) {
          args.addAll(<String>['-crf', '$crf']);
        }
        if (preset.isNotEmpty) {
          args.addAll(<String>['-preset', preset]);
        }
      case 'libx264':
      case 'libx265':
        // 仅 GPL 变体才有；行为与 x264/x265 一致。
        if (crf != null) {
          args.addAll(<String>['-crf', '$crf']);
        }
        if (preset.isNotEmpty) {
          args.addAll(<String>['-preset', preset]);
        }
      case 'libopenh264':
        break;
      default:
        if (crf != null) {
          args.addAll(<String>['-crf', '$crf']);
        }
    }
    return args;
  }

  static String _absolutePath(Object? raw, String field) {
    if (raw is! String || raw.trim().isEmpty) {
      throw MediaArgumentException('invalid_$field', '$field 必须是绝对路径');
    }
    final value = raw.trim();
    if (value.contains('\u0000') || !p.isAbsolute(value)) {
      throw MediaArgumentException('invalid_$field', '$field 必须是绝对路径');
    }
    return value;
  }

  static num _nonNegativeNumber(Object? raw, String field) {
    if (raw == null) {
      return 0;
    }
    if (raw is! num || raw < 0 || raw.isNaN || raw.isInfinite) {
      throw MediaArgumentException('invalid_$field', '$field 必须是非负数');
    }
    return raw;
  }

  static String _stringOf(Object? raw) {
    if (raw == null) {
      return '';
    }
    if (raw is! String) {
      throw const MediaArgumentException('invalid_param', '字符串参数必须是字符串');
    }
    return raw.trim();
  }
}

/// `-progress pipe:1` 的进度累加器。
///
/// ffmpeg 按行输出 `key=value`；`out_time_us` 是微秒（`out_time_ms` 也是微秒，
/// 是 ffmpeg 的历史命名问题，这里统一按微秒处理）。
final class MediaProgress {
  int outTimeMs = 0;
  double? speed;
  bool done = false;

  /// 解析一行；不是进度行返回 false。
  bool applyLine(String line) {
    final text = line.trim();
    final separator = text.indexOf('=');
    if (separator <= 0) {
      return false;
    }
    final key = text.substring(0, separator).trim();
    final value = text.substring(separator + 1).trim();
    switch (key) {
      case 'out_time_us':
      case 'out_time_ms':
        final micros = int.tryParse(value);
        if (micros != null && micros > 0) {
          outTimeMs = micros ~/ 1000;
        }
        return true;
      case 'speed':
        final parsed = double.tryParse(value.replaceAll('x', ''));
        if (parsed != null) {
          speed = parsed;
        }
        return true;
      case 'progress':
        done = value == 'end';
        return true;
      default:
        return false;
    }
  }

  /// 百分比；总时长未知时返回 -1（页面显示不确定进度）。
  double percentOf(int totalDurationMs) {
    if (totalDurationMs <= 0) {
      return -1;
    }
    final percent = outTimeMs * 100 / totalDurationMs;
    if (percent.isNaN || percent.isInfinite) {
      return -1;
    }
    return percent.clamp(0, 100).toDouble();
  }

  Map<String, Object?> toState({
    required int totalDurationMs,
    bool done = false,
  }) {
    return <String, Object?>{
      'progress': percentOf(totalDurationMs).round(),
      'outTimeMs': outTimeMs,
      'speed': speed == null ? '' : '${speed!.toStringAsFixed(2)}x',
      'done': done || this.done,
    };
  }
}

/// `ffmpeg -encoders` 的解析结果：只关心「这个构建里到底有哪些编码器」。
final class FfmpegEncoders {
  const FfmpegEncoders(this.names);

  final Set<String> names;

  /// 形如 ` V....D libx264              H.264 / AVC ...`；只取前两列。
  static final RegExp _linePattern = RegExp(r'^\s*[VAS][A-Z.]{0,6}\s+(\S+)');

  factory FfmpegEncoders.parse(String output) {
    final names = <String>{};
    for (final line in const LineSplitter().convert(output)) {
      final match = _linePattern.firstMatch(line);
      if (match != null) {
        names.add(match.group(1)!);
      }
    }
    return FfmpegEncoders(names);
  }

  bool has(String name) => names.contains(name);

  /// 按链条顺序取第一个可用的编码器；都不可用返回 null。
  String? pick(Iterable<String> chain) {
    for (final name in chain) {
      if (names.contains(name)) {
        return name;
      }
    }
    return null;
  }
}

/// 编码器探测缓存：同一份二进制只跑一次 `-encoders`。
abstract final class MediaEncoderCache {
  static final Map<String, FfmpegEncoders> _byKey = <String, FfmpegEncoders>{};

  /// 缓存键带文件大小与修改时间，组件更新后自动失效。
  static String keyFor(String path) {
    try {
      final stat = File(path).statSync();
      return '$path|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    } on Object {
      return path;
    }
  }

  static FfmpegEncoders? get(String path) => _byKey[keyFor(path)];

  static void put(String path, FfmpegEncoders encoders) {
    _byKey[keyFor(path)] = encoders;
  }

  static void clear() => _byKey.clear();
}
