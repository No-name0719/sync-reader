/// txt 分页视图的**揭开式翻页**回归（v1.5.0 / docs/10 §4.4）。
///
/// 用户诉求（原话）：「上一页/下一页往两侧移开，实际需要到达的页就直接放在
/// 下面，通过翻页逐渐显示出来」。也就是说交接的两页**不能一起平移**（推移，
/// v1.4.4 的实现）：当前页向一侧移开，**目标页钉在视口原位**，由当前页让出的
/// 那条暴露带把目标页一点点露出来。
///
/// 本文件钉死三条：
/// 1. **目标页钉住**：翻页途中目标页的正文仍停在「正常一页」的位置，而不是
///    被 PageView 摆到屏幕外（推移的 712px 位置必须不存在）；
/// 2. **当前页移开**：当前页正文整体平移 = 翻页进度 × 视口宽；
/// 3. **手势中途反向不跳字**：同一次拖拽里先左后右，页对锁定不变——退回时
///    目标页仍然钉在原位，当前页滑回来盖住它（而不是当场换页对）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_reader/features/reader/contract/book_file.dart';
import 'package:sync_reader/features/reader/contract/progress_anchor.dart';
import 'package:sync_reader/features/reader/contract/reader_settings.dart';
import 'package:sync_reader/features/reader/formats/txt/txt_format_handler.dart';
import 'package:sync_reader/features/reader/formats/txt/txt_paginator.dart';
import 'package:sync_reader/features/reader/formats/txt/txt_renderer.dart';
import 'package:sync_reader/features/reader/reader_page_turn.dart';

/// 多页正文：首页之后还有若干页，才有「下一页」可翻。
final String bookText =
    '第一章 开端\n${'甲' * 2000}\n'
    '第二章 发展\n${'乙' * 2000}\n';

Future<BookFile> _writeBook() async {
  final dir = await Directory.systemTemp.createTemp('sync_reader_txt_reveal');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不阻塞测试
    }
  });
  final file = File('${dir.path}${Platform.pathSeparator}揭开书.txt');
  await file.writeAsBytes(Uint8List.fromList(utf8.encode(bookText)));
  return BookFile.fromPath(file.path);
}

Future<TxtRenderer> _pumpPageMode(WidgetTester tester) async {
  final bf = (await tester.runAsync(_writeBook))!;
  final renderer =
      (await tester.runAsync(
            () => TxtFormatHandler().createRenderer(
              bf,
              ReaderSettings.defaults.copyWith(pageMode: ReaderPageMode.page),
              ProgressAnchor.empty,
            ),
          ))!
          as TxtRenderer;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) => renderer.buildView(context)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return renderer;
}

/// 页项正文（`Text.rich`）在屏幕上的左缘，按树序（= 页序）收集。
List<double> _pageTextLefts(WidgetTester tester) {
  final finder = find.descendant(
    of: find.byType(PageView),
    matching: find.byType(Text),
  );
  return [
    for (var i = 0; i < finder.evaluate().length; i++)
      tester.getTopLeft(finder.at(i)).dx,
  ];
}

/// 是否存在落在 [target] ±4px 的正文左缘。
bool _hasLeftNear(List<double> lefts, double target) =>
    lefts.any((x) => (x - target).abs() <= 4);

void main() {
  setUpAll(() {
    // FakeAsync 环境（isolate 消息不可达）：分页同步化，保证面板可完成加载。
    TxtPaginator.debugSyncPagination = true;
  });

  tearDownAll(() {
    TxtPaginator.debugSyncPagination = false;
  });

  testWidgets('翻页途中：当前页移开、目标页钉在视口原位（不是一起推移）', (tester) async {
    final renderer = await _pumpPageMode(tester);
    addTearDown(renderer.dispose);

    // 测试面 800×600、边距 16 → 正文列 720 居中，正常页的正文左缘 = 40。
    const pageLeft = 40.0;
    final before = _pageTextLefts(tester);
    expect(_hasLeftNear(before, pageLeft), isTrue, reason: '静止态：当前页正文在正常位置');

    // 左滑 128px（16% 屏宽，未过阈值）：只跟手，不翻页。
    final gesture = await tester.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveBy(const Offset(-128, 0));
    await tester.pump();

    final during = _pageTextLefts(tester);
    expect(
      _hasLeftNear(during, pageLeft - 128),
      isTrue,
      reason: '当前页必须整体左移 128px（1:1 跟手）',
    );
    expect(
      _hasLeftNear(during, pageLeft),
      isTrue,
      reason: '目标页必须**钉在视口原位**（正文仍在正常页位置）',
    );
    expect(
      _hasLeftNear(during, 800 - 128 + pageLeft),
      isFalse,
      reason: '目标页不得跟着 PageView 被摆到屏幕外（那是推移，不是揭开）',
    );
    // v1.5.1：目标页带页缘阴影——否则正文列只有中间 720、两侧等宽页边里
    // 接缝空走，全屏时前半段动画看起来「没动」。
    expect(
      find.byType(ReaderRevealPage),
      findsOneWidget,
      reason: '翻页途中应挂上揭开式的目标页（含页缘）',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      _hasLeftNear(_pageTextLefts(tester), pageLeft),
      isTrue,
      reason: '未过阈值：收回原页，正文回到正常位置',
    );
    expect(find.byType(ReaderRevealPage), findsNothing, reason: '静止态不再挂目标页');
  });

  testWidgets('同一次拖拽中反向：页对锁定，目标页仍钉住、当前页滑回来盖上', (tester) async {
    final renderer = await _pumpPageMode(tester);
    addTearDown(renderer.dispose);

    const pageLeft = 40.0;
    final gesture = await tester.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveBy(const Offset(-128, 0));
    await tester.pump();

    // 反向拖回 100px：进度只剩 28px，仍在同一对页内。
    await gesture.moveBy(const Offset(100, 0));
    await tester.pump();

    final lefts = _pageTextLefts(tester);
    expect(
      _hasLeftNear(lefts, pageLeft - 28),
      isTrue,
      reason: '当前页滑回到只剩 28px 位移（连续，不跳）',
    );
    expect(
      _hasLeftNear(lefts, pageLeft),
      isTrue,
      reason: '目标页全程钉在视口原位（反向不换页对，否则会当场跳字）',
    );
    expect(
      _hasLeftNear(lefts, 28 + pageLeft),
      isFalse,
      reason: '反向时目标页不得突然变成「当前页」被推着走',
    );

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('翻页完成后：落位是整页（静止态完全交给 PageView）', (tester) async {
    final renderer = await _pumpPageMode(tester);
    addTearDown(renderer.dispose);

    const pageLeft = 40.0;
    final before = renderer.currentPageInfo;

    expect(await renderer.nextPage(), isTrue, reason: '触摸/键盘翻页应能前进');
    await tester.pumpAndSettle();

    final after = renderer.currentPageInfo;
    expect(after, isNotNull);
    expect(after!.$1, before!.$1 + 1, reason: '翻一页后页码 +1');
    expect(
      _hasLeftNear(_pageTextLefts(tester), pageLeft),
      isTrue,
      reason: '落位后正文回到正常页位置（没有残留位移）',
    );
  });
}
