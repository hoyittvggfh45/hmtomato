import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 详情页「海报视频来源」：资源预览（海报 / 简介 / 预告）取哪家数据。
///
/// - [tmdb]：TMDB 刮削（默认，沿用现有补全链）；
/// - [bilibili]：B站搜索数据（封面、简介、BV 预告页）。
///
/// 只决定预览数据的来源，不动播放线路与 TMDB key 配置本身；成人与
/// 番号内容两路都不查（调用方在查之前先排除，见
/// `TmdbDetailFillService.load` 与 `BilibiliPreviewService.search` 的
/// 调用点）。入口在「设置 → 账号 → TMDB → 海报视频来源」。
enum PosterVideoSource { tmdb, bilibili }

PosterVideoSource decodePosterVideoSource(String? raw) {
  if (raw == PosterVideoSource.bilibili.name) return PosterVideoSource.bilibili;
  return PosterVideoSource.tmdb;
}

class PosterVideoSourcePreferences {
  PosterVideoSourcePreferences._();

  static final PosterVideoSourcePreferences instance =
      PosterVideoSourcePreferences._();

  static const String key = 'poster_video_source';

  static const PosterVideoSource defaultValue = PosterVideoSource.tmdb;

  final ValueNotifier<PosterVideoSource> source =
      ValueNotifier<PosterVideoSource>(defaultValue);

  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      source.value = decodePosterVideoSource(sp.getString(key));
    } catch (_) {
      // 偏好读不出来就用默认值，不让详情页因此报错。
    }
  }

  /// 只为测试存在：`_loaded` 是进程级一次性守卫。
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    source.value = defaultValue;
  }

  Future<void> setSource(PosterVideoSource value) async {
    source.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(key, value.name);
    } catch (_) {
      // 本次会话内仍然生效，只是没落盘。
    }
  }
}
