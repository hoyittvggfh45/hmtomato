import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart' as fl;
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/book_detail.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/widgets/detail/detail_hero.dart';
import 'package:fqapp/widgets/home/home_design.dart';

// 2026-12-11 报障：详情页标题字太大（MIDA-888 长标题占十几行，头图和
// 简介都被挤下去）。详情标题从手机 19 / 桌面 22 缩到手机 16 / 桌面 20，
// 行高 1.3 -> 1.35；长标题仍完整换行、不截断。
const _longTitle =
    '新版破解 MIDA-888 真面目で無口な義妹のモジモジ誘惑パンチラに理性を奪われたボク…チラ見するたび恥ずかしそうにハミ尻プリプリして濡れ染みビッチョリ';

final _film = MediaItem(
  id: 'detail-title-size-film',
  title: _longTitle,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: 'film',
);

void main() {
  testWidgets('详情页标题手机端 16sp、行高 1.35、长标题完整换行', (tester) async {
    await _pumpHero(tester, desktop: false);
    final title = tester.widget<Text>(
      find.byKey(const Key('detail_book_title')),
    );
    expect(title.style?.fontSize, 16);
    expect(title.style?.height, 1.35);
    expect(title.maxLines, isNull);
    expect(title.data, _longTitle);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页标题桌面端 20sp', (tester) async {
    await _pumpHero(tester, desktop: true);
    final title = tester.widget<Text>(
      find.byKey(const Key('detail_book_title')),
    );
    expect(title.style?.fontSize, 20);
    expect(title.style?.height, 1.35);
    expect(title.maxLines, isNull);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _pumpHero(
  WidgetTester tester, {
  required bool desktop,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: const [
        fl.GlobalMaterialLocalizations.delegate,
        fl.GlobalWidgetsLocalizations.delegate,
        fl.GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        colorSchemeSeed: HomePalette.accent,
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DetailHero(
          item: _film,
          detail: BookDetail(title: _longTitle, author: const BookAuthor()),
          desktop: desktop,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
