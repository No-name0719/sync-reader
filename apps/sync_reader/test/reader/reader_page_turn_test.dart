/// 分页翻页的**公共规格**（v1.0.0 / docs/10 §4.4）。
///
/// 四种格式（txt / epub / md / pdf）的分页翻页必须用同一套时长、缓动、
/// 阈值与阻尼——「换一本书像换了个阅读器」是本轮要消灭的体验分裂。
///
/// 本文件钉死这些数字与判定规则：任何格式私自改参数、或公共规格被改动，
/// 这里的用例都会红。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_reader/features/reader/reader_page_turn.dart';

void main() {
  group('公共规格常量（全格式唯一来源）', () {
    test('时长 340ms / 缓动 easeOutCubic', () {
      // v1.1.0：280ms → 340ms（揭开式只有当前页在动，同样的时长显得偏急）。
      expect(ReaderPageTurnSpec.duration, const Duration(milliseconds: 340));
      expect(ReaderPageTurnSpec.curve, Curves.easeOutCubic);
    });

    test('过阈值距离：视口宽的 25%，夹在 56–120px', () {
      expect(ReaderPageTurnSpec.threshold(390), closeTo(97.5, 0.01));
      expect(ReaderPageTurnSpec.threshold(200), 56, reason: '窄视口用下限（比例太小难翻）');
      expect(ReaderPageTurnSpec.threshold(1440), 120, reason: '宽视口用上限（比例太大难翻）');
    });

    test('边界回弹幅度 24px / 越界阻尼 0.4', () {
      expect(ReaderPageTurnSpec.overscroll, 24);
      expect(ReaderPageTurnSpec.resistance, 0.4);
    });
  });

  group('越界阻尼', () {
    test('视口内的位移 1:1（跟手，不缩放）', () {
      expect(ReaderPageTurnSpec.resistedTravel(-100, 400), -100);
      expect(ReaderPageTurnSpec.resistedTravel(100, 400), 100);
    });

    test('越界位移被阻尼并封顶（拖过头也只多走一点点）', () {
      final travel = ReaderPageTurnSpec.resistedTravel(-1000, 400);
      expect(
        travel.abs(),
        lessThanOrEqualTo(400 + ReaderPageTurnSpec.overscroll),
        reason: '越界位移封顶',
      );
      expect(travel.abs(), greaterThan(400), reason: '越界仍要有可见的位移（能看出顶住了）');
      expect(
        travel,
        greaterThanOrEqualTo(-400 - ReaderPageTurnSpec.overscroll),
        reason: '不得越过封顶值',
      );
    });

    test('视口宽为 0 时不产生位移（布局未就绪不炸）', () {
      expect(ReaderPageTurnSpec.resistedTravel(-100, 0), 0);
    });
  });

  group('跟手拖拽判定', () {
    test('progress：位移 1:1 映射到翻页进度（左滑为正 = 下一页）', () {
      final drag = ReaderPageTurnDrag()..update(-100);
      expect(
        drag.progress(400),
        closeTo(0.25, 1e-9),
        reason: '左滑 100px / 视口 400px = 0.25 页',
      );
      final back = ReaderPageTurnDrag()..update(100);
      expect(back.progress(400), closeTo(-0.25, 1e-9), reason: '右滑 = 上一页');
    });

    test('未过阈值 → 取消（弹回原页）', () {
      final drag = ReaderPageTurnDrag()..update(-50);
      expect(
        drag.decide(400),
        ReaderPageTurnOutcome.cancel,
        reason: '50px < 阈值 100px（400×25%）',
      );
    });

    test('左滑过阈值 → 下一页', () {
      final drag = ReaderPageTurnDrag()..update(-150);
      expect(drag.decide(400), ReaderPageTurnOutcome.next);
    });

    test('右滑过阈值 → 上一页', () {
      final drag = ReaderPageTurnDrag()..update(150);
      expect(drag.decide(400), ReaderPageTurnOutcome.previous);
    });

    test('累积位移：多次 move 累加到同一判定里', () {
      final drag = ReaderPageTurnDrag()
        ..update(-60)
        ..update(-60);
      expect(drag.dx, -120);
      expect(drag.decide(400), ReaderPageTurnOutcome.next);
    });

    test('reset 后从零重新跟手', () {
      final drag = ReaderPageTurnDrag()..update(-300);
      drag.reset();
      expect(drag.dx, 0);
      expect(drag.progress(400), 0);
      expect(drag.decide(400), ReaderPageTurnOutcome.cancel);
    });
  });

  // —— v1.1.0：揭开式交接的几何（docs/10 §4.4）——
  group('揭开式翻页几何（当前页移开、目标页钉在下面）', () {
    const viewport = Size(400, 600);

    test('当前页：下一页向左走、上一页向右走，位移 = 进度 × 视口宽', () {
      expect(
        ReaderPageTurnReveal.outgoingOffset(0.25, 400),
        const Offset(-100, 0),
        reason: '翻到 1/4 页：当前页左移 100px',
      );
      expect(
        ReaderPageTurnReveal.outgoingOffset(-0.25, 400),
        const Offset(100, 0),
        reason: '回翻 1/4 页：当前页右移 100px',
      );
      expect(ReaderPageTurnReveal.outgoingOffset(0, 400), Offset.zero);
    });

    test('目标页：钉在视口（补偿后位移为 0），不是跟着推入', () {
      // PageView 把目标页摆在屏幕外：下一页在 (1-s)·宽、上一页在 -(1+s)·宽。
      expect(ReaderPageTurnReveal.incomingPin(0.25, 400), -300);
      expect(ReaderPageTurnReveal.incomingPin(1, 400), 0);
      expect(ReaderPageTurnReveal.incomingPin(-0.25, 400), 300);
      expect(ReaderPageTurnReveal.incomingPin(-1, 400), 0);
    });

    test('暴露带：下一页贴右边、上一页贴左边，宽度 = |进度| × 视口宽', () {
      // 下一页：当前页往左走，目标页从右边缘开始露出来。
      expect(
        ReaderPageTurnReveal.incomingClip(0.25, viewport),
        const Rect.fromLTWH(300, 0, 100, 600),
      );
      // 上一页：当前页往右走，目标页从左边缘开始露出来。
      expect(
        ReaderPageTurnReveal.incomingClip(-0.25, viewport),
        const Rect.fromLTWH(0, 0, 100, 600),
      );
      // 完全就位 = 整屏。
      expect(
        ReaderPageTurnReveal.incomingClip(1, viewport),
        const Rect.fromLTWH(0, 0, 400, 600),
      );
      // 静止态 = 不露（目标页完全被当前页盖住）。
      expect(ReaderPageTurnReveal.incomingClip(0, viewport).width, 0);
    });

    test('越界（阻尼拖过头）按视口裁掉，不会裁出屏幕外', () {
      final over = ReaderPageTurnReveal.incomingClip(1.5, viewport);
      expect(over, const Rect.fromLTWH(0, 0, 400, 600));
      final under = ReaderPageTurnReveal.incomingClip(-1.5, viewport);
      expect(under, const Rect.fromLTWH(0, 0, 400, 600));
    });

    test('当前页可见区域与暴露带互补：拼起来正好是一屏', () {
      for (final progress in [0.1, 0.4, 0.75, 1.0]) {
        final dx = ReaderPageTurnReveal.outgoingOffset(progress, 400).dx;
        final band = ReaderPageTurnReveal.incomingClip(progress, viewport);
        expect(
          dx + 400,
          closeTo(band.left, 1e-9),
          reason: '当前页右缘必须正好接上暴露带左缘（中间不许露底色或叠字）',
        );
      }
      for (final progress in [-0.1, -0.4, -0.75, -1.0]) {
        final dx = ReaderPageTurnReveal.outgoingOffset(progress, 400).dx;
        final band = ReaderPageTurnReveal.incomingClip(progress, viewport);
        expect(dx, closeTo(band.right, 1e-9), reason: '回翻同理：左缘接上暴露带右缘');
      }
    });
  });

  // —— v1.1.0：页缘（「翻页从最左右侧开始」的可见性保证）——
  group('页缘阴影（ReaderRevealPage）', () {
    const viewport = Size(400, 600);
    const paper = Color(0xFFFFFDF7);
    const ink = Color(0xFF121212);

    test('页缘色随底色明暗翻转（暗底不能压深，否则看不见）', () {
      final light = ReaderRevealPage.seamColor(paper);
      expect(light.a, greaterThan(0));
      expect(light.r, lessThan(0.2), reason: '亮底用深色页缘');
      final dark = ReaderRevealPage.seamColor(ink);
      expect(dark.r, greaterThan(0.9), reason: '暗底用浅色页缘');
    });

    testWidgets('下一页的页缘贴着暴露带的右边、上一页贴着左边', (tester) async {
      Future<Rect?> seam(double progress) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: ReaderRevealPage(
              progress: progress,
              viewport: viewport,
              background: paper,
              child: const ColoredBox(color: paper),
            ),
          ),
        );
        final finder = find.byType(DecoratedBox);
        if (finder.evaluate().isEmpty) return null;
        return tester.getRect(finder);
      }

      await tester.binding.setSurfaceSize(viewport);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 下一页：暴露带 = [300,400) → 页缘压在这条带的最左边（=接缝）。
      final next = await seam(0.25);
      expect(next, isNotNull);
      expect(next!.left, closeTo(300, 0.5), reason: '页缘必须画在接缝上');
      expect(next.width, closeTo(ReaderRevealPage.seamWidth, 0.5));

      // 上一页：暴露带 = [0,100) → 页缘贴在带的右边（=接缝）。
      final prev = await seam(-0.25);
      expect(prev, isNotNull);
      expect(prev!.right, closeTo(100, 0.5), reason: '回翻时接缝在暴露带右边，页缘跟着贴在右边');

      // 静止态：没有目标页，也就不画页缘。
      expect(await seam(0), isNull);
    });
  });
}
