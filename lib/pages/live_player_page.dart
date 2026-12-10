import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/live_api.dart';
import '../services/live_drm.dart';
import '../services/live_platform.dart';
import '../services/live_player_controls.dart';
import '../services/live_settings.dart';
import '../services/live_sleep_timer.dart';
import '../services/live_sources.dart';
import '../services/live_speed_tracker.dart';
import '../services/native_player.dart';
import '../services/player_preferences.dart';
import '../services/player_system_ui.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'live_status_panel.dart';

/// 直播全屏播放页：对齐火蚁TV live_player_screen.dart 的手机端控件层。
///
/// 画面直接用 NativePlayer（与点播同一路原生播放器），只做直播要做的事：
/// 上/下一个频道、频道列表、切换线路、睡眠定时、全屏、方向跟随画面比例。
/// 进度条：直播流显示直播点（不可拖）；可回看/时移流（原生上报了窗口
/// 时长）可拖动 seek，快进/快退步长 10 秒、快进不超直播点；双击画面与
/// 全屏按钮都切横竖屏；左右滑动按比例快进退。上下滑动仍是切频道
/// （火蚁TV 式），故音量/亮度手势不接——竖滑槽位已被切频道占用，
/// 硬接会把切台手势吃掉；档位通道本身（PlaybackGestureLevels）在，
/// 如用户另给手势槽位再接。
/// 控件布局照火蚁TV 复用的点播 PlayerControls（手机端）：
/// 顶栏 [返回 + 标题 + 旋转]，中部 [上一集 / 播放 / 下一集]，
/// 工具行 [睡眠定时 | 倍速 1x | 线路 | 选集]。
/// 方向跟随画面比例：竖屏流全屏仍是竖屏，横屏流全屏是横屏；
/// 用户按过旋转按钮后以手动选择为准，不再自动跟随。
/// 返回键两步走：先退出沉浸式（恢复系统栏），再按退出本页。
class LivePlayerPage extends StatefulWidget {
  const LivePlayerPage({
    super.key,
    required this.channels,
    required this.startIndex,
    required this.source,
    this.startRoute = 0,
  });

  final List<LiveChannel> channels;
  final int startIndex;
  final LiveSource source;

  /// 进全屏时的起始线路（内嵌页当前线路带过来，两页线路状态
  /// 不再各走各的）。
  final int startRoute;

  @override
  State<LivePlayerPage> createState() => _LivePlayerPageState();
}

class _LivePlayerPageState extends State<LivePlayerPage> {
  late List<LiveChannel> _channels;
  late int _index;
  late LiveSource _source;

  final _sleepTimer = LiveSleepTimer.instance;
  final _speedTracker = LiveSpeedTracker();

  NativePlayer? _player;
  List<StreamSubscription<dynamic>> _subs = [];
  int _generation = 0;
  int _route = 0;
  bool _initVideo = true;
  String? _error;

  /// 当前倍速（照录屏改造批：原「1x」是只弹提示的假钮，改真变速）。
  double _rate = 1;

  /// 当前报错是不是 DRM 明示：是的话报错卡不给「重新连接」。
  bool _errorIsDrm = false;

  /// 起播停滞看门狗（与内嵌页同款 15 秒）：buffering / 等首帧
  /// 超时落报错卡带重试，DRM 频道除外（不起播、无从重试）。
  Timer? _bufferWatchdog;
  static const _bufferStallLimit = Duration(seconds: 15);

  /// DRM 明示文案（与内嵌页同口径）。
  static const _drmBlockedMessage = '该频道带 DRM 加密，当前播放器无法解密，暂时播不了';
  bool _playing = false;
  bool _controlsVisible = true;
  Timer? _hideTimer;
  bool _panel = false;
  bool _immersed = false;
  bool _landscape = true;
  bool _rotated = false;

  /// 进度条状态（原生 position/duration 事件）：duration 为 0 表示
  /// 纯直播流（无可回看窗口），此时进度条只显示直播点、不可拖。
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  /// 拖动进度条 / 左右滑动期间的预览目标（秒）；null 表示不在拖动。
  double? _dragPreviewSeconds;

  /// 左右滑动的累计位移（逻辑像素）与起手位置。
  double _dragAccumDx = 0;
  Duration _dragStartPosition = Duration.zero;

