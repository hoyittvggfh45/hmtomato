/// 网盘页顶部细进度条（2026-11-29 追加令「刮削进度在顶部
/// 显示」）：数据源只有一份——后台队列的真计数快照
/// [PanScrapeAutoQueue.progress]，不估算不写死。
///
/// 形态口径：
/// - 只在有任务在跑时出现，跑完短暂显示「刮削完成」后自
///   动收起，不挡操作、不整页转圈；
/// - 发现与刮削两阶段文案区分：发现中＝「正在翻页查找…」
///   （计数作「已找到 N · done/total」、进度条不定值，因
///   为总数还在涨）；刮削中＝「正在刮削」（done/total 定
///   值）；处置中＝「正在移走广告…」；撞限流停下＝「请求
///   太频繁，已停下」（计数作「已完成 done/total」，普通
///   文字色、不是故障，右侧给「继续」按钮手动续跑，不自
///   动续跑）；
/// - 聚焦了具体网盘就显示那家，停在「全部网盘」显示汇总。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'cloud_providers.dart';
import 'pan_scrape_auto_queue.dart';

class PanScrapeProgressBar extends StatefulWidget {
  const PanScrapeProgressBar({
    super.key,
    required this.queue,
    required this.focusProviderId,
  });

  final PanScrapeAutoQueue queue;

  /// 当前聚焦的网盘 id；空串＝全部网盘汇总。
  final String focusProviderId;

  @override
  State<PanScrapeProgressBar> createState() => _PanScrapeProgressBarState();
}

class _PanScrapeProgressBarState extends State<PanScrapeProgressBar> {
  PanScrapeProviderProgress? _lastActive;
  PanScrapeProviderProgress? _completedFlash;
  Timer? _flashTimer;

  @override
  void initState() {
    super.initState();
    widget.queue.progress.addListener(_onProgress);
    _onProgress();
  }

  @override
  void didUpdateWidget(PanScrapeProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.queue != widget.queue) {
      oldWidget.queue.progress.removeListener(_onProgress);
      widget.queue.progress.addListener(_onProgress);
      _lastActive = null;
      _completedFlash = null;
    }
    _onProgress();
  }

  @override
  void dispose() {
    widget.queue.progress.removeListener(_onProgress);
    _flashTimer?.cancel();
    super.dispose();
  }

  PanScrapeProviderProgress? _current() {
    final snapshot = widget.queue.progress.value;
    if (widget.focusProviderId.isEmpty) {
      return snapshot.byProvider.isEmpty ? null : snapshot.aggregate;
    }
    return snapshot[widget.focusProviderId];
  }

  void _onProgress() {
    if (!mounted) return;
    final current = _current();
    if (current != null && current.active) {
      _lastActive = current;
      if (_completedFlash != null) {
        _completedFlash = null;
        _flashTimer?.cancel();
      }
    } else if (_lastActive != null && _completedFlash == null) {
      // 刚跑完：闪现「刮削完成」3 秒后自动收起。计数取结
      // 束时那帧快照（done 已落定），不是活动期最后一帧。
      final finished = current ?? _lastActive!;
      _lastActive = null;
      if (finished.scrapeTotal > 0) {
        _completedFlash = finished;
        _flashTimer?.cancel();
        _flashTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _completedFlash = null);
        });
      }
    }
    setState(() {});
  }

  String get _focusName {
    if (widget.focusProviderId.isEmpty) return '全部网盘';
    return cloudDriveDisplayNames[widget.focusProviderId] ??
        widget.focusProviderId;
  }

  /// 手动继续：聚焦了具体网盘只续那家，汇总视图续所有
  /// 限流停下的网盘。只由用户点「继续」调。
  void _resumeRateLimited() {
    final snapshot = widget.queue.progress.value;
    if (widget.focusProviderId.isNotEmpty) {
      widget.queue.resumeRateLimited(widget.focusProviderId);
      return;
    }
    for (final progress in snapshot.byProvider.values) {
      if (progress.rateLimited) {
        widget.queue.resumeRateLimited(progress.providerId);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _current();
    final active = current != null && current.active ? current : null;
    final shown = active ?? _completedFlash;
    if (shown == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final String label;
    final String count;
    final double? value;
    if (active == null) {
      label = '$_focusName 刮削完成';
      count = '${shown.scrapeDone}/${shown.scrapeTotal}';
      value = 1;
    } else if (shown.rateLimited) {
      // 限流停下态（2026-12-11 起）：如实显停下、不自动
      // 续跑、不报错色，右侧给已完成计数与「继续」按钮。
      label = '$_focusName 请求太频繁，已停下';
      count = '已完成 ${shown.scrapeDone}/${shown.scrapeTotal}';
      value = null;
    } else if (shown.scrapeDone < shown.scrapeTotal) {
      // 有待刮/在途就显刮削中：发现轮等页单位办完时发现
      // 标志还亮着，但用户眼里这一页正在刮——阶段按活儿
      // 本身判，不按发现标志判。
      label = '$_focusName 正在刮削';
      count = '${shown.scrapeDone}/${shown.scrapeTotal}';
      value = shown.scrapeTotal == 0
          ? null
          : shown.scrapeDone / shown.scrapeTotal;
    } else if (shown.discovering) {
      label = '$_focusName 正在翻页查找…';
      count = '已找到 ${shown.discovered} · ${shown.scrapeDone}/${shown.scrapeTotal}';
      value = null; // 总数还在涨，不定值
    } else {
      label = '$_focusName 正在移走广告…';
      count = '${shown.disposing} 个';
      value = null;
    }
    return Padding(
      key: const ValueKey('pan-scrape-progress-bar'),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Text(
                count,
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (shown.rateLimited)
                TextButton(
                  onPressed: _resumeRateLimited,
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('继续', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          const SizedBox(height: 2),
          LinearProgressIndicator(value: value, minHeight: 3),
          if (shown.discoveryCapped)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '本轮发现已达上限，余量下轮继续',
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
