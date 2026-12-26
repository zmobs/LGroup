import 'package:lgroup_app_kit/services/components/media_process.dart';
import 'package:test/test.dart';

void main() {
  group('MediaTranscodeRequest', () {
    test('只重封装只拼 -c copy，不带任何编码参数', () {
      final request = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'copy': true,
        'crf': 18,
        'scale': '1280:-2',
      });
      final args = request.buildArguments();
      expect(args, containsAllInOrder(<String>['-i', '/tmp/in.mov']));
      expect(args, containsAllInOrder(<String>['-c', 'copy']));
      expect(args.last, '/tmp/out.mp4');
      expect(args, isNot(contains('-crf')));
      expect(args, isNot(contains('-vf')));
    });

    test('默认编码走 LGPL 软件编码器；libopenh264 不下 crf/preset', () {
      final request = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'videoCodec': 'h264',
        'audioCodec': 'aac',
        'crf': 23,
        'preset': 'veryfast',
        'scale': '1280:-2',
        'startSec': 5,
        'durationSec': 10,
      });
      final args = request.buildArguments();
      expect(args, containsAllInOrder(<String>['-ss', '5']));
      expect(args, containsAllInOrder(<String>['-t', '10']));
      expect(args, containsAllInOrder(<String>['-c:v', 'libopenh264']));
      expect(args, containsAllInOrder(<String>['-vf', 'scale=1280:-2']));
      expect(args, containsAllInOrder(<String>['-c:a', 'aac']));
      // libopenh264 不认识 -crf / -preset，不能盲传。
      expect(args, isNot(contains('-crf')));
      expect(args, isNot(contains('-preset')));
    });

    test('探测到硬件编码器时用它，且不传只在软件编码器上有效的参数', () {
      final request = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'videoCodec': 'h264',
        'crf': 20,
        'preset': 'medium',
      });
      final args = request.buildArguments(videoEncoder: 'h264_nvenc');
      expect(args, containsAllInOrder(<String>['-c:v', 'h264_nvenc']));
      expect(args, isNot(contains('-crf')));
      expect(args, isNot(contains('-preset')));
    });

    test('libkvazaar / libvpx-vp9 带上各自支持的质量参数', () {
      final hevc = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'videoCodec': 'hevc',
        'crf': 28,
        'preset': 'medium',
      }).buildArguments();
      expect(hevc, containsAllInOrder(<String>['-c:v', 'libkvazaar']));
      expect(hevc, containsAllInOrder(<String>['-crf', '28']));
      expect(hevc, containsAllInOrder(<String>['-preset', 'medium']));

      final vp9 = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.webm',
        'output': '/tmp/out.webm',
        'videoCodec': 'vp9',
        'crf': 32,
        'audioCodec': 'opus',
      }).buildArguments();
      expect(vp9, containsAllInOrder(<String>['-c:v', 'libvpx-vp9']));
      expect(vp9, containsAllInOrder(<String>['-b:v', '0']));
      expect(vp9, containsAllInOrder(<String>['-crf', '32']));
      expect(vp9, containsAllInOrder(<String>['-c:a', 'libopus']));
    });

    test('audio none 输出 -an，video none 输出 -vn', () {
      final request = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'videoCodec': 'none',
        'audioCodec': 'none',
      });
      final args = request.buildArguments();
      expect(args, contains('-vn'));
      expect(args, contains('-an'));
    });

    test('拒绝相对路径、同一输入输出、未知编码与越界 crf', () {
      expect(
        () => MediaTranscodeRequest.fromParams(<String, Object?>{
          'input': 'in.mov',
          'output': '/tmp/out.mp4',
        }),
        throwsA(
          isA<MediaArgumentException>().having(
            (e) => e.code,
            'code',
            'invalid_input',
          ),
        ),
      );
      expect(
        () => MediaTranscodeRequest.fromParams(<String, Object?>{
          'input': '/tmp/same.mp4',
          'output': '/tmp/same.mp4',
        }),
        throwsA(
          isA<MediaArgumentException>().having(
            (e) => e.code,
            'code',
            'invalid_output',
          ),
        ),
      );
      expect(
        () => MediaTranscodeRequest.fromParams(<String, Object?>{
          'input': '/tmp/in.mov',
          'output': '/tmp/out.mp4',
          'videoCodec': 'libx264',
        }),
        throwsA(
          isA<MediaArgumentException>().having(
            (e) => e.code,
            'code',
            'invalid_video_codec',
          ),
        ),
      );
      expect(
        () => MediaTranscodeRequest.fromParams(<String, Object?>{
          'input': '/tmp/in.mov',
          'output': '/tmp/out.mp4',
          'crf': 80,
        }),
        throwsA(
          isA<MediaArgumentException>().having(
            (e) => e.code,
            'code',
            'invalid_crf',
          ),
        ),
      );
      expect(
        () => MediaTranscodeRequest.fromParams(<String, Object?>{
          'input': '/tmp/in.mov',
          'output': '/tmp/out.mp4',
          'scale': '1280:720:bad',
        }),
        throwsA(
          isA<MediaArgumentException>().having(
            (e) => e.code,
            'code',
            'invalid_scale',
          ),
        ),
      );
    });

    test('不接受调用方自带命令行参数', () {
      final request = MediaTranscodeRequest.fromParams(<String, Object?>{
        'input': '/tmp/in.mov',
        'output': '/tmp/out.mp4',
        'args': <String>['-f', 'lavfi'],
      });
      final args = request.buildArguments();
      expect(args, isNot(contains('-f')));
      expect(args, isNot(contains('lavfi')));
    });
  });

  group('MediaProgress', () {
    test('解析 out_time_us / speed / progress，并按总时长算百分比', () {
      final progress = MediaProgress();
      expect(progress.applyLine('frame=120'), isFalse);
      expect(progress.applyLine('out_time_us=5000000'), isTrue);
      expect(progress.applyLine('speed=1.50x'), isTrue);
      expect(progress.applyLine('progress=continue'), isTrue);

      expect(progress.outTimeMs, 5000);
      expect(progress.speed, 1.5);
      expect(progress.done, isFalse);
      expect(progress.percentOf(20000), 25);

      expect(progress.applyLine('progress=end'), isTrue);
      expect(progress.done, isTrue);
    });

    test('总时长未知时百分比返回 -1，且不越界', () {
      final progress = MediaProgress();
      progress.applyLine('out_time_ms=9000000');
      expect(progress.percentOf(0), -1);
      expect(progress.percentOf(4000), 100);
    });
  });

  group('FfmpegEncoders', () {
    const sample = '''
Encoders:
 V..... = Video
 A..... = Audio
 ------
 V....D libx264              H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10 (codec h264)
 V....D libopenh264          OpenH264 H.264 / AVC / MPEG-4 AVC / MPEG-4 part 10 (codec h264)
 V....D h264_nvenc           NVIDIA NVENC H.264 encoder (codec h264)
 V....D libvpx-vp9           libvpx VP9 (codec vp9)
 A....D aac                  AAC (Advanced Audio Coding)
 A....D libopus              libopus Opus (codec opus)
''';

    test('解析 -encoders 输出，只取编码器名', () {
      final encoders = FfmpegEncoders.parse(sample);
      expect(encoders.has('libopenh264'), isTrue);
      expect(encoders.has('h264_nvenc'), isTrue);
      expect(encoders.has('aac'), isTrue);
      expect(encoders.has('Encoders:'), isFalse);
      expect(encoders.names, isNot(contains('Video')));
    });

    test('按链条顺序挑选：软件优先，缺失时退到硬件', () {
      final encoders = FfmpegEncoders.parse(sample);
      expect(
        encoders.pick(MediaTranscodeRequest.videoEncoderChains['h264']!),
        'libopenh264',
      );
      expect(
        encoders.pick(MediaTranscodeRequest.videoEncoderChains['vp9']!),
        'libvpx-vp9',
      );
      expect(
        encoders.pick(MediaTranscodeRequest.videoEncoderChains['av1']!),
        isNull,
      );
      expect(
        encoders.pick(MediaTranscodeRequest.audioEncoderChains['opus']!),
        'libopus',
      );
    });
  });
}
