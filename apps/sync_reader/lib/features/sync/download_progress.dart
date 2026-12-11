/// 占位书正文下载进度（进程级内存态；docs/04 §5.4）。
///
/// 用途：书卡下方 / 详情页 / 阅读页的下载进度条。下载入口有三个
/// （书库点开占位卡 / 详情页「下载正文」/ 阅读页占位态），全部经
/// `placeholder_download.dart` 汇聚，因此进度状态也集中在这里维护，
/// UI 侧只读。
///
/// 状态是**纯内存**的：进程重启即清空（下载本身会在下次点开时按
/// `.part` 续传，语义不变）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/design_tokens.dart';

/// 单书下载进度快照。
class BookDownloadState {
  const BookDownloadState({required this.downloadedBytes, this.totalBytes});

  /// 已落盘字节数（**含续传前已有的 `.part` 长度**）。
  final int downloadedBytes;

  /// 正文总字节数；未知（云端 meta 未带尺寸）时为 null。
  final int? totalBytes;

  /// 进度比例 0.0–1.0；总量未知（或为 0）时返回 null → UI 走不确定态。
  double? get percent {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (downloadedBytes / total).clamp(0.0, 1.0);
  }

  /// 进度文案：「下载中 42%」；总量未知时「下载中」。
  String get label {
    final p = percent;
    return p == null ? '下载中' : '下载中 ${(p * 100).round()}%';
  }

  /// 紧凑百分比文案：「42%」；总量未知时为空串（UI 走不确定态）。
  String get percentText {
    final p = percent;
    return p == null ? '' : '${(p * 100).round()}%';
  }
}

/// 全部在下载中的书：bookId → 进度（下载结束即移除）。
final bookDownloadStateProvider =
    NotifierProvider<BookDownloadStateNotifier, Map<String, BookDownloadState>>(
      BookDownloadStateNotifier.new,
    );

final class BookDownloadStateNotifier
    extends Notifier<Map<String, BookDownloadState>> {
  @override
  Map<String, BookDownloadState> build() => const <String, BookDownloadState>{};

  /// 节流阈值：百分比变化不足 1% 不写 state。
  ///
  /// 传输队列按**数据块**回调（一次下载可达数百次），每次写 state 都会
  /// 重建整张书库网格——必须节流，否则大文件下载时页面明显卡顿。
  static const double _minPercentDelta = 0.01;

  /// 总量未知时的字节节流阈值（64KB）：此时算不出百分比，按字节兜底。
  static const int _minBytesDeltaUnknownTotal = 64 * 1024;

  /// 开始下载（登记一条 0 进度的记录）。
  void start(String bookId) {
    state = <String, BookDownloadState>{
      ...state,
      bookId: const BookDownloadState(downloadedBytes: 0),
    };
  }

  /// 进度回调（来自传输层）：字节递进，必要时更新 state。
  void update(String bookId, int downloadedBytes, int? totalBytes) {
    final prev = state[bookId];
    if (prev == null) return; // 已结束（迟到的回调）→ 丢弃。
    final next = BookDownloadState(
      downloadedBytes: downloadedBytes,
      totalBytes: totalBytes,
    );
    if (!_shouldPublish(prev, next)) return;
    state = <String, BookDownloadState>{...state, bookId: next};
  }

  /// 下载结束（成功/失败）：移除该书的进度记录。
  void finish(String bookId) {
    if (!state.containsKey(bookId)) return;
    final next = <String, BookDownloadState>{...state};
    next.remove(bookId);
    state = next;
  }

  /// 是否值得为这次进度更新重建 UI。
  bool _shouldPublish(BookDownloadState prev, BookDownloadState next) {
    final prevPercent = prev.percent;
    final nextPercent = next.percent;
    if (prevPercent != null && nextPercent != null) {
      return (nextPercent - prevPercent).abs() >= _minPercentDelta;
    }
    // 总量未知：按字节节流。
    return (next.downloadedBytes - prev.downloadedBytes).abs() >=
        _minBytesDeltaUnknownTotal;
  }
}

/// 下载进度条（FR-402）：占位书下载中时出现在**书籍下方**。
///
/// 形态 = 3px 品牌色条 + 百分比文字；云端未给尺寸时（总量未知）百分比
/// 留空，只留条与「下载中」文案。
///
/// 刻意**不用不确定态动画**（`value: null`）：那种永续动画帧会让
/// `pumpAndSettle` 永不收敛（书库页加载态已因此踩过坑，见
/// `library_page.dart` 的"静态占位"注释）。
class DownloadProgressLine extends StatelessWidget {
  const DownloadProgressLine({
    super.key,
    required this.state,
    this.showLabel = true,
  });

  final BookDownloadState state;

  /// 是否在条右侧显示百分比（列表磁贴的百分比另有一处，故可关掉）。
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final t = context.appTokens;
    final percentText = state.percentText;
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.full),
            child: LinearProgressIndicator(
              value: state.percent ?? 0,
              minHeight: 3,
              backgroundColor: t.surface3,
              valueColor: AlwaysStoppedAnimation(t.brand),
            ),
          ),
        ),
        if (showLabel) ...[
          const SizedBox(width: AppSpacing.s2),
          Text(
            percentText.isEmpty ? '下载中' : percentText,
            style: t.tertiary.copyWith(fontSize: 11, color: t.text2),
          ),
        ],
      ],
    );
  }
}