  /// 快进快退 / 拖动后的短暂提示（如「快进 10 秒」「已到直播点」）。
  String? _seekHint;
  Timer? _seekHintTimer;

  LiveSeekState get _seekState =>
      LiveSeekState(position: _position, duration: _duration);

  LiveChannel get _channel => _channels[_index];

  void _pauseForSleep() {
    unawaited(_player?.pause());
  }

  // 睡眠定时到期时调的暂停动作：存成字段，dispose 时按身份比对清掉。
  late final VoidCallback _pauseForSleepHandler = _pauseForSleep;

  @override
  void initState() {
    super.initState();
    _channels = widget.channels;
    _index = widget.startIndex.clamp(0, widget.channels.length - 1);
    _route = widget.startRoute;
    _source = widget.source;
    _sleepTimer.addListener(_sleepChanged);
    _sleepTimer.pausePlayback = _pauseForSleepHandler;
    // 睡眠定时默认时长：与内嵌页共用同一单例与同一默认应用
    //（已在倒计时时不重复起算，见 live_settings.dart）。
    unawaited(applyLiveSleepDefault());
    unawaited(_loadChannel(_index));
    unawaited(_enterFullscreenSystemUi());
    _scheduleHide();
  }

  void _sleepChanged() {
    if (mounted) setState(() {});
  }

  /// 起播停滞看门狗：从起播/进入 buffering 开始计时，15 秒内
  /// 没等到首帧或缓冲结束就落报错卡（带重试，与内嵌页同款）。
  void _armBufferWatchdog(int generation, NativePlayer player) {
    _bufferWatchdog?.cancel();
    _bufferWatchdog = Timer(_bufferStallLimit, () {
      if (!_isCurrentLoad(generation, player)) return;
      if (mounted) {
        setState(() {
          _error = '直播信号停滞：超过 15 秒没有新画面，请重新连接或换一个频道';
          _errorIsDrm = false;
          _initVideo = false;
        });
      }
    });
  }

  void _disarmBufferWatchdog() {
    _bufferWatchdog?.cancel();
    _bufferWatchdog = null;
  }

  Future<void> _loadChannel(int index, {bool keepRoute = false}) async {
    final generation = ++_generation;
    final channel = _channels[index];
    _sleepTimer.clearSleepPaused();
    _speedTracker.reset();
    if (!keepRoute) _route = 0;
    _teardownPlayer();
    setState(() {
      _index = index;
      _initVideo = true;
      _error = null;
      _errorIsDrm = false;
      _playing = false;
      // 切台/切线路：进度状态清零，旧台的窗口时长不能带到新台。
      _position = Duration.zero;
      _duration = Duration.zero;
      _dragPreviewSeconds = null;
    });
    // DRM 明示：判定带 DRM 的频道不起播、不重连，直接落明示
    // 报错卡（报错卡按 _errorIsDrm 不给「重新连接」入口）。
    // 魔蚁主树此处分流 EXO pane（5203915，TvboxPlayerPlugin 的
    // drm 参数 + dash 模块），本应用无对应通路（NativePlayer 插件
    // 无 MediaDrm、gradle 无 dash 模块），能归一化也统一出明示卡。
    if (liveDrmForChannel(channel) != null) {
      setState(() {
        _error = _drmBlockedMessage;
        _errorIsDrm = true;
        _initVideo = false;
      });
      return;
    }
    final player = NativePlayer();
    _player = player;
    _subscribe(player, generation);
    _armBufferWatchdog(generation, player);
    try {
      // 平台房间地址是明文 http FLV：直接给 ExoPlayer 会被 App 的明文
      // 策略拦掉（列表能拉、一点播就失败），先走本地中继转成 127.0.0.1。
      // 多线路频道按当前线路取地址（火蚁TV playRoute 语义）；单线路
      // 频道 urls 只有一条，_route 恒为 0。api 源（bilibili）列表里
      // 只有房间号没有直链，播之前按 token 现取播放地址；解析出的直链
      // 写回本页列表（收藏视图传进来的是不可改列表，写不进也不影响
      // 本次播放，见下 try/catch）。
      final route = _route.clamp(0, channel.urls.length - 1);
      var rawUrl = channel.urls[route];
      if (rawUrl.isEmpty && _source.protocol == LiveProtocol.api) {
        rawUrl = await resolveLiveApiPlayUrl(_source, channel);
        if (rawUrl.isEmpty) throw StateError('该频道暂时无法播放');
        final fixed = channel.copyWith(url: rawUrl, urls: [rawUrl]);
        try {
          _channels[index] = fixed;
        } catch (_) {}
      }
      final playUrl = await playableLiveUrl(rawUrl);
      await player.create(playUrl, '');
      if (!_isCurrentLoad(generation, player)) {
        await player.dispose();
        return;
      }
      if (player.lastError case final Object error) throw error;
      if (!_isCurrentLoad(generation, player)) return;
      await player.play();
      // 切频道/切线路新建的播放器带上当前倍速（1x 时不调）。
      if (_rate != 1) await player.setRate(_rate);
      if (!_isCurrentLoad(generation, player)) return;
      if (mounted) setState(() {});
    } catch (error) {
      if (!_isCurrentLoad(generation, player)) return;
      _disarmBufferWatchdog();
      if (mounted) {
        setState(() {
          _error = error.toString();
          _initVideo = false;
        });
      }
    }
  }

