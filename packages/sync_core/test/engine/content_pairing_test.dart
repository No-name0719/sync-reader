/// 正文与 meta **成对提交**（docs/04 §5.3，FR-402 上传侧）。
///
/// 回归的缺陷：早期实现是"批量推 meta → 再统一传正文"。正文传输失败时
/// baseRev 已提交 → 下一轮 diff 判 inSync → 正文永远不再补传 → 云端停在
/// "有 meta 无正文"，他端拉到的占位书必然下载失败（404 → Corruption）。
///
/// 现在逐本提交：PUT meta → 立即传正文 → **两者都成功才提交 baseRev**。
/// 正文失败则不提交 baseRev，下一轮 diff 走 conflictMerge → 合并重推 →
/// 补传正文（幂等）。
library;

import 'dart:io';

import 'package:sync_core/sync_core.dart';
import 'package:test/test.dart';

import '../support/fixtures.dart';
import '../support/flaky_adapter.dart';

void main() {
  late Directory tempDir;
  late InMemoryAdapter memory;
  late FlakyAdapter adapter;
  late InMemorySyncStore store;
  late InMemoryLocalLibrary library;
  late TransferQueue transfer;
  late SyncEngine engine;

  const backendKey = 'webdav';
  const deviceId = '01DEVLOCAL00000000';
  const deviceName = 'LocalTest';

  /// 导入一本书（含正文文件）。
  Future<void> importBook(String bookId, {List<int>? bytes}) async {
    final content = bytes ?? [1, 2, 3];
    final (file, hash) = await writeTempContent(
      tempDir,
      '$bookId.src',
      content,
    );
    await library.importLocalBook(
      bookId: bookId,
      title: '书$bookId',
      format: 'txt',
      contentHash: hash,
      sizeBytes: content.length,
      sourceFile: file,
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sync_core_pairing');
    addTearDown(() => tempDir.delete(recursive: true));
    memory = InMemoryAdapter();
    await memory.connect(
      const BackendConfig(kind: BackendKind.webdav, baseUrl: 'memory://'),
    );
    adapter = FlakyAdapter(memory);
    store = InMemorySyncStore();
    library = InMemoryLocalLibrary(tempDir);
    transfer = TransferQueue(
      adapter: adapter,
      retryPolicy: const RetryPolicy(maxNetworkAttempts: 1),
      delay: (_) async {},
    );
    engine = SyncEngine(
      adapter: adapter,
      store: store,
      library: library,
      transfer: transfer,
      now: () => t0,
      identity: () async => (deviceId: deviceId, deviceName: deviceName),
      backendKey: backendKey,
    );
  });

  group('多本新书上架：逐本 meta + 正文成对提交', () {
    test('两本新书：每本 meta 与正文成对出现（meta 上云时正文紧随其后）', () async {
      await importBook(bookIdOf(1));
      await importBook(bookIdOf(2));

      final report = await engine.fullSync();
      expect(report.success, isTrue, reason: '${report.results}');

      // 两本都完整上云：meta + 正文都在。
      for (final id in [bookIdOf(1), bookIdOf(2)]) {
        expect(memory.metas[id], isNotNull, reason: 'meta 已上云：$id');
        expect(memory.contentOf(id), isNotEmpty, reason: '正文已上云：$id');
      }
      // 本地 baseRev 与云端一致（成对提交后才提交）。
      for (final id in [bookIdOf(1), bookIdOf(2)]) {
        final state = await store.syncState(id, backendKey);
        final cloud = BookMeta.fromJsonString(memory.metas[id]!);
        expect(state?.baseRev, cloud.rev, reason: 'baseRev 与云端一致：$id');
      }
    });

    test('正文上传失败 → 不提交 baseRev → 下一轮自动补传（不留残缺状态）', () async {
      await importBook(bookIdOf(1));
      await importBook(bookIdOf(2));

      // 第 1 本正文上传失败（网络类，立即放弃），第 2 本正常。
      adapter.uploadFailures.add(() => const BackendRequestException('断网'));

      final report = await engine.fullSync();
      expect(report.success, isFalse);
      final failed = report.results.where((r) => !r.ok).toList();
      expect(failed, hasLength(1));
      expect(failed.single.bookId, bookIdOf(1));

      // 关键：失败的那本**没有**提交 baseRev（本地仍是"未推送"），
      // 否则下一轮 diff 会判 inSync、正文永远不再补传。
      final state1 = await store.syncState(bookIdOf(1), backendKey);
      expect(state1?.baseRev, isNull, reason: '正文没上云 → 不提交 baseRev');
      // 成功的那本正常提交。
      final state2 = await store.syncState(bookIdOf(2), backendKey);
      expect(state2?.baseRev, isNotNull);

      // 下一轮：失败的那本走 conflictMerge → 补传正文 → 收敛。
      final report2 = await engine.fullSync();
      expect(report2.success, isTrue, reason: '${report2.results}');
      expect(memory.contentOf(bookIdOf(1)), isNotEmpty, reason: '正文已补传');
      final state1b = await store.syncState(bookIdOf(1), backendKey);
      final cloud1 = BookMeta.fromJsonString(memory.metas[bookIdOf(1)]!);
      expect(state1b?.baseRev, cloud1.rev, reason: '补传成功后提交 baseRev');
    });

    test('补传成功后的下一轮：判 inSync，不再重复上传正文', () async {
      await importBook(bookIdOf(1));
      adapter.uploadFailures.add(() => const BackendRequestException('断网'));
      await engine.fullSync();
      await engine.fullSync(); // 补传成功

      final uploads = adapter.uploadAttempts;
      final report = await engine.fullSync();
      expect(report.decisions[bookIdOf(1)], SyncDecision.inSync);
      expect(adapter.uploadAttempts, uploads, reason: '正文不重复上传');
    });
  });

  group('下载侧：云端缺正文的书可被识别', () {
    test('meta 在云端、正文缺失 → 下载报 RemoteContentMissing（可提示到上传端重传）', () async {
      await importBook(bookIdOf(1));
      await engine.fullSync();

      // 模拟"云端有 meta、正文文件没了"（其它设备上的坏占位书）：
      // 删云端正文 + 删本地正文 → 本地成为占位书。
      memory.books.removeWhere((name, _) => name.startsWith(bookIdOf(1)));
      final localPath = await library.localContentPath(bookIdOf(1));
      if (localPath != null) {
        final f = File(localPath);
        if (f.existsSync()) await f.delete();
      }
      final cloudMeta = BookMeta.fromJsonString(memory.metas[bookIdOf(1)]!);
      await library.applyRemoteMeta(cloudMeta); // 重算本地视图（正文已不在）

      await expectLater(
        engine.downloadContent(bookIdOf(1)),
        throwsA(isA<RemoteContentMissing>()),
      );
    });
  });
}
