/// epub 分页视图的**揭开式翻页**回归（v1.5.0 / docs/10 §4.4）。
///
/// 双窗口交接：槽 A = 当前页，槽 B = 目标页（复制渲染）。v1.4.4 是「推移」——
/// 目标页自一侧被推进来；v1.5.0 改为「揭开」——当前页向一侧移开，目标页
/// **钉在视口原位不动**，只画当前页让出的那条暴露带。
///
/// 本文件钉死两条：
/// 1. **目标页钉住**：翻页途中目标页的块仍停在正常位置（不是被摆到屏幕外再
///    推进来）；
/// 2. **当前页按进度移开**：位移 = 翻页进度 × 视口宽。
library;

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_reader/features/reader/contract/book_file.dart';
import 'package:sync_reader/features/reader/contract/progress_anchor.dart';
import 'package:sync_reader/features/reader/contract/reader_settings.dart';
import 'package:sync_reader/features/reader/formats/epub/epub_format_handler.dart';
import 'package:sync_reader/features/reader/formats/epub/epub_renderer.dart';
import 'package:sync_reader/features/reader/reader_page_turn.dart';

import '../../library/fake_handler.dart' show tinyPng;
import '../../library/support/rich_minimal_epub.dart';

Future<BookFile> _writeEpubBook() async {
  final dir = await Directory.systemTemp.createTemp('sync_reader_epub_reveal');
  addTearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不阻塞测试
    }
  });
  final file = File('${dir.path}${Platform.pathSeparator}揭开书.epub');
  await file.writeAsBytes(buildRichMinimalEpub(coverBytes: tinyPng));
  return BookFile.fromPath(file.path);
}

Future<EpubRenderer> _openRenderer(BookFile bf) async =>
    (await EpubFormatHandler().createRenderer(
      bf,
      ReaderSettings.defaults.copyWith(pageMode: ReaderPageMode.page),
      ProgressAnchor.empty,
    )) as EpubRenderer;

/// 推入页的复制块（key 形如 `epub-incoming-3`）。
final Finder _incomingBlocks = find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('epub-incoming-'),
);

Future<void> _pumpReader(WidgetTester tester, EpubRenderer renderer) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) => renderer.buildView(context)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('翻页途中：目标页钉在视口原位（不随推移被摆到屏幕外）', (tester) async {
    final bf = (await tester.runAsync(_writeEpubBook))!;
    final renderer = (await tester.runAsync(() => _openRenderer(bf)))!;
    addTearDown(renderer.dispose);
    await _pumpReader(tester, renderer);

    // 测试面 800×600、边距 16 → 正文列 720 居中，正文块左缘 = 40。
    const contentLeft = 40.0;
    final gesture = await tester.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveBy(const Offset(-100, 0));
    await tester.pump();

    // 进度 100/800 = 0.125：当前页左移 100px。
    expect(
      tester.getTopLeft(find.byType(ListView)).dx,
      closeTo(-100, 1),
      reason: '当前页按翻页进度 1:1 移开',
    );

    // 目标页（推入页窗口）钉在 0，块仍在正文列位置 40。
    expect(_incomingBlocks, findsWidgets, reason: '翻页途中应已建出目标页窗口');
    expect(
      tester.getTopLeft(_incomingBlocks.first).dx,
      closeTo(contentLeft, 1),
      reason: '目标页必须钉在视口原位；被摆到 (1-进度)×视口宽 就是推移而不是揭开',
    );

    // v1.5.1：目标页外面套的是揭开式容器（暴露带裁剪 + 页缘阴影）。
    final reveal = tester.widget<ReaderRevealPage>(
      find.byType(ReaderRevealPage),
    );
    expect(
      reveal.progress,
      closeTo(0.125, 0.01),
      reason: '100/800 = 0.125 行程，与拖拽 1:1',
    );
    expect(
      ReaderPageTurnReveal.incomingClip(reveal.progress, reveal.viewport).width,
      closeTo(100, 1),
      reason: '暴露带宽度必须跟行程一致（模型与视图同源）',
    );

    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      find.byType(ReaderRevealPage),
      findsNothing,
      reason: '收尾后目标页窗口撤掉，回到普通页',
    );
    await tester.pump(const Duration(seconds: 7)); // 排空进度节流定时器
  });
}
