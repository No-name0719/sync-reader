import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 分页翻页动画的**唯一规格来源**。
///
/// v1.0.0（docs/10 §4.4）：四种格式（txt / epub / md / pdf）的分页翻页
/// 必须共用同一套时长、缓动、阈值与边界反馈——「换一本书像换了个阅读器」
/// 是本轮要消灭的体验分裂。
/// v1.1.0：交接方式在这一处统一为**揭开式**（见 [ReaderPageTurnReveal]）：
/// 当前页向一侧移开，实际要到达的那一页原地不动、由暴露带渐显。
///
/// 本文件只放**纯逻辑**（常量 + 拖拽判定 + 揭开几何）与一个边界回弹控件，
/// 不含任何格式相关代码，便于单测逐条钉死。
class ReaderPageTurnSpec {
  const ReaderPageTurnSpec._();

  /// 翻页动画时长（键盘/热区触发的整页翻、拖拽松手后的补完动画）。
  ///
  /// v1.1.0：280ms → 340ms。揭开式交接里「目标页不动、只有当前页在动」，
  /// 同样的时长下信息量比推移少（两页都在动的推力更强），实测 280ms 显得
  /// 偏急；340ms 仍是「一眨眼」的区间，但能看清当前页是怎么让开的。
  static const Duration duration = Duration(milliseconds: 340);

  /// 翻页动画缓动（整页翻与补完动画共用）。
  static const Curve curve = Curves.easeOutCubic;

  /// 跟手滑动的过阈值比例（相对视口宽度）。
  static const double thresholdRatio = 0.25;

  /// 过阈值的最小像素位移（窄视口时比例不够用）。
  static const double minThreshold = 56;

  /// 过阈值的最大像素位移（宽视口时比例过大导致难翻）。
  static const double maxThreshold = 120;

  /// 越界（首/末页继续拖）时的阻尼系数：越界位移只走 40%。
  static const double resistance = 0.4;

  /// 边界回弹的位移幅度（px）。
  static const double overscroll = 24;

  /// 一次拖拽的过阈值距离（视口宽 → 像素）。
  static double threshold(double viewportWidth) {
    final ratio = viewportWidth * thresholdRatio;
    return ratio.clamp(minThreshold, maxThreshold);
  }

  /// 越界阻尼后的有效位移（px，向右滑为正）。
  ///
  /// 越过 ±视口宽的部分按 [resistance] 衰减，并再被 [overscroll] 封顶——
  /// 拖过头也只多走一点点，不会把正文甩出去。
  static double resistedTravel(double dx, double viewportWidth) {
    if (viewportWidth <= 0) return 0;
    final limit = viewportWidth;
    final overshoot = (dx.abs() - limit).clamp(0, double.infinity);
    final damped = overshoot * resistance;
    final capped = math.min(damped, overscroll);
    final sign = dx.isNegative ? -1.0 : 1.0;
    final base = dx.abs() <= limit ? dx.abs() : limit;
    return sign * (base + capped);
  }
}

/// **揭开式**翻页（v1.1.0，docs/10 §4.4）的当帧几何。
///
/// 与 v1.0.0 的「推移（push）」相对的另一种交接方式：
/// - 推移 = 当前页向左推出、目标页自右推入，两页**同时平移**；
/// - 揭开 = **当前页向一侧移开**，目标页**直接钉在视口原位不动**，由当前页
///   让出的那条暴露带一点点显示出来（盖住 → 揭开）。
///
/// 这里只放三种格式（txt 的 PageView / epub 的双窗口 / 后续格式）共用的
/// 一套几何，便于单测逐条钉死；不含任何 Widget 依赖。
///
/// 约定：[progress] 是**有向**翻页进度，`+1` = 下一页完全就位，`-1` = 上一页
/// 完全就位，`0` = 停在当前页（静止态，两页都不动）。
class ReaderPageTurnReveal {
  const ReaderPageTurnReveal._();

  /// 当前页（被移开的那页）的位移：下一页向左走，上一页向右走。
  static Offset outgoingOffset(double progress, double width) =>
      Offset(-progress * width, 0);

