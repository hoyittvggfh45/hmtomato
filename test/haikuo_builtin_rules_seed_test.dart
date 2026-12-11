// 内置规则包播种回归：assets/haikuo_builtin_rules.json 必须随包发布，
// 全新安装首次打开海阔页能播种出 145 条内置规则。
//
// 背景（12.83）：12.82 树里没有这个文件、pubspec 也没声明，构建产物
// （12.82 内置 APK 拆包 165 个 flutter_assets、无此文件）里也没有，
// ensureBuiltinRules 吞错回 0，全新安装播种 0 条。已装设备因标记版本
// 已是 16、旧播种数据还在库里，不受影响。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/hiker/haikuo_codec.dart';
import 'package:fqapp/hiker/haikuo_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('内置规则包 asset 随包发布且为 145 条（v16）', () async {
    final text =
        await rootBundle.loadString(HaikuoStore.builtinAssetPath);
    final programs = HaikuoCodec.parseText(text, origin: '内置规则');
    expect(programs.length, 145);
    expect(HaikuoStore.builtinBundleVersion, 16);
    for (final program in programs) {
      expect(program.name.isNotEmpty, isTrue);
    }
    expect(
      programs.map((p) => p.name).toSet().length,
      programs.length,
      reason: '内置规则名不得重复',
    );
  });

  test('全新安装播种：ensureBuiltinRules 返回新增条数 > 0', () async {
    final dir = await Directory.systemTemp.createTemp('hk_seed_');
    try {
      final store = HaikuoStore(rootOverride: dir);
      final seeded = await store.ensureBuiltinRules();
      expect(seeded, 145);
      final listed = await store.list();
      expect(listed.length, 145);
      // 二次调用不再重复播种。
      expect(await store.ensureBuiltinRules(), 0);
      expect((await store.list()).length, 145);
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('预置模块清单与文件随包发布（Jav精品 7MMTV 可加载）', () async {
    // 12.82 同款缺失：清单与模块文件都不在树与构建产物里，运行页读不到
    // 清单直接回空，Jav精品报「Apollo模块未加载」打不开。
    final manifestText = await rootBundle
        .loadString('assets/haikuo_modules_manifest.json');
    final manifest = jsonDecode(manifestText) as Map;
    final rules = manifest['rules'] as Map;
    expect(rules.length, 16);
    expect(rules['Jav精品'], ['Jav精品__𝟕𝐌𝐌𝐓𝐕.js']);
    final bytes = await rootBundle
        .load('assets/haikuo_modules/Jav精品__𝟕𝐌𝐌𝐓𝐕.js');
    expect(bytes.lengthInBytes, greaterThan(0));
    final apollo = await rootBundle
        .load('assets/haikuo_modules/Tnaflix__Apollo.js');
    expect(apollo.lengthInBytes, greaterThan(0));
  });
}
