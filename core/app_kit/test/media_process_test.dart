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

    test('默认编码走 LGPL 软件编码器，并带上 crf / preset / scale', () {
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
      expect(args, containsAllInOrder(<String>['-crf', '23']));
      expect(args, containsAllInOrder(<String>['-preset', 'veryfast']));
      expect(args, containsAllInOrder(<String>['-vf', 'scale=1280:-2']));
      expect(args, containsAllInOrder(<String>['-c:a', 'aac']));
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
}
