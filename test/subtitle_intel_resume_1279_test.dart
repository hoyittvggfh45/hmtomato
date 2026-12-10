// Momomo79 批8 G1/G2/G3 单测：MPV 内核面接在线字幕、MDK 内核
// 面接在线字幕、演员库随 KernelPlayerPage 内核分流覆盖。
//
// 覆盖：缓存文件名拼法与挂载凭据字段、MPV file:// 外挂构造、
// MDK cue 直转（含 delay 折算）、源码契约（两页监听
// mountedSubtitle、KernelPlayerPage 直建两页无另立接线）。
// 不碰网络与播放器实例；文件存在判定用系统临时目录真文件。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/mdk_subtitle_overlay.dart';
import 'package:fqapp/services/mounted_subtitle_kernel.dart';
import 'package:fqapp/services/subtitle_online.dart';

const _cues = <SubtitleCue>[
  SubtitleCue(Duration(seconds: 1), Duration(seconds: 3), '第一句'),
  SubtitleCue(Duration(seconds: 5), Duration(seconds: 7), '第二句'),
];

String _readLib(String relative) =>
    File('lib/$relative').readAsStringSync();

void main() {
  group('挂载凭据（G1 前置）', () {
    test('cacheFileNameFor 与落缓存同拼法，非法字符转下划线', () {
      const sub = OnlineSubtitle(
        site: SubtitleSite.assrt,
        id: '715932',
        title: '流浪地球2',
      );
      expect(
        cacheFileNameFor(sub, '流浪地球2.chs.srt'),
        'assrt_715932_____2.chs.srt',
      );
      expect(
        cacheFileNameFor(sub, 'a.srt'),
        'assrt_715932_a.srt',
      );
    });

    test('MountedSubtitle 带 cacheFile/sourceId/localPath，copyWith 不丢', () {
      const mounted = MountedSubtitle(
        name: '在线字幕',
        cues: _cues,
        sourceId: 'online:assrt:715932',
        cacheFile: 'assrt_715932_a.srt',
      );
      expect(mounted.cacheFile, 'assrt_715932_a.srt');
      final changed = mounted.copyWith(delayMs: 500);
      expect(changed.cacheFile, 'assrt_715932_a.srt');
      expect(changed.sourceId, 'online:assrt:715932');
      expect(changed.delayMs, 500);
    });

    test('mountedSubtitleFilePath：缓存优先，本地导入走 localPath', () {
      const cached = MountedSubtitle(
        name: '在线',
        cues: _cues,
        cacheFile: 'cat_1_x.srt',
      );
      expect(
        mountedSubtitleFilePath(cached, '/support'),
        '/support/online_subtitles/cat_1_x.srt',
      );
      const local = MountedSubtitle(
        name: '本地',
        cues: _cues,
        localPath: '/sdcard/sub.srt',
      );
      expect(mountedSubtitleFilePath(local, '/support'), '/sdcard/sub.srt');
      const bare = MountedSubtitle(name: '裸', cues: _cues);
      expect(mountedSubtitleFilePath(bare, '/support'), isNull);
    });
  });

  group('MPV 面（G1）', () {
    test('subtitleFormatForFileName：ass/srt/vtt 认，白名单外空串', () {
      expect(subtitleFormatForFileName('a.ass'), 'ass');
      expect(subtitleFormatForFileName('a.SRT'), 'srt');
      expect(subtitleFormatForFileName('a.vtt'), 'vtt');
      expect(subtitleFormatForFileName('a.txt'), '');
      expect(subtitleFormatForFileName('noext'), '');
    });

    test('缓存 srt/ass 挂成 file:// 外挂，label 取挂载名', () {
      final dir = Directory.systemTemp.createTempSync('mpv_sub_');
      try {
        final srt = File('${dir.path}/x.srt')
          ..writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\n你好\n');
        final ass = File('${dir.path}/y.ass')
          ..writeAsStringSync('[Events]\nFormat: Start, End, Text\n');
        const mounted = MountedSubtitle(
          name: '流浪地球2 · 射手网',
          cues: _cues,
          cacheFile: 'assrt_715932_x.srt',
        );
        final fromSrt = externalSubtitleForMountedFile(mounted, srt.path);
        expect(fromSrt, isNotNull);
        expect(fromSrt!.url, Uri.file(srt.path).toString());
        expect(fromSrt.url, startsWith('file://'));
        expect(fromSrt.format, 'srt');
        expect(fromSrt.label, '流浪地球2 · 射手网');
        final fromAss = externalSubtitleForMountedFile(mounted, ass.path);
        expect(fromAss!.format, 'ass');
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('本地导入 localPath 同样挂成 file:// 外挂', () {
      final dir = Directory.systemTemp.createTempSync('mpv_local_');
      try {
        final file = File('${dir.path}/local.srt')
          ..writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\n你好\n');
        final mounted = MountedSubtitle(
          name: 'local.srt',
          cues: _cues,
          localPath: file.path,
        );
        final ext = externalSubtitleForMountedFile(
          mounted,
          mountedSubtitleFilePath(mounted, '/support'),
        );
        expect(ext, isNotNull);
        expect(ext!.url, Uri.file(file.path).toString());
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('无挂载／关掉／无 cue／文件不存在／无凭据回 null（回落默认轨）', () {
      const mounted = MountedSubtitle(name: '在线', cues: _cues);
      expect(externalSubtitleForMountedFile(null, '/x/a.srt'), isNull);
      expect(
        externalSubtitleForMountedFile(
          mounted.copyWith(enabled: false),
          '/x/a.srt',
        ),
        isNull,
      );
      expect(
        externalSubtitleForMountedFile(
          const MountedSubtitle(name: '空', cues: []),
          '/x/a.srt',
        ),
        isNull,
      );
      expect(
        externalSubtitleForMountedFile(mounted, '/x/not_exist.srt'),
        isNull,
      );
      expect(externalSubtitleForMountedFile(mounted, null), isNull);
    });
  });

  group('A-B1 偏移烤制与变化分类', () {
    const delayed = MountedSubtitle(
      name: '在线字幕',
      cues: _cues,
      delayMs: 500,
      sourceId: 'online:assrt:715932',
      cacheFile: 'assrt_715932_a.srt',
    );

    test('shiftedSubtitleSrt：delay 0 回 null；+500ms 平移时间戳', () {
      expect(shiftedSubtitleSrt(delayed.copyWith(delayMs: 0)), isNull);
      final srt = shiftedSubtitleSrt(delayed)!;
      expect(srt, contains('00:00:01,500 --> 00:00:03,500'));
      expect(srt, contains('00:00:05,500 --> 00:00:07,500'));
      expect(srt, contains('第一句'));
      expect(srt, contains('第二句'));
    });

    test('shiftedSubtitleSrt：负偏移压到 0 的起 clamp，全过去的丢弃', () {
      const negative = MountedSubtitle(
        name: '在线',
        cues: <SubtitleCue>[
          SubtitleCue(Duration(seconds: 1), Duration(seconds: 3), '留'),
          SubtitleCue(Duration(seconds: 1), Duration(seconds: 2), '丢'),
        ],
        delayMs: -2500,
      );
      final srt = shiftedSubtitleSrt(negative)!;
      expect(srt, contains('00:00:00,000 --> 00:00:00,500'));
      expect(srt, contains('留'));
      expect(srt, isNot(contains('丢')));
      const allGone = MountedSubtitle(
        name: '在线',
        cues: _cues,
        delayMs: -100000,
      );
      expect(shiftedSubtitleSrt(allGone), isNull);
    });

    test('shiftedSubtitleFileName：同源同偏移稳定，不同偏移不同名', () {
      expect(
        shiftedSubtitleFileName(delayed),
        shiftedSubtitleFileName(delayed.copyWith(delayMs: 500)),
      );
      expect(
        shiftedSubtitleFileName(delayed),
        isNot(shiftedSubtitleFileName(delayed.copyWith(delayMs: 600))),
      );
      const otherSource = MountedSubtitle(
        name: '在线字幕',
        cues: _cues,
        delayMs: 500,
        sourceId: 'online:assrt:715932',
        cacheFile: 'other.srt',
      );
      expect(
        shiftedSubtitleFileName(delayed),
        isNot(shiftedSubtitleFileName(otherSource)),
      );
    });

    test('classifyMountedSubtitleChange：源变／仅偏移变／无变化／清空', () {
      const current = delayed;
      // 未应用过 → 源变。
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: null,
          lastDelayMs: 0,
          wasApplied: false,
          current: current,
        ),
        MountedSubtitleChangeKind.sourceChanged,
      );
      // 已应用同源同偏移 → 无变化。
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: mountedSourceKey(current),
          lastDelayMs: 500,
          wasApplied: true,
          current: current,
        ),
        MountedSubtitleChangeKind.unchanged,
      );
      // 已应用同源、只改偏移 → 仅偏移变。
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: mountedSourceKey(current),
          lastDelayMs: 500,
          wasApplied: true,
          current: current.copyWith(delayMs: 800),
        ),
        MountedSubtitleChangeKind.delayOnly,
      );
      // 已应用但源换了 → 源变。
      const otherSource = MountedSubtitle(
        name: '在线字幕',
        cues: _cues,
        delayMs: 500,
        sourceId: 'online:assrt:715932',
        cacheFile: 'other.srt',
      );
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: mountedSourceKey(current),
          lastDelayMs: 500,
          wasApplied: true,
          current: otherSource,
        ),
        MountedSubtitleChangeKind.sourceChanged,
      );
      // 清空／关掉／无 cue → 清空。
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: mountedSourceKey(current),
          lastDelayMs: 500,
          wasApplied: true,
          current: null,
        ),
        MountedSubtitleChangeKind.cleared,
      );
      expect(
        classifyMountedSubtitleChange(
          lastSourceKey: mountedSourceKey(current),
          lastDelayMs: 500,
          wasApplied: true,
          current: current.copyWith(enabled: false),
        ),
        MountedSubtitleChangeKind.cleared,
      );
    });

    test('mpvExternalSubtitleForMounted：delay 0 挂原文件，delay!=0 烤时移 SRT', () async {
      final support = Directory.systemTemp.createTempSync('mpv_sup_');
      final temp = Directory.systemTemp.createTempSync('mpv_tmp_');
      try {
        final cacheDir = Directory('${support.path}/online_subtitles')
          ..createSync();
        File('${cacheDir.path}/assrt_715932_a.srt').writeAsStringSync(
          '1\n00:00:01,000 --> 00:00:03,000\n你好\n',
        );
        final plain = await mpvExternalSubtitleForMounted(
          delayed.copyWith(delayMs: 0),
          supportDirPath: support.path,
          tempDirPath: temp.path,
        );
        expect(plain, isNotNull);
        expect(plain!.format, 'srt');
        expect(
          plain.url,
          Uri.file('${cacheDir.path}/assrt_715932_a.srt').toString(),
        );
        final baked = await mpvExternalSubtitleForMounted(
          delayed,
          supportDirPath: support.path,
          tempDirPath: temp.path,
        );
        expect(baked, isNotNull);
        expect(baked!.format, 'srt');
        expect(baked.url, contains('online_subtitles_shifted'));
        expect(baked.url, endsWith('_500.srt'));
        final bakedFile = File(Uri.parse(baked.url).toFilePath());
        expect(bakedFile.existsSync(), isTrue);
        final content = bakedFile.readAsStringSync();
        expect(content, contains('00:00:01,500 --> 00:00:03,500'));
        // 同源同偏移复用同一文件。
        final bakedAgain = await mpvExternalSubtitleForMounted(
          delayed,
          supportDirPath: support.path,
          tempDirPath: temp.path,
        );
        expect(bakedAgain!.url, baked.url);
      } finally {
        support.deleteSync(recursive: true);
        temp.deleteSync(recursive: true);
      }
    });

    test('mpvExternalSubtitleForMounted：全压过去的偏移回落原文件', () async {
      final support = Directory.systemTemp.createTempSync('mpv_sup2_');
      final temp = Directory.systemTemp.createTempSync('mpv_tmp2_');
      try {
        final cacheDir = Directory('${support.path}/online_subtitles')
          ..createSync();
        File('${cacheDir.path}/assrt_715932_a.srt').writeAsStringSync(
          '1\n00:00:01,000 --> 00:00:03,000\n你好\n',
        );
        final ext = await mpvExternalSubtitleForMounted(
          delayed.copyWith(delayMs: -100000),
          supportDirPath: support.path,
          tempDirPath: temp.path,
        );
        expect(ext, isNotNull);
        expect(
          ext!.url,
          Uri.file('${cacheDir.path}/assrt_715932_a.srt').toString(),
        );
      } finally {
        support.deleteSync(recursive: true);
        temp.deleteSync(recursive: true);
      }
    });
  });

  group('MDK 面（G2）', () {
    test('cue 直转：文本/起止原样，delay 正向后移', () {
      const mounted = MountedSubtitle(
        name: '在线',
        cues: _cues,
        delayMs: 1500,
      );
      final cues = mountedSubtitleOverlayCues(mounted);
      expect(cues, hasLength(2));
      expect(cues[0].start, const Duration(milliseconds: 2500));
      expect(cues[0].end, const Duration(milliseconds: 4500));
      expect(cues[0].text, '第一句');
      expect(cues[1].start, const Duration(milliseconds: 6500));
    });

    test('delay 负向：跨 0 的起压到 0，整条过去的丢弃', () {
      const mounted = MountedSubtitle(
        name: '在线',
        cues: _cues,
        delayMs: -2500,
      );
      final cues = mountedSubtitleOverlayCues(mounted);
      // 第一条 1–3s 移后 −1.5–0.5s：未整条过去，起压到 0 保留；
      // 第二条 5–7s 移后 2.5–4.5s。
      expect(cues, hasLength(2));
      expect(cues[0].start, Duration.zero);
      expect(cues[0].end, const Duration(milliseconds: 500));
      expect(cues[0].text, '第一句');
      expect(cues[1].start, const Duration(milliseconds: 2500));
      expect(cues[1].end, const Duration(milliseconds: 4500));
      expect(cues[1].text, '第二句');
      // 整条被压到过去的才丢弃：delay −8s 时两条 end 皆 ≤0。
      const past = MountedSubtitle(
        name: '在线',
        cues: _cues,
        delayMs: -8000,
      );
      expect(mountedSubtitleOverlayCues(past), isEmpty);
    });

    test('无挂载／关掉／无 cue 回空（页内清叠加）', () {
      expect(mountedSubtitleOverlayCues(null), isEmpty);
      expect(
        mountedSubtitleOverlayCues(
          const MountedSubtitle(name: '关', cues: _cues, enabled: false),
        ),
        isEmpty,
      );
      expect(
        mountedSubtitleOverlayCues(
          const MountedSubtitle(name: '空', cues: []),
        ),
        isEmpty,
      );
    });

    test('转出的 cue 能被现有 subtitleCueAt 按位命中', () {
      const mounted = MountedSubtitle(
        name: '在线',
        cues: _cues,
        delayMs: 1000,
      );
      final cues = mountedSubtitleOverlayCues(mounted);
      // 折算后第一句 2s–4s：2.5s 命中，1.5s 未到。
      expect(
        subtitleCueAt(cues, const Duration(milliseconds: 2500))?.text,
        '第一句',
      );
      expect(
        subtitleCueAt(cues, const Duration(milliseconds: 1500)),
        isNull,
      );
    });
  });

  group('源码契约', () {
    test('MPV 页监听 mountedSubtitle，走缓存文件外挂，卸载恢复默认', () {
      final src = _readLib('pages/mpv_player_page.dart');
      expect(src, contains('mountedSubtitle.addListener('));
      expect(src, contains('mountedSubtitle.removeListener('));
      expect(src, contains('mpvExternalSubtitleForMounted'));
      expect(src, contains('_restoreDefaultSubtitle'));
      expect(src, contains('_onlineSubApplied'));
    });

    test('A-B1：MPV 页区分仅偏移变与源变，偏移烤进临时文件', () {
      final src = _readLib('pages/mpv_player_page.dart');
      expect(src, contains('classifyMountedSubtitleChange'));
      expect(src, contains('MountedSubtitleChangeKind.delayOnly'));
      expect(src, contains('_lastMountedSourceKey'));
      expect(src, contains('_lastAppliedDelayMs'));
      final kernel = _readLib('services/mounted_subtitle_kernel.dart');
      expect(kernel, contains('shiftedSubtitleSrt'));
      expect(kernel, contains('online_subtitles_shifted'));
    });

    test('A-B2：MPV/MDK 页进集恢复字幕快照，门面透传站点 key', () {
      final mpv = _readLib('pages/mpv_player_page.dart');
      expect(mpv, contains('_restoreSubtitleSnapshot'));
      expect(mpv, contains('SubtitleSiteMemory.restoreForSite'));
      expect(mpv, contains('AutoSubtitle.autoMountForTitle'));
      expect(mpv, contains('sourceScopeId'));
      final mdk = _readLib('pages/mdk_player_page.dart');
      expect(mdk, contains('_restoreSubtitleSnapshot'));
      expect(mdk, contains('SubtitleSiteMemory.restoreForSite'));
      expect(mdk, contains('AutoSubtitle.autoMountForTitle'));
      expect(mdk, contains('sourceScopeId'));
      final kernel = _readLib('pages/kernel_player_page.dart');
      expect(kernel, contains('sourceScopeId: sourceScopeId'));
    });

    test('MDK 页监听 mountedSubtitle，直转 cue 填叠加，卸载清叠加', () {
      final src = _readLib('pages/mdk_player_page.dart');
      expect(src, contains('mountedSubtitle.addListener('));
      expect(src, contains('mountedSubtitle.removeListener('));
      expect(src, contains('mountedSubtitleOverlayCues'));
      expect(src, contains('_applyMountedSubtitleToOverlay'));
      expect(src, contains('_onlineSubApplied'));
    });

    test('G3：KernelPlayerPage 按内核直建两页，不另立字幕接线', () {
      final src = _readLib('pages/kernel_player_page.dart');
      expect(src, contains('MpvPlayerPage('));
      expect(src, contains('MdkPlayerPage('));
      expect(src, isNot(contains('mountedSubtitle')));
    });

    test('G3：演员库播放经 KernelPlayerPage 分流', () {
      final src = _readLib('actress/actress_adapter_player.dart');
      expect(src, contains('KernelPlayerPage('));
    });
  });
}
