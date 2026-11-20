/// 占位书正文按需下载的 UI 接线（FR-402，docs/04 §3 触发时机第 7 行 /
/// docs/04 §5.4）。
///
/// 三个入口（书库占位卡片点开 / 详情页"下载正文"按钮 / 阅读页占位态）
/// 全部汇聚到 [downloadPlaceholderBook]：
/// - 未配置同步账号 → 提示配置，不做任何同步动作（FR-405 no-op 语义）；
/// - 下载期间把字节进度写进 [bookDownloadStateProvider]，UI 在**书卡下方**
///   画进度条（下载提示不再由 snackbar 承载——snackbar 说不出"哪本书"、
///   也说不出"到哪一步"）；
/// - 失败 → **弹窗给出原因**（网络不可达 / 配额超额 / 凭据失效…），本地
///   `localPath` 保持为空，占位形态不丢（卡片仍带"仅云端"角标），再次
///   点开即重试；
/// - 成功 → 失效一次性详情 provider（books 列表/进度徽标走 drift watch
///   自动刷新）并返回成功结果。**调用方不得自动打开书籍**：下载与阅读
///   解耦，用户下完再决定看哪本。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/copy.dart';
import '../library/import/cover_generator.dart';
import '../library/library_providers.dart' show bookDetailProvider;
import 'download_progress.dart';
import 'sync_facade.dart';

/// 下载占位书正文（带 UI 反馈）。返回下载结果（含失败原因）。
Future<PlaceholderDownloadResult> downloadPlaceholderBook(
  BuildContext context,
  WidgetRef ref, {
  required String bookId,
  required String title,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final facade = ref.read(syncFacadeProvider);
  try {
    if (await facade.readConfig() == null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(kSyncNotConfiguredHint),
          duration: Duration(seconds: 5),
        ),
      );
      return const PlaceholderDownloadResult.failed(kSyncNotConfiguredHint);
    }
  } catch (_) {
    // 安全存储不可用（如无平台通道的测试环境）：按未配置处理。
    messenger.showSnackBar(
      const SnackBar(
        content: Text(kSyncNotConfiguredHint),
        duration: Duration(seconds: 5),
      ),
    );
    return const PlaceholderDownloadResult.failed(kSyncNotConfiguredHint);
  }

  // 防重入：同一本书已在下载中（进度条已在走）→ 不重复发起传输。
  if (ref.read(bookDownloadStateProvider).containsKey(bookId)) {
    return const PlaceholderDownloadResult.failed('本书正在下载中');
  }

  final notifier = ref.read(bookDownloadStateProvider.notifier);
  notifier.start(bookId);
  PlaceholderDownloadResult result;
  try {
    result = await facade.downloadPlaceholder(
      bookId,
      onProgress: (downloaded, total) =>
          notifier.update(bookId, downloaded, total),
    );
  } finally {
    // 成功/失败都收进度条（失败由弹窗说明原因）。
    notifier.finish(bookId);
  }

  if (result.ok) {
    // 书库刷新：占位 → 可读（详情/TOC 为一次性源需失效；列表走 drift watch）。
    ref.invalidate(bookDetailProvider);
    // 下载完成后补生成封面（云端书此前永远没有真实封面；app 层职责）。
    // 异步不阻塞调用方；失败静默（generateForBook 内部已兜），封面
    // 落地后 books 行更新经 drift watch 自动刷新。
    unawaited(ref.read(coverGeneratorProvider).generateForBook(bookId));
    return result;
  }

  // 失败：弹窗说明原因（**不等用户关闭**——调用方拿到结果即可返回，
  // 弹窗由 ScaffoldMessenger 之外的独立路由承载）。
  if (!context.mounted) return result;
  unawaited(_showDownloadFailure(context, title, result.failureText));
  return result;
}

/// 下载失败原因弹窗（FR-402：失败要说清为什么，别只丢一句"下载失败"）。
Future<void> _showDownloadFailure(
  BuildContext context,
  String title,
  String? reason,
) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('《$title》下载失败'),
      content: Text(reason ?? '下载失败，请稍后重试'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}
