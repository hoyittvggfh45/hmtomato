import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/poster_video_source_preferences.dart';

/// 1.2.0 清单第 2 项：海报视频来源开关（TMDB / B站）的持久化。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosterVideoSourcePreferences.instance.resetForTest();
  });

  test('默认 TMDB，未知值回落 TMDB', () {
    expect(decodePosterVideoSource(null), PosterVideoSource.tmdb);
    expect(decodePosterVideoSource(''), PosterVideoSource.tmdb);
    expect(decodePosterVideoSource('bilibili'), PosterVideoSource.bilibili);
    expect(decodePosterVideoSource('tmdb'), PosterVideoSource.tmdb);
    expect(decodePosterVideoSource('BILIBILI'), PosterVideoSource.tmdb);
  });

  test('切 B站后落盘，下次 load 读回 B站', () async {
    final prefs = PosterVideoSourcePreferences.instance;
    await prefs.setSource(PosterVideoSource.bilibili);
    expect(prefs.source.value, PosterVideoSource.bilibili);
    prefs.resetForTest();
    await prefs.load();
    expect(prefs.source.value, PosterVideoSource.bilibili);
    await prefs.setSource(PosterVideoSource.tmdb);
    prefs.resetForTest();
    await prefs.load();
    expect(prefs.source.value, PosterVideoSource.tmdb);
  });
}