  /// 目标页为了「钉在视口」需要补偿的位移（px）。
  ///
  /// 只对 PageView 这种「框架已经把目标页摆在屏幕外」的场景需要：补偿后
  /// 目标页回到 0（原生位置就已在 0 的场景，比如 epub 的 Stack 槽位，直接
  /// 用 0）。下一页目标页原生在 `(1-progress)·宽`；上一页原生在
  /// `-(1+progress)·宽`。
  static double incomingPin(double progress, double width) =>
      progress >= 0 ? -(1 - progress) * width : (1 + progress) * width;

  /// 目标页的暴露带（视口坐标）。
  ///
  /// 当前页移开后露出的那条：下一页从左边缘收拢、贴着**右**边（当前页往左
  /// 走），上一页贴着**左**边。宽度 = `|progress| × 视口宽`，`|progress| = 1`
  /// 时就是整屏（目标页完全就位）。越界（阻尼拖过头）按视口裁掉。
  static Rect incomingClip(double progress, Size viewport) {
    final width = viewport.width;
    final band = (progress.abs() * width).clamp(0.0, width);
    if (progress >= 0) {
      return Rect.fromLTWH(width - band, 0, band, viewport.height);
    }
    return Rect.fromLTWH(0, 0, band, viewport.height);
  }
}

/// 揭开式翻页里**目标页的呈现**（四格式共用）：钉在视口原位 → 裁到暴露带
/// → 在接缝处压一条页缘阴影。
///
/// 页缘阴影不是装饰，是**「翻页从最左/最右开始」的可见性保证**（v1.1.0）：
/// 桌面全屏时正文列只有 720、两侧是等宽页边，而两页的页边**长得一模一样**
/// ——接缝在页边里空走的这一段（全屏可达动画前 1/3）画面看起来完全没动，
/// 用户会以为「不是从最左右侧开始翻的」。把接缝本身画出来（页缘阴影贴着
/// 移开的那一页的边），翻页动作从第一帧起就在视口边缘可见，并且一眼能看出
/// 「上面那张纸正在让开」。
///
/// 阴影画在暴露带**内部**（裁到带宽以内）：那里才露出目标页，阴影落在
/// 目标页上正好是「上方那张纸压出来的影」。
class ReaderRevealPage extends StatelessWidget {
  const ReaderRevealPage({
    super.key,
    required this.progress,
    required this.viewport,
    required this.background,
    this.pin = 0,
    required this.child,
  });

  /// 有向翻页进度（>0 下一页 / <0 上一页，见 [ReaderPageTurnReveal]）。
  final double progress;

  /// 视口尺寸（暴露带与页缘都按它算）。
  final Size viewport;

  /// 阅读底色：页缘色按明暗取（亮底压深、暗底提亮，夜间主题才看得见）。
  final Color background;

  /// 目标页原生位置需要补偿的位移（PageView 场景传 -原生 x；Stack 场景传 0）。
  final double pin;

  /// 目标页内容（整页）。
  final Widget child;

  /// 页缘阴影宽度（逻辑 px）：一条「硬边 + 柔化落影」的组合。
  static const double seamWidth = 40;

  /// 页缘色：亮底用 42% 黑、暗底用 30% 白（暗底压深等于看不见）。
  ///
  /// 这个强度是**实测校准**出来的：早先 20px / 20% 黑在 2560 宽全屏上只有
  /// 17% 的灰度差，缩放到正常观看距离几乎看不出来，用户仍会觉得「不是从
  /// 最左右侧开始翻」——页缘要够重，才能把「上面那张纸在动」传达出去。
  static Color seamColor(Color background, {double opacity = 1}) {
    final dark = background.computeLuminance() <= 0.25;
    return dark
        ? const Color(0xFFFFFFFF).withValues(alpha: 0.30 * opacity)
        : const Color(0xFF000000).withValues(alpha: 0.42 * opacity);
  }

