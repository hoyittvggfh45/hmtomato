import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/nonvideo_play.dart';

void main() {
  group('readingKindForCategoryItem', () {
    test('漫画分类条目进漫画', () {
      expect(
        readingKindForCategoryItem(categoryName: '漫画', title: '某作品'),
        'comic',
      );
      expect(
        readingKindForCategoryItem(categoryName: '成人漫画', title: 'x'),
        'comic',
      );
    });

    test('标题页数标记是图集（用户实证例）', () {
      expect(
        readingKindForCategoryItem(title: '[LINDA] 舞ing(125p)'),
        'comic',
      );
      expect(readingKindForCategoryItem(title: '写真集', remark: '共88张'), 'comic');
    });

    test('小说/听书分类', () {
      expect(readingKindForCategoryItem(categoryName: '小说'), 'novel');
      expect(readingKindForCategoryItem(categoryName: '有声小说'), 'novel');
      expect(readingKindForCategoryItem(categoryName: '听书'), 'audio');
    });

    test('视频分类不误判', () {
      expect(
        readingKindForCategoryItem(categoryName: '国产三级片', title: '艳战'),
        isNull,
      );
      expect(
        readingKindForCategoryItem(categoryName: 'AI漫剧', title: '漫剧第1集'),
        isNull,
      );
      expect(
        readingKindForCategoryItem(categoryName: '动漫', title: '某番剧'),
        isNull,
      );
    });
  });
}
