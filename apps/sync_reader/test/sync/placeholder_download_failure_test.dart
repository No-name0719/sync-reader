/// 占位书下载失败 → **弹窗说明原因**（FR-402）。
///
/// 用例：本地有占位书行、云端正文缺失（404）→ 下载失败 → 弹窗标题带书名、
/// 正文是分类原因文案（"文件损坏，该书已跳过同步"），而不是笼统的
/// "下载失败"；失败后占位形态保留（localPath 仍为空）。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_reader/app/providers.dart';
import 'package:sync_reader/data/db/app_database.dart';
import 'package:sync_reader/data/files/book_file_store.dart';
import 'package:sync_reader/data/secure/secure_credential_store.dart';
import 'package:sync_reader/features/sync/placeholder_download.dart';
import 'package:sync_reader/features/sync/sync_facade.dart';

void main() {
  testWidgets('下载失败：弹窗给出具体原因，占位形态保留', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.customSelect('SELECT 1').getSingle();
    addTearDown(db.close);
    final tmp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('placeholder_fail'),
    );
    final dir = tmp!;
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });

    // 已配置凭据（否则走"未配置"分支，不是本用例要验的失败原因）。
    final creds = InMemoryCredentialStore();
    await creds.save(SecureKeys.webdavAccount, 'u');
    await creds.save(SecureKeys.webdavPassword, 'p');

    // 占位书行（本地无正文）。
    await db.booksDao.upsertCompanion(
      BooksCompanion.insert(
        bookId: 'B1',
        title: '测试书',
        author: const Value(''),
        format: 'txt',
        fileName: 'B1.txt',
        contentHash: 'sha256:deadbeef',
        sizeBytes: 10,
        tocFingerprint: 'tfp:0',
        addedAt: 1000,
        localPath: const Value(null),
      ),
    );

    BuildContext? hostContext;
    WidgetRef? hostRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          secureCredentialStoreProvider.overrideWithValue(creds),
          bookFileStoreProvider.overrideWith((ref) async => BookFileStore(dir)),
          // 内存适配器但**不预置正文** → 云端取正文 404 → Corruption。
          syncAdapterProvider.overrideWithValue(
            const InMemorySyncAdapterProvider(),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                hostContext = context;
                hostRef = ref;
                return const Center(child: Text('host'));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 下载在 fake 区内发起（真实文件 IO 需要 runAsync 让出真实事件循环 +
    // 随后的 pump 推进假时钟才会回调），因此**不直接 await**：把结果挂到
    // 变量上，循环推进直到结果回来。
    PlaceholderDownloadResult? result;
    unawaited(
      downloadPlaceholderBook(
        hostContext!,
        hostRef!,
        bookId: 'B1',
        title: '测试书',
      ).then((r) => result = r),
    );
    for (var i = 0; i < 20 && result == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }
    await tester.pumpAndSettle();

    // 结果带失败原因。
    expect(result, isNotNull, reason: '下载应已失败返回');
    final res = result!;
    expect(res.ok, isFalse);
    expect(res.failureText, isNotNull);
    // 弹窗给出原因（标题带书名 + 正文是分类原因）。
    expect(find.text('《测试书》下载失败'), findsOneWidget);
    expect(find.text(res.failureText!), findsOneWidget);
    // 失败不丢占位（localPath 仍为空，可重试）。
    final row = await db.booksDao.getById('B1');
    expect(row!.localPath, isNull);
  });
}