  @override
  Widget build(BuildContext context) {
    final band = ReaderPageTurnReveal.incomingClip(progress, viewport);
    if (band.isEmpty) return const SizedBox.shrink();
    // 页缘淡入淡出：起翻/落位两端不硬闪一下（中段满强度）。
    final t = progress.abs().clamp(0.0, 1.0);
    final fade = math.min(1.0, math.min(8 * t, 8 * (1 - t)));
    final width = math.min(seamWidth, band.width);
    final next = progress > 0;
    return Transform.translate(
      // 钉在视口：抵消目标页原生的屏幕外摆位。
      offset: Offset(pin, 0),
      child: ClipRect(
        clipper: _RevealBandClipper(band),
        child: Stack(
          fit: StackFit.expand,
          children: [
            child,
            if (fade > 0)
              Positioned(
                // 接缝一侧：下一页的接缝在暴露带左边，上一页在右边。
                left: next ? band.left : band.right - width,
                top: 0,
                bottom: 0,
                width: width,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: next
                            ? Alignment.centerLeft
                            : Alignment.centerRight,
                        end: next
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        // 硬边（接缝处最重）→ 快速柔化 → 完全透明：像一张纸
                        // 压出的边影，而不是一条均匀的灰带。
                        colors: [
                          seamColor(background, opacity: fade),
                          seamColor(background, opacity: fade * 0.33),
                          seamColor(background, opacity: 0),
                        ],
                        stops: const [0, 0.16, 1],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 只显示给定矩形（视口坐标）的裁剪器：揭开式翻页里目标页的**暴露带**。
class _RevealBandClipper extends CustomClipper<Rect> {
  const _RevealBandClipper(this.band);

  final Rect band;

  @override
  Rect getClip(Size size) => band;

  @override
  bool shouldReclip(_RevealBandClipper oldClipper) => oldClipper.band != band;
}

/// 一次拖拽松手后的归宿。
enum ReaderPageTurnOutcome {
  /// 未过阈值：弹回原页。
  cancel,

  /// 过阈值且向左滑：翻到下一页。
  next,

  /// 过阈值且向右滑：翻到上一页。
  previous,
}

/// 分页翻页的**跟手模型**（纯逻辑，无 Widget 依赖）。
///
/// 约定：
/// - `dx` 为累计水平位移，**向右为正**（手指左滑 → dx 为负）；
/// - `progress` 为翻页进度：0 = 当前页在位，1 = 下一页完全就位，
///   -1 = 上一页完全就位；越界部分按 [ReaderPageTurnSpec.resistance] 衰减。
///   交接方式见 [ReaderPageTurnReveal]（当前页移开、目标页原地渐显）。
class ReaderPageTurnDrag {
  double _dx = 0;

  /// 累计水平位移（向右为正）。
  double get dx => _dx;

  /// 翻页进度（见类注释）。
  double progress(double viewportWidth) {
    if (viewportWidth <= 0) return 0;
    return -ReaderPageTurnSpec.resistedTravel(_dx, viewportWidth) /
        viewportWidth;
  }

  /// 重置（拖拽开始 / 翻页结束）。
  void reset() => _dx = 0;

  /// 累加一段位移。
  void update(double delta) => _dx += delta;

  /// 松手判定：按过阈值距离决定翻页方向。
  ReaderPageTurnOutcome decide(double viewportWidth) {
    final limit = ReaderPageTurnSpec.threshold(viewportWidth);
    if (_dx <= -limit) return ReaderPageTurnOutcome.next;
    if (_dx >= limit) return ReaderPageTurnOutcome.previous;
    return ReaderPageTurnOutcome.cancel;
  }
}

/// 边界回弹：翻页被首/末页挡住时的**统一反馈**。
///
/// 目标（docs/10 §4.4 §3.1）：能翻就翻，不能翻就**原地轻微回弹**，
/// 而不是无声吞掉——四种格式同一套反馈，由宿主统一播放。
///
/// 回弹曲线用半正弦（0 → 峰值 → 0），起止速度为 0，看起来像「顶住了
/// 又弹回来」而不是被弹飞。
class ReaderBoundaryBounce extends StatefulWidget {
  const ReaderBoundaryBounce({super.key, required this.child});

  final Widget child;

  @override
  State<ReaderBoundaryBounce> createState() => ReaderBoundaryBounceState();
}

class ReaderBoundaryBounceState extends State<ReaderBoundaryBounce>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: ReaderPageTurnSpec.duration,
  );

  /// 播放一次回弹。
  ///
  /// [direction] = -1 内容向左顶一下再回来（翻下一页被挡），
  /// +1 向右顶一下（翻上一页被挡）。
  void play(double direction) {
    if (direction == 0) return;
    _direction = direction;
    _controller
      ..value = 0
      ..forward();
  }

  double _direction = -1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = _controller.value;
        final offset =
            _direction * ReaderPageTurnSpec.overscroll * math.sin(math.pi * t);
        return Transform.translate(offset: Offset(offset, 0), child: child);
      },
      child: widget.child,
    );
  }
}
