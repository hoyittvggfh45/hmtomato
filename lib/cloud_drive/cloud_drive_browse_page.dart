/// 网盘浏览页（2026-12-10 网盘页清理 1281）：设置「数据」类
/// 「网盘浏览」的落点，完整 [CloudMultimediaBody]（网盘切换／
/// 搜索网盘视频／媒体库海报墙全在），首页网盘档只留浏览本身，
/// 这些控件从那里撤下后统一改到这里进。
///
/// 刮削设置与网盘登录管理不在本页：刮削设置是设置「数据」类
/// 同类项，网盘登录管理是设置「数据」类「云服务」。
library;

import 'package:flutter/material.dart';

import '../cloud_drive/cloud_multimedia_body.dart';

/// 设置里进网盘浏览的完整页：Scaffold + 标题栏 + 完整主体。
class CloudDriveBrowsePage extends StatelessWidget {
  const CloudDriveBrowsePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('网盘浏览')),
      body: const CloudMultimediaBody(),
    );
  }
}