  bool _isCurrentLoad(int generation, NativePlayer player) =>
      mounted && generation == _generation && identical(_player, player);

  void _subscribe(NativePlayer player, int generation) {
    _subs = [
      player.textureIdStream.listen((_) {
        if (_isCurrentLoad(generation, player) && mounted) setState(() {});
      }),
      player.firstFrameStream.listen((_) {
        if (_isCurrentLoad(generation, player) && mounted) {
          _disarmBufferWatchdog();
          setState(() => _initVideo = false);
          _followVideoRatio(player);
        }
      }),
      player.playingStream.listen((playing) {
        if (_isCurrentLoad(generation, player) && mounted) {
          setState(() => _playing = playing);
        }
      }),
      // 进度条：position/duration 事件驱动；只在整秒变化时重建，
      // 避免高频事件把整页每帧都刷一遍。
      player.positionStream.listen((position) {
        if (_isCurrentLoad(generation, player) &&
            mounted &&
            position.inSeconds != _position.inSeconds) {
          setState(() => _position = position);
        }
      }),
      player.durationStream.listen((duration) {
        if (_isCurrentLoad(generation, player) &&
            mounted &&
            duration != _duration) {
          setState(() => _duration = duration);
        }
      }),
      player.bufferingStream.listen((_) {
        if (_isCurrentLoad(generation, player) && mounted) {
          // 缓冲开始重新计时，缓冲结束撤掉看门狗（与内嵌页同款）。
          if (player.buffering) {
            _armBufferWatchdog(generation, player);
          } else {
            _disarmBufferWatchdog();
          }
          setState(() {});
        }
      }),
      player.videoSizeStream.listen((_) {
        if (_isCurrentLoad(generation, player) && mounted) {
          setState(() {});
          _followVideoRatio(player);
        }
      }),
      player.errorStream.listen((error) {
        if (_isCurrentLoad(generation, player) && mounted) {
          _disarmBufferWatchdog();
          setState(() {
            _error = error.toString();
            _initVideo = false;
          });
        }
      }),
    ];
  }

