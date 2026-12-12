import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_pan115_offline_page.dart';
import 'package:fqapp/cloud_drive/cloud_provider_telegram.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart';
import 'package:fqapp/cloud_drive/telegram_mtproto.dart';
import 'package:fqapp/services/site_category.dart';
import 'package:fqapp/services/site_recycle_bin.dart';
import 'package:fqapp/widgets/film_strip/film_strip_preview.dart';
import 'package:fqapp/widgets/home/home_moyi_carousel.dart';
import 'package:fqapp/widgets/series_detail/moyi_detail_theme.dart';

/// 12.95 批：TG 网盘协议/provider、站点成人分区/整理/回收站、
/// 海报背景完整显示。MTProto 真连沙箱禁直连 TCP 未验，
/// 这里只验协议层与纯逻辑。

void main() {
  group('TG MTProto 协议层', () {
    test('TL 编解码往返（int/long/string/bytes/bool/vector）', () {
      final writer = TlWriter()
        ..int32(-42)
        ..int64(1234567890123)
        ..string('你好 TG')
        ..bytes(Uint8List.fromList([1, 2, 3, 4, 5]))
        ..boolean(true)
        ..vectorHeader(2)
        ..int32(7)
        ..int32(8);
      final reader = TlReader(writer.build());
      expect(reader.int32(), -42);
      expect(reader.int64(), 1234567890123);
      expect(reader.string(), '你好 TG');
      expect(reader.bytes(), [1, 2, 3, 4, 5]);
      expect(reader.boolean(), isTrue);
      expect(reader.uint32(), 0x1cb5c415);
      expect(reader.int32(), 2);
      expect(reader.int32(), 7);
      expect(reader.int32(), 8);
    });

    test('schema 解析 message/document 样本', () {
      // 手工拼一条 message（layer 167 字段序）带 document 媒体。
      final doc = TlWriter()
        ..uint32(0x8fd4c4d8) // document
        ..int32(3) // flags: thumbs + video_thumbs
        ..int64(111) // id
        ..int64(222) // access_hash
        ..bytes(Uint8List.fromList([9, 9])) // file_reference
        ..int32(1700000000) // date
        ..string('video/mp4')
        ..int64(1024 * 1024) // size
        ..vectorHeader(0) // thumbs
        ..vectorHeader(0) // video_thumbs
        ..int32(2) // dc_id
        ..vectorHeader(2)
        ..uint32(0x15590068) // documentAttributeFilename
        ..string('测试影片.mp4')
        ..uint32(0xd38ff1c2) // documentAttributeVideo
        ..int32(0) // flags
        ..double64(95.5) // duration
        ..int32(1920)
        ..int32(1080);
      final media = TlWriter()
        ..uint32(0x4cf4d72d) // messageMediaDocument
        ..int32(1) // flags: document
        ..raw(doc.build());
      final message = TlWriter()
        ..uint32(0x38116ee0) // message
        ..int32(0x200) // flags: media
        ..int32(55) // id
        ..uint32(0x59511722) // peerUser
        ..int64(777)
        ..int32(1700000100) // date
        ..string('说明文字')
        ..raw(media.build());
      final parsed = telegramParseObject(TlReader(message.build()));
      expect(parsed.intOf('id'), 55);
      final file = telegramFileFromMessage(
        parsed,
        peerKind: 'self',
        peerId: 777,
        peerAccessHash: 0,
      );
      expect(file, isNotNull);
      expect(file!.name, '测试影片.mp4');
      expect(file.kind, CloudFileKind.video);
      expect(file.sizeBytes, 1024 * 1024);
      expect(file.durationSeconds, 96);
      expect(file.extra['tg_doc_id'], '111');
      expect(file.extra['tg_dc_id'], '2');
    });

    test('AES-IGE 往返', () {
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final iv = Uint8List.fromList(List.generate(32, (i) => 255 - i));
      final plain = Uint8List.fromList(List.generate(64, (i) => i * 3 % 256));
      final cipher = telegramAesIge(plain, key, iv, encrypt: true);
      expect(cipher, isNot(plain));
      final back = telegramAesIge(cipher, key, iv, encrypt: false);
      expect(back, plain);
    });

    test('msg_key 与 AES key/iv 派生确定性', () {
      final authKey = Uint8List.fromList(List.generate(256, (i) => i));
      final plain = Uint8List.fromList(utf8.encode('hello mtproto'));
      final msgKey = telegramMsgKey(authKey, plain, 0);
      expect(msgKey.length, 16);
      expect(telegramMsgKey(authKey, plain, 0), msgKey);
      expect(telegramMsgKey(authKey, plain, 8), isNot(msgKey));
      final derived = telegramAesKeyIv(authKey, msgKey, 0);
      expect(derived.key.length, 32);
      expect(derived.iv.length, 32);
    });

    test('服务器 RSA 公钥指纹核对', () {
      // TL(n)+TL(e) 的 SHA1 尾 8 字节小端 == 公布指纹，
      // 在 mtproto 文件里以常量形式给出，这里核对模数长度。
      final modulus = BigInt.parse(telegramServerRsaModulusHex, radix: 16);
      expect(modulus.bitLength, greaterThan(2040));
      expect(telegramServerRsaFingerprint, 0xc3b42b026ce86b21);
    });

    test('pq 分解', () {
      final p = 1000003;
      final q = 1000033;
      final result = telegramFactorizePq(BigInt.from(p * q));
      expect(result.$1, BigInt.from(p));
      expect(result.$2, BigInt.from(q));
    });

    test('SRP proof 结构（A/M1 长度与确定性结构）', () {
      // 用小素数构造自洽样本：只验输出结构不断言真服务器向量。
      final proof = telegramSrpProof(
        password: 'test-password',
        salt1: Uint8List.fromList([1, 2, 3, 4]),
        salt2: Uint8List.fromList([5, 6, 7, 8]),
        g: 3,
        pBytes: Uint8List.fromList([
          0xff,
          ...List.generate(254, (i) => (i * 37 + 11) % 256),
          0xff,
        ]),
        srpB: Uint8List.fromList(List.filled(256, 7)),
        random: Random(42),
      );
      expect(proof.a.length, 256);
      expect(proof.m1.length, 32);
    });

    test('Range 解析', () {
      expect(telegramParseRange('bytes=0-99', 1000), (0, 99));
      expect(telegramParseRange('bytes=500-', 1000), (500, 999));
      expect(telegramParseRange('bytes=-100', 1000), (900, 999));
      expect(telegramParseRange('bytes=2000-', 1000), isNull);
      expect(telegramParseRange(null, 1000), isNull);
      expect(telegramParseRange('bytes=0-9999', 1000), (0, 999));
    });

    test('provider 注册与显示名，离线档位含 TG', () {
      final providers = createCloudDriveProviders();
      expect(providers.any((p) => p.id == 'telegram'), isTrue);
      expect(cloudDriveDisplayNames['telegram'], 'TG网盘');
      expect(PanOfflineTarget.values, contains(PanOfflineTarget.telegram));
      expect(telegramRiskNote, contains('封号'));
      expect(telegramRiskNote, contains('my.telegram.org'));
    });

    test('文件夹 id 编解码', () {
      final id = telegramFolderId('channel', 123, 456);
      final parsed = telegramParseFolderId(id);
      expect(parsed?.kind, 'channel');
      expect(parsed?.id, 123);
      expect(parsed?.accessHash, 456);
      expect(telegramParseFolderId('junk'), isNull);
    });
  });

  group('站点成人分区', () {
    test('自动判定：🔞/关键词/成人组判成人，其余普通', () {
      expect(siteGridAutoAdult(name: '🔞91三级', groupIsAdult: false), isTrue);
      expect(siteGridAutoAdult(name: '黄色仓库', groupIsAdult: false), isTrue);
      expect(siteGridAutoAdult(name: '普通站', groupIsAdult: true), isTrue);
      expect(siteGridAutoAdult(name: '红果短剧', groupIsAdult: false), isFalse);
      expect(siteGridAutoAdult(name: '黄果短剧', groupIsAdult: false), isFalse);
    });

    test('手动改区优先，一键整理不覆盖手动与顺序', () {
      final layout = SiteGridLayout(
        adultOverrides: {'a': true},
        manualIds: {'a'},
        order: ['c', 'b', 'a'],
      );
      final result = siteGridOrganize(
        layout: layout,
        entries: [
          (id: 'a', name: '普通影视站', groupIsAdult: false),
          (id: 'b', name: '🔞成人站', groupIsAdult: false),
          (id: 'c', name: '🔞成人站', groupIsAdult: false),
          (id: 'd', name: '红果短剧', groupIsAdult: false),
        ],
        isDead: (id) => id == 'd',
      );
      // a 手动在成人区，整理不挪回。
      expect(
        layout.isAdult(id: 'a', name: '普通影视站', groupIsAdult: false),
        isTrue,
      );
      expect(result.adultCount, 3);
      expect(result.normalCount, 1);
      expect(result.deadCount, 1);
      // 同名重复：按拖动顺序 c 在前保 c，b 隐藏。
      expect(layout.hiddenDuplicates, contains('b'));
      expect(result.duplicateNames, ['🔞成人站']);
      // 顺序未被整理改动。
      expect(layout.order, ['c', 'b', 'a']);
    });

    test('拖动顺序合并回全局表', () {
      final layout = SiteGridLayout(order: ['a', 'x', 'b', 'y', 'c']);
      layout.applyZoneOrder(['c', 'a', 'b']);
      expect(layout.order, ['c', 'x', 'a', 'y', 'b']);
      final sorted = layout.sorted(['a', 'b', 'c'], (id) => id);
      expect(sorted, ['c', 'a', 'b']);
    });

    test('布局 JSON 往返', () {
      final layout = SiteGridLayout(
        adultOverrides: {'a': true, 'b': false},
        manualIds: {'a'},
        order: ['b', 'a'],
        hiddenDuplicates: {'z'},
      );
      final back = SiteGridLayout.fromJson(
        jsonDecode(jsonEncode(layout.toJson())) as Map<String, dynamic>,
      );
      expect(back.adultOverrides, layout.adultOverrides);
      expect(back.manualIds, layout.manualIds);
      expect(back.order, layout.order);
      expect(back.hiddenDuplicates, layout.hiddenDuplicates);
    });
  });

  group('回收站', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      SiteRecycleBin.instance.entries.value = const [];
    });

    test('移入/恢复/清空记录', () async {
      final bin = SiteRecycleBin.instance;
      await bin.add(
        const SiteRecycleEntry(
          id: 's1',
          name: '死站',
          zone: 'import',
          group: 'video',
          origin: '源检测自动删除',
          deletedAtMs: 1,
        ),
      );
      expect(bin.count, 1);
      expect(bin.ids, contains('s1'));
      await bin.restore(['s1']);
      expect(bin.count, 0);
      await bin.addAll([
        const SiteRecycleEntry(
          id: 's2',
          name: '站二',
          zone: 'builtin',
          group: 'film',
          origin: '长按卸载',
          deletedAtMs: 2,
        ),
      ]);
      await bin.clearRecords();
      expect(bin.count, 0);
    });
  });

  group('封面预览时长', () {
    test('列表/轮播预览都是 30 秒', () {
      expect(kFilmStripPreviewLoop, const Duration(seconds: 30));
      expect(kHeroPreviewPlay, const Duration(seconds: 30));
    });
  });

  group('海报背景完整显示', () {
    testWidgets('主图 contain 顶部对齐、无模糊', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: MoyiDetailBackground(
            imageUrl: 'https://example.com/poster.jpg',
            child: SizedBox.expand(),
          ),
        ),
      );
      final image = tester.widget<CachedNetworkImage>(
        find.byKey(const ValueKey('moyi-detail-background-image')),
      );
      expect(image.fit, BoxFit.contain);
      expect(image.alignment, Alignment.topCenter);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });
}
