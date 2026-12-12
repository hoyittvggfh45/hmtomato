import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/hiker/haikuo_codec.dart';

void main() {
  test('吃瓜 18 条内置规则包可解析', () {
    final text = File('assets/haikuo_builtin_rules.json').readAsStringSync();
    final programs = HaikuoCodec.parseText(text, origin: '内置规则');
    expect(programs.length, 18);
    expect(
      programs.map((p) => p.name).toSet(),
      containsAll(['91吃瓜网', '51吃瓜', '每日大赛', '51黑料网']),
    );
  });
}
