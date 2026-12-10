// 在线挂载字幕 → MPV／MDK 内核面的接线胶水（批8 G1/G2）。
//
// 背景：`mountedSubtitle`（在线下载／本地导入／缓存直挂）此前
// 只有 EXO 面（video_player_chrome 文本层）消费；MPV 页与
// MDK 页各走自有外挂路，从未监听它。本文件把「挂载 → 内核
// 可用形态」的转换抽成纯函数（可单测），两页只剩监听＋调用：
//
// - MPV：缓存文件／本地文件包成 `ExternalSubtitle(file://…)`，
//   走现有 `_selectExternalSubtitle`（MPV/libass 原生吃 ASS，
//   效果优于 EXO 文本渲染）；无文件凭据回 null，调用方回落
//   默认外挂轨。A-B1：media_kit 1.2.6 公共 API 没有 setProperty，
//   `sub-delay` 下发不了，`delayMs != 0` 时把时移烤进临时 SRT
//   再挂（`delayMs == 0` 仍挂原文件，ASS 样式不丢；烤失败回落
//   原文件，只丢偏移不丢字幕）。
// - MDK：`MountedSubtitle.cues` 直转 `SubCue` 列填 `_overlayCues`，
//   `delayMs` 折进起止时间；ASS 样式丢弃只取文本，与现有 MDK
//   叠加路口径一致（选单已有「切 EXO/MPV 看样式」提示）。
// - 演员库：`KernelPlayerPage` 按内核分流直建两页，无独立接线，
//   G1/G2 落在两页内即覆盖演员库面（G3，见单测源码契约）。
// - A-B1 变化分类：`classifyMountedSubtitleChange` 区分源变／
//   仅偏移变／无变化／清空，MPV 页仅偏移变时只重烤再选轨。

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'player_tracks.dart';
import 'subtitle_online.dart';
import 'subtitle_sub_convert.dart';

/// 挂载对应的字幕文件落盘路径（纯函数）：在线缓存
/// `<supportDir>/online_subtitles/<cacheFile>` 优先，本地导入
/// 走 `localPath`；两者皆空回 null。
String? mountedSubtitleFilePath(
  MountedSubtitle mounted,
  String supportDirPath,
) {
  if (mounted.cacheFile.isNotEmpty) {
    return '$supportDirPath/online_subtitles/${mounted.cacheFile}';
  }
  if (mounted.localPath.isNotEmpty) return mounted.localPath;
  return null;
}

/// 字幕文件名 → 外挂格式（小写扩展名，白名单内原样，其余空串）。
String subtitleFormatForFileName(String fileName) {
  final lower = fileName.toLowerCase();
  const known = {'srt', 'vtt', 'ass', 'ssa', 'ttml', 'xml'};
  final dot = lower.lastIndexOf('.');
  if (dot < 0 || dot == lower.length - 1) return '';
  final ext = lower.substring(dot + 1);
  return known.contains(ext) ? ext : '';
}

/// 挂载＋已解析的文件路径 → MPV 可直接挂的外挂字幕（纯函数，
/// 同步判文件存在）：挂载为空／关掉／无 cue／路径空／文件不
/// 在回 null，调用方回落默认外挂轨，不挡播放。
ExternalSubtitle? externalSubtitleForMountedFile(
  MountedSubtitle? mounted,
  String? filePath,
) {
  if (mounted == null ||
      !mounted.enabled ||
      mounted.cues.isEmpty ||
      filePath == null ||
      filePath.isEmpty) {
    return null;
  }
  final file = File(filePath);
  if (!file.existsSync()) return null;
  return ExternalSubtitle(
    url: Uri.file(filePath).toString(),
    name: mounted.name,
    format: subtitleFormatForFileName(filePath),
  );
}

/// 挂载源标识（A-B1 变化分类用）：源 id＋缓存文件／本地路径＋
/// 名字；偏移不进标识，源没换只改偏移时标识不变。
String mountedSourceKey(MountedSubtitle mounted) =>
    '${mounted.sourceId}|${mounted.cacheFile}|${mounted.localPath}|'
    '${mounted.name}';

/// 挂载变化分类（A-B1，纯函数）：MPV 页据此决定重挂还是只重烤。
enum MountedSubtitleChangeKind {
  /// 源换了（或首次挂上）：重走文件凭据解析＋默认轨占位。
  sourceChanged,

  /// 源没换、已挂上、只改了偏移：只重烤时移文件再选轨。
  delayOnly,

  /// 源与偏移都没变：不重复挂。
  unchanged,

  /// 挂载清空／关掉／无 cue：恢复默认轨。
  cleared,
}