  void _teardownPlayer() {
    _disarmBufferWatchdog();
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs = [];
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose());
  }

  /// 全屏方向跟随画面比例：竖屏流全屏仍是竖屏，横屏流全屏是横屏。
  /// 用户按过旋转按钮后以手动选择为准，不再自动跟随。
  void _followVideoRatio(NativePlayer player) {
    if (_rotated) return;
    final width = player.videoWidth;
    final height = player.videoHeight;
    if (width <= 0 || height <= 0) return;
    final landscape = width >= height;
    if (landscape == _landscape) return;
    _landscape = landscape;
    unawaited(_applyOrientation());
  }

  Future<void> _toggleRotate() async {
    _rotated = true;
    setState(() => _landscape = !_landscape);
    await _applyOrientation();
    await PlayerSystemUi.hide();
    _immersed = true;
  }

  Future<void> _applyOrientation() async {
    try {
      await SystemChrome.setPreferredOrientations(
        _landscape
            ? const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ]
            : const [
                DeviceOrientation.portraitUp,
                DeviceOrientation.portraitDown,
              ],
      );
    } catch (_) {}
  }

  Future<void> _enterFullscreenSystemUi() async {
    await PlayerSystemUi.hide();
    _immersed = true;
    await _applyOrientation();
  }

  Future<void> _exitFullscreenSystemUi() async {
    try {
      await SystemChrome.setPreferredOrientations(const <DeviceOrientation>[]);
    } catch (_) {}
    await PlayerSystemUi.show();
    _immersed = false;
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_panel) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  void _showControls() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleHide();
  }

  void _switchChannel(int index) {
    if (index < 0 || index >= _channels.length || index == _index) return;
    unawaited(_loadChannel(index));
  }

  void _nextChannel() => _switchChannel((_index + 1) % _channels.length);

  void _prevChannel() =>
      _switchChannel((_index - 1 + _channels.length) % _channels.length);

  Future<void> _togglePlay() async {
    final player = _player;
    if (player == null) return;
    _sleepTimer.clearSleepPaused();
    if (_playing) {
      await player.pause();
    } else {
      await player.play();
    }
  }

  /// seek 提示：显示 1.2 秒后自动消失。
  void _showSeekHint(String text) {
    _seekHintTimer?.cancel();
    setState(() => _seekHint = text);
    _seekHintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _seekHint = null);
    });
  }

  /// 统一 seek 入口：目标已由 LiveSeekState 夹进窗口 [0, 直播点]。
  Future<void> _seekTo(Duration target) async {
    final player = _player;
    if (player == null) return;
    try {
      await player.seek(target);
    } catch (_) {
      if (mounted) _showSeekHint('跳转失败，请重试');
    }
  }

  /// ±10 秒快进/快退：纯直播流（无窗口）不可 seek，只给提示不发请求。
  void _seekBy(int direction) {
    final state = _seekState;
    if (!state.isSeekable) {
      _showSeekHint('直播流不支持快进快退');
      return;
    }
    final target = state.step(direction);
    _showSeekHint(LiveSeekState.seekHint(_position, target));
    unawaited(_seekTo(target));
  }

  /// 回到直播点：有窗口且落后时才 seek。
  void _backToLive() {
    final state = _seekState;
    if (!state.isSeekable || state.isAtLiveEdge) return;
    unawaited(_seekTo(state.liveEdge));
    _showSeekHint('已回到直播');
  }

  /// 全屏切换：本页本就是沉浸式全屏，切换即横竖屏方向切换，
  /// 与顶栏旋转按钮同一动作；双击画面与全屏按钮共用。
  void _toggleFullscreen() {
    _rotated = true;
    setState(() => _landscape = !_landscape);
    unawaited(_applyOrientation());
    unawaited(PlayerSystemUi.hide());
    _immersed = true;
  }

  /// 左右滑动快进退的起手：记下起手位置与累计位移。
  void _startDragSeek(DragStartDetails details) {
    _dragAccumDx = 0;
    _dragStartPosition = _position;
    _dragPreviewSeconds = null;
  }

  /// 左右滑动：按位移占屏宽的比例映射窗口时长，实时出预览目标与提示。
  void _updateDragSeek(DragUpdateDetails details) {
    final state = LiveSeekState(
      position: _dragStartPosition,
      duration: _duration,
    );
    if (!state.isSeekable) return;
    _dragAccumDx += details.delta.dx;
    final width = MediaQuery.sizeOf(context).width;
    final target = state.dragTarget(dx: _dragAccumDx, width: width);
    if (target == null) return;
    setState(() {
      _dragPreviewSeconds = target.inSeconds.toDouble();
      _seekHint = LiveSeekState.seekHint(_dragStartPosition, target);
    });
    _seekHintTimer?.cancel();
  }

  /// 左右滑动结束：落到预览目标；纯直播流（无窗口）只给提示。
  void _endDragSeek(DragEndDetails details) {
    final preview = _dragPreviewSeconds;
    _dragPreviewSeconds = null;
    if (!_seekState.isSeekable) {
      if (_dragAccumDx != 0) _showSeekHint('直播流不支持快进快退');
      _dragAccumDx = 0;
      return;
    }
    _dragAccumDx = 0;
    if (preview == null) return;
    final target = Duration(seconds: preview.toInt());
    unawaited(_seekTo(target));
    _showSeekHint(LiveSeekState.seekHint(_position, target));
  }

  void _cancelDragSeek() {
    _dragPreviewSeconds = null;
    _dragAccumDx = 0;
    setState(() => _seekHint = null);
  }

  Future<void> _showSleepTimer() async {
    _panel = true;
    await showLiveSleepTimerDialog(context);
    _panel = false;
    if (mounted) {
      setState(() {});
      _showControls();
    }
  }

  /// 倍速选择（真变速）：档位与点播同一份倍率表，选中即调宿主
  /// setRate。直播流没有可回看的缓冲时变速会逐渐漂移回直播点，
  /// 这是直播的固有边界，按钮本身不再是假的。
  Future<void> _showSpeedPicker() async {
    _panel = true;
    final picked = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: const Color(0xFF1B1B1F),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '倍速',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            for (final rate in PlayerPreferences.playbackRates)
              ListTile(
                key: ValueKey('live-rate-$rate'),
                title: Text(
                  '${rate == rate.roundToDouble() ? rate.toInt() : rate}x',
                  style: const TextStyle(color: Colors.white),
                ),
                trailing: rate == _rate
                    ? const Icon(Icons.check, color: Colors.white)
                    : null,
                onTap: () => Navigator.of(sheetContext).pop(rate),
              ),
          ],
        ),
      ),
    );
    _panel = false;
    if (picked == null || !mounted) return;
    setState(() => _rate = picked);
    await _player?.setRate(picked);
    _showControls();
  }

  /// 火蚁TV _selectRoute：多线路弹线路选择表，单线路 toast。
  /// 修仙版现有源都只给一条线路，平时走 toast；切线通路与线路表按
  /// 火蚁TV 形态接好，有多条数据的源进来即能用。
  Future<void> _selectRoute() async {
    final channel = _channel;
    if (channel.urls.length < 2) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前频道只有一条线路'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    _panel = true;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      backgroundColor: moyiSheetFillNow,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < channel.urls.length; index++)
              ListTile(
                dense: true,
                leading: Icon(Icons.route_rounded, color: moyiMutedOnDark),
                title: Text(
                  '线路 ${index + 1}',
                  style: const TextStyle(color: Colors.white),
                ),
                onTap: () => Navigator.pop(context, index),
              ),
          ],
        ),
      ),
    );
    _panel = false;
    if (!mounted) return;
    setState(() {});
    _showControls();
    if (picked != null && picked != _route) {
      _route = picked;
      unawaited(_loadChannel(_index, keepRoute: true));
    }
  }

  Future<void> _openChannelSheet() async {
    _panel = true;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      backgroundColor: moyiSheetFillNow,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_source.name} · ${_channels.length} 个频道',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _channels.length,
                itemBuilder: (context, index) {
                  final channel = _channels[index];
                  final selected = index == _index;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: moyiDarkCardFill,
                    selectedColor: Colors.white,
                    title: Text(
                      channel.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? Colors.white : moyiBodyOnDark,
                      ),
                    ),
                    onTap: () => Navigator.pop(context, index),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    _panel = false;
    if (!mounted) return;
    setState(() {});
    _showControls();
    if (picked != null) _switchChannel(picked);
  }

  void _exit() {
    // 不能用 Navigator.maybePop：本页 PopScope(canPop: false) 会让
    // maybePop 走 onPopInvokedWithResult(false) 而不真正退栈，
    // onPopInvoked 又调回 _liveBack/_exit，形成死循环退不出去。
    // 直接 pop 绕过 canPop 拦截（与 listen_mode_page 的 _exitWithResult
    // 同款做法）；pop 成功后 onPopInvokedWithResult(true) 会再调一次，
    // 被 didPop 守卫挡住，不会重复退栈。
    Navigator.pop(context);
  }

  void _liveBack() {
    if (_immersed) {
      unawaited(PlayerSystemUi.show());
      setState(() => _immersed = false);
      return;
    }
    _exit();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _seekHintTimer?.cancel();
    _speedTracker.dispose();
    _sleepTimer.removeListener(_sleepChanged);
    if (_sleepTimer.pausePlayback == _pauseForSleepHandler) {
      _sleepTimer.pausePlayback = null;
    }
    unawaited(_exitFullscreenSystemUi());
    _teardownPlayer();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final channel = _channel;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _liveBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            GestureDetector(
              onTap: _toggleControls,
              // 双击画面切全屏（横竖屏方向切换，与全屏按钮同一动作）。
              onDoubleTap: _toggleFullscreen,
              // 左右滑动快进退：按位移占屏宽的比例映射窗口时长，
              // 纯直播流（无窗口）不 seek，只在松手时提示一次。
              onHorizontalDragStart: _startDragSeek,
              onHorizontalDragUpdate: _updateDragSeek,
              onHorizontalDragEnd: _endDragSeek,
              onHorizontalDragCancel: _cancelDragSeek,
              // 火蚁TV 式上下滑切频道：上滑下一个、下滑上一个。
              // 竖滑槽位已被切频道占用，音量/亮度手势不接（见页头注释）。
              onVerticalDragEnd: (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity < -200) {
                  _nextChannel();
                } else if (velocity > 200) {
                  _prevChannel();
                }
              },
              behavior: HitTestBehavior.opaque,
              child: _videoArea(),
            ),
            if (_error != null)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .82),
                  child: Theme(
                    data: ThemeData.dark(),
                    // DRM 明示卡不给「重新连接」（重连也解不了密），
                    // 只留「换个频道」这个有效入口。
                    child: LiveStatusPanel(
                      title: _errorIsDrm ? '该频道带 DRM 加密' : '直播暂时中断',
                      message: _error!,
                      icon: _errorIsDrm
                          ? Icons.lock_rounded
                          : Icons.wifi_off_rounded,
                      action: _errorIsDrm ? null : '重新连接',
                      onRetry: _errorIsDrm
                          ? null
                          : () => unawaited(
                              _loadChannel(_index, keepRoute: true),
                            ),
                      secondaryAction: TextButton(
                        style: TextButton.styleFrom(foregroundColor: moyiCyan),
                        onPressed: _openChannelSheet,
                        child: const Text('换个频道'),
                      ),
                    ),
                  ),
                ),
              )
            else if (_controlsVisible) ...[
              _topBar(channel),
              Positioned(left: 0, right: 0, bottom: 0, child: _bottomBar()),
            ],
            // 快进快退 / 拖动提示：居中短暂浮现，不挡画面操作。
            if (_seekHint != null)
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _seekHint!,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(LiveChannel channel) {
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black54, Colors.transparent],
          ),
        ),
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 24),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
              onPressed: _exit,
              tooltip: '退出全屏',
            ),
            Expanded(
              child: Text(
                '${channel.title} · ${_source.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
            // 网速：火蚁TV 顶栏的 networkSpeedLabel 位。采样来自 LiveRelay
            // 中继字节（见 live_speed_tracker.dart）；采不到时不显示。
            ValueListenableBuilder<String?>(
              valueListenable: _speedTracker.speedText,
              builder: (context, value, _) {
                if (value == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    value,
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                );
              },
            ),
            IconButton(
              icon: const Icon(
                Icons.screen_rotation_alt_rounded,
                color: Colors.white,
              ),
              onPressed: _toggleRotate,
              tooltip: '旋转与全屏',
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar() {
    final seekState = _seekState;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black54, Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(8, 24, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _progressRow(seekState),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(
                  Icons.skip_previous_rounded,
                  color: Colors.white,
                ),
                onPressed: _channels.length > 1 ? _prevChannel : null,
                tooltip: '上一集',
              ),
              const SizedBox(width: 8),
              // ±10 秒快进/快退：纯直播流（无窗口）不可 seek，按钮置灰。
              IconButton(
                key: const ValueKey('live-seek-back'),
                icon: const Icon(Icons.replay_10_rounded, color: Colors.white),
                onPressed: seekState.isSeekable ? () => _seekBy(-1) : null,
                tooltip: '快退 10 秒',
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: Icon(
                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 32,
                ),
                onPressed: _togglePlay,
                tooltip: _playing ? '暂停播放' : '开始播放',
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const ValueKey('live-seek-forward'),
                icon: const Icon(Icons.forward_10_rounded, color: Colors.white),
                onPressed: seekState.isSeekable ? () => _seekBy(1) : null,
                tooltip: '快进 10 秒',
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.skip_next_rounded, color: Colors.white),
                onPressed: _channels.length > 1 ? _nextChannel : null,
                tooltip: '下一集',
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(Icons.bedtime_outlined, color: Colors.white),
                onPressed: _showSleepTimer,
                tooltip: _sleepTimer.active
                    ? '睡眠定时 · ${_sleepTimer.label}'
                    : '睡眠定时',
              ),
              TextButton(
                key: const ValueKey('live-rate-button'),
                onPressed: () => unawaited(_showSpeedPicker()),
                child: Text(
                  '${_rate == _rate.roundToDouble() ? _rate.toInt() : _rate}x',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              TextButton(
                onPressed: _selectRoute,
                child: Text(
                  _channel.urls.length > 1
                      ? '线路 ${_channel.urls.length}'
                      : '线路',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.grid_view_rounded, color: Colors.white),
                onPressed: _openChannelSheet,
                tooltip: '选集',
              ),
              // 全屏切换（横竖屏方向切换，与双击画面同一动作）。
              IconButton(
                key: const ValueKey('live-fullscreen-button'),
                icon: Icon(
                  _landscape
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  color: Colors.white,
                ),
                onPressed: _toggleFullscreen,
                tooltip: _landscape ? '退出全屏' : '全屏',
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 进度条行：可回看/时移流（有窗口时长）显示可拖动的进度条与
  /// 「回到直播」；纯直播流（无窗口）只显示「● 直播」，进度条置灰满格。
  Widget _progressRow(LiveSeekState seekState) {
    if (!seekState.isSeekable) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            const Icon(Icons.circle, color: Colors.red, size: 8),
            const SizedBox(width: 6),
            const Text(
              '直播',
              style: TextStyle(color: Colors.white, fontSize: 12),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Slider(
                key: const ValueKey('live-progress-slider'),
                value: 1,
                max: 1,
                onChanged: null,
              ),
            ),
          ],
        ),
      );
    }
    final maxSeconds = _duration.inSeconds.toDouble();
    final value = (_dragPreviewSeconds ?? _position.inSeconds.toDouble()).clamp(
      0.0,
      maxSeconds,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Text(
            LiveSeekState.formatTime(Duration(seconds: value.toInt())),
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
          Expanded(
            child: Slider(
              key: const ValueKey('live-progress-slider'),
              value: value,
              max: maxSeconds,
              onChanged: (next) {
                setState(() => _dragPreviewSeconds = next);
              },
              onChangeEnd: (next) {
                _dragPreviewSeconds = null;
                unawaited(_seekTo(Duration(seconds: next.toInt())));
              },
            ),
          ),
          Text(
            LiveSeekState.formatTime(_duration),
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
          if (!seekState.isAtLiveEdge) ...[
            const SizedBox(width: 4),
            TextButton(
              key: const ValueKey('live-back-to-live'),
              onPressed: _backToLive,
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '回到直播',
                style: TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ] else ...[
            const SizedBox(width: 4),
            const Text(
              '直播',
              style: TextStyle(color: Colors.white, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _videoArea() {
    final player = _player;
    final texture = player?.textureId;
    final waiting =
        _initVideo ||
        texture == null ||
        player == null ||
        !player.firstFrameRendered ||
        player.videoWidth <= 0 ||
        player.videoHeight <= 0;
    return Container(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 画面按原始比例显示：StackFit.expand 会把 Texture 强行拉满
          // 整个区域导致压扁（与直播列表页内嵌区同款）。用 Center +
          // AspectRatio（已计入旋转修正的显示宽高比）包住，多余处留
          // 黑边，不拉伸、不压扁。
          if (texture != null)
            Center(
              child: AspectRatio(
                aspectRatio: player!.displayAspectRatio,
                child: RotatedBox(
                  quarterTurns: player.videoRotationCorrection ~/ 90,
                  child: Texture(
                    key: const ValueKey('live-player-texture'),
                    textureId: texture,
                  ),
                ),
              ),
            ),
          if (_error == null && (waiting || player.buffering))
            const Center(
              child: SizedBox(
                width: 38,
                height: 38,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            ),
        ],
      ),
    );
  }
}
