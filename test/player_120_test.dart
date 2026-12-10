import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/player_120.dart';
import 'package:fqapp/services/player_extras.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlayerMenuPreferences.resetForTest();
    EpisodeFixedRateStore.resetForTest();
  });

  group('4. 倍速比例尺补 2.5x', () {
    test('档位表含 1.5x 与 2.5x，归一化贴到最近档', () {
      expect(PlayerPreferences.playbackRates, contains(1.5));
      expect(PlayerPreferences.playbackRates, contains(2.5));
      expect(normalizePlaybackRate(2.5), 2.5);
      expect(normalizePlaybackRate(2.4), 2.5);
      expect(normalizePlaybackRate(2.6), 2.5);
      expect(normalizePlaybackRate(2.9), 3);
      expect(normalizePlaybackRate(0), 1);
    });
  });

  group('4. 长按倍速上下滑调档', () {
    test('上滑加档、下滑减档，到顶/到底停住不循环', () {
      expect(stepLongPressBoostRateUp(2.0), 2.5);
      expect(stepLongPressBoostRateUp(3.0), 3.0);
      // 2.4 不在表里：按最接近档 2.5 起步，再上一档是 3.0。
      expect(stepLongPressBoostRateUp(2.4), 3.0);
      expect(stepLongPressBoostRateDown(2.5), 2.0);
      expect(stepLongPressBoostRateDown(1.5), 1.5);
      expect(stepLongPressBoostRateDown(1.6), 1.5);
    });

    test('不足一步不跳档，累计满 48px 才进档', () {
      final controller = LongPressBoostController(
        baseRate: 1.0,
        initialRate: 2.0,
      );
      expect(controller.applyVerticalDrag(-20), isFalse);
      expect(controller.currentRate, 2.0);
      expect(controller.applyVerticalDrag(-28), isTrue);
      expect(controller.currentRate, 2.5);
      expect(controller.applyVerticalDrag(96), isTrue);
      expect(controller.currentRate, 1.5);
      expect(controller.applyVerticalDrag(48), isFalse);
      expect(controller.currentRate, 1.5);
    });

    test('未锁定松手恢复原速', () {
      final controller = LongPressBoostController(
        baseRate: 1.0,
        initialRate: 3.0,
      );
      expect(controller.release(), 1.0);
      expect(controller.locked, isFalse);
    });
  });

  group('4. 长按右滑固定倍速', () {
    test('右滑满 64px 锁定，松手不恢复；不足不锁定', () {
      final controller = LongPressBoostController(
        baseRate: 1.0,
        initialRate: 2.0,
      );
      expect(controller.applyHorizontalDrag(30), isFalse);
      expect(controller.locked, isFalse);
      expect(controller.applyHorizontalDrag(34), isTrue);
      expect(controller.locked, isTrue);
      expect(controller.release(), isNull);
      // 锁定后上下滑不再调档。
      expect(controller.applyVerticalDrag(-48), isFalse);
      expect(controller.currentRate, 2.0);
    });
  });

  group('4. 本剧集固定倍速', () {
    test('键由剧名+集名组成，两者都空不用', () {
      expect(
        EpisodeFixedRateStore.keyFor(title: '剧A', episodeTitle: '第1集'),
        '剧A|第1集',
      );
      expect(EpisodeFixedRateStore.keyFor(title: '', episodeTitle: ''), '');
    });

    test('固定后读回、清除后无；2.4 归一化到 2.5', () async {
      const key = '剧A|第1集';
      expect(EpisodeFixedRateStore.pinnedRateFor(key), isNull);
      await EpisodeFixedRateStore.pin(key, 2.4);
      expect(EpisodeFixedRateStore.pinnedRateFor(key), 2.5);
      expect(EpisodeFixedRateStore.isPinned(key), isTrue);
      await EpisodeFixedRateStore.clear(key);
      expect(EpisodeFixedRateStore.pinnedRateFor(key), isNull);
      // 空键不固定、不报错。
      await EpisodeFixedRateStore.pin('', 2.0);
      expect(EpisodeFixedRateStore.pinnedRateFor(''), isNull);
    });

    test('固定档落盘后重载能读回', () async {
      const key = '剧A|第2集';
      await EpisodeFixedRateStore.pin(key, 2.0);
      EpisodeFixedRateStore.resetForTest();
      await EpisodeFixedRateStore.load();
      expect(EpisodeFixedRateStore.pinnedRateFor(key), 2.0);
    });
  });

  group('5. 进度条预览图只显已缓冲', () {
    final preview = KeyframePreview([
      const KeyframeTick(
        position: Duration(seconds: 60),
        imageUrl: 'https://example.invalid/t60.jpg',
      ),
    ]);

    test('目标在缓冲末端内才有图', () {
      expect(
        SeekPreviewGate.thumbnailAvailable(
          target: const Duration(seconds: 60),
          bufferedEnd: const Duration(seconds: 120),
          encrypted: false,
          privateKernel: false,
        ),
        isTrue,
      );
      expect(
        SeekPreviewGate.resolveTick(
          preview: preview,
          target: const Duration(seconds: 60),
          bufferedEnd: const Duration(seconds: 120),
          encrypted: false,
          privateKernel: false,
        )?.imageUrl,
        'https://example.invalid/t60.jpg',
      );
    });

    test('目标超出缓冲、未上报缓冲、加密分片、私有内核一律无图不报错', () {
      for (final args in [
        (
          target: const Duration(seconds: 200),
          bufferedEnd: const Duration(seconds: 120),
          encrypted: false,
          privateKernel: false,
        ),
        (
          target: const Duration(seconds: 60),
          bufferedEnd: null,
          encrypted: false,
          privateKernel: false,
        ),
        (
          target: const Duration(seconds: 60),
          bufferedEnd: const Duration(seconds: 120),
          encrypted: true,
          privateKernel: false,
        ),
        (
          target: const Duration(seconds: 60),
          bufferedEnd: const Duration(seconds: 120),
          encrypted: false,
          privateKernel: true,
        ),
      ]) {
        expect(
          SeekPreviewGate.thumbnailAvailable(
            target: args.target,
            bufferedEnd: args.bufferedEnd,
            encrypted: args.encrypted,
            privateKernel: args.privateKernel,
          ),
          isFalse,
        );
        expect(
          SeekPreviewGate.resolveTick(
            preview: preview,
            target: args.target,
            bufferedEnd: args.bufferedEnd,
            encrypted: args.encrypted,
            privateKernel: args.privateKernel,
          ),
          isNull,
        );
      }
    });
  });

  group('6. 屏显图标大小', () {
    test('默认 22，范围 16..32，越界归一化', () {
      expect(OsdIconSize.defaultSize, 22);
      expect(OsdIconSize.normalize(100), 32);
      expect(OsdIconSize.normalize(1), 16);
      expect(OsdIconSize.normalize(24), 24);
      const osd = PlayerOsdSettings();
      expect(osd.iconSize, 22);
      expect(osd.copyWith(iconSize: 100).iconSize, 32);
      expect(osd.copyWith(iconSize: 1).iconSize, 16);
      expect(osd.copyWith(iconSize: 28), isNot(osd));
    });

    test('图标大小落盘后能读回', () async {
      await PlayerMenuPreferences.setOsd(
        const PlayerOsdSettings().copyWith(iconSize: 28),
      );
      PlayerMenuPreferences.resetForTest();
      await PlayerMenuPreferences.loadAll();
      expect(PlayerMenuPreferences.osd.value.iconSize, 28);
    });
  });
}