MountedSubtitleChangeKind classifyMountedSubtitleChange({
  required String? lastSourceKey,
  required int lastDelayMs,
  required bool wasApplied,
  required MountedSubtitle? current,
}) {
  if (current == null ||
      !current.enabled ||
      current.cues.isEmpty) {
    return MountedSubtitleChangeKind.cleared;
  }
  if (!wasApplied || lastSourceKey != mountedSourceKey(current)) {
    return MountedSubtitleChangeKind.sourceChanged;
  }
  if (lastDelayMs != current.delayMs) {
    return MountedSubtitleChangeKind.delayOnly;
  }
  return MountedSubtitleChangeKind.unchanged;
}

/// 偏移烤 SRT（纯函数，A-B1）：`delayMs == 0` 回 null（调用方
/// 挂原文件）；否则按 delay 平移 cues 后写 SRT 文本。起被压到
/// 0、整条被压到过去的丢弃（与 MDK 叠加路同口径）；全丢光回
/// null（调用方挂原文件，只丢偏移不丢字幕）。
String? shiftedSubtitleSrt(MountedSubtitle mounted) {
  final delay = mounted.delayMs;
  if (delay == 0 || mounted.cues.isEmpty) return null;
  final shift = Duration(milliseconds: delay);
  final out = StringBuffer();
  var index = 0;
  for (final cue in mounted.cues) {
    final text = cue.text.trim();
    if (text.isEmpty) continue;
    final end = cue.end + shift;
    if (end <= Duration.zero) continue;
    final start = cue.start + shift;
    index++;
    out
      ..writeln(index)
      ..writeln('${_srtStamp(start < Duration.zero ? Duration.zero : start)}'
          ' --> ${_srtStamp(end)}')
      ..writeln(text)
      ..writeln();
  }
  return index == 0 ? null : out.toString();
}

String _srtStamp(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = d.inMilliseconds % 1000;
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)},'
      '${ms.toString().padLeft(3, '0')}';
}

/// 时移临时文件名（纯函数）：源标识 djb2 哈希＋偏移，同源同
/// 偏移复用同一文件，不同偏移各一份。
String shiftedSubtitleFileName(MountedSubtitle mounted) {
  var hash = 5381;
  final identity = mountedSourceKey(mounted);
  for (final unit in identity.codeUnits) {
    hash = ((hash << 5) + hash + unit) & 0xFFFFFFFF;
  }
  return 'shift_${hash.toRadixString(16)}_${mounted.delayMs}.srt';
}

/// MPV 页用：挂载 → `ExternalSubtitle(file://…)`；取应用支
/// 持目录失败／文件不存在回 null（调用方回落默认外挂轨）。
///
/// A-B1：`delayMs != 0` 时把时移烤进
/// `<临时目录>/online_subtitles_shifted/<shift_哈希_偏移.srt>`
/// 再挂（media_kit 1.2.6 公共 API 没有 setProperty，下发不了
/// `sub-delay`）；烤失败回落原文件。`[tempDirPath]` 与
/// `[supportDirPath]` 仅测试注入。
Future<ExternalSubtitle?> mpvExternalSubtitleForMounted(
  MountedSubtitle? mounted, {
  String? tempDirPath,
  String? supportDirPath,
}) async {
  try {
    if (mounted == null) return null;
    final supportPath = supportDirPath ??
        (await getApplicationSupportDirectory()).path;
    final original = externalSubtitleForMountedFile(
      mounted,
      mountedSubtitleFilePath(mounted, supportPath),
    );
    if (original == null) return null;
    if (mounted.delayMs == 0) return original;
    final srt = shiftedSubtitleSrt(mounted);
    if (srt == null) return original;
    try {
      final tempDir = tempDirPath != null
          ? Directory('$tempDirPath/online_subtitles_shifted')
          : Directory(
              '${(await getTemporaryDirectory()).path}/online_subtitles_shifted',
            );
      await tempDir.create(recursive: true);
      final file = File('${tempDir.path}/${shiftedSubtitleFileName(mounted)}');
      await file.writeAsString(srt);
      return ExternalSubtitle(
        url: Uri.file(file.path).toString(),
        name: mounted.name,
        format: 'srt',
      );
    } catch (_) {
      // 烤失败回落原文件：只丢偏移不丢字幕。
      return original;
    }
  } catch (_) {
    return null;
  }
}

/// 挂载 → MDK 叠加时间条（纯函数）：`delayMs` 折进起止时间
/// （正=字幕延后，与 `MountedSubtitle.textAt` 同号）；起被
/// 压到 0、整条被压到过去的丢弃；挂载为空／关掉／无 cue 回空。
List<SubCue> mountedSubtitleOverlayCues(MountedSubtitle? mounted) {
  if (mounted == null || !mounted.enabled || mounted.cues.isEmpty) {
    return const [];
  }
  final delay = Duration(milliseconds: mounted.delayMs);
  final out = <SubCue>[];
  for (final cue in mounted.cues) {
    final start = cue.start + delay;
    final end = cue.end + delay;
    if (cue.text.isEmpty || end <= Duration.zero) continue;
    out.add(
      SubCue(
        start: start < Duration.zero ? Duration.zero : start,
        end: end,
        text: cue.text,
      ),
    );
  }
  return out;
}
