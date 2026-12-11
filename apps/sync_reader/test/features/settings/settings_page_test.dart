/// 设置页（A15）widget 测试：四区渲染、accent/外观模式即时生效、
/// 持久化落库与「重启」读回、阅读默认值编辑、清理缓存流程。
///
/// 存储/清理的真实文件 IO 在 fakeAsync 区无法完成：
/// - 统计经 `storageUsageProvider.overrideWith` 注入固定值（真实计算逻辑
///   由 storage_usage_test 用临时目录单测覆盖）；
/// - 清理动作经 `tmpCacheCleanerProvider.overrideWithValue` 注入假动作。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sync_reader/app/app_preferences.dart';
import 'package:sync_reader/app/providers.dart';
import 'package:sync_reader/core/design_tokens.dart';
import 'package:sync_reader/core/version.dart';
import 'package:sync_reader/data/db/app_database.dart';
import 'package:sync_reader/data/files/book_file_store.dart';
import 'package:sync_reader/features/reader/contract/reader_settings.dart';
import 'package:sync_reader/features/reader/contract/reader_settings_repository.dart';
import 'package:sync_reader/features/settings/settings_page.dart';
import 'package:sync_reader/features/settings/storage_usage.dart';
import 'package:sync_reader/shared/segment_row.dart';

/// 主题探针：跟随 accent / 外观模式 provider 的 MaterialApp（复现 app.dart
/// 的装配；设置页直接作 home，测试从页面元素读当前主题令牌）。
class _ThemeProbe extends ConsumerWidget {
  const _ThemeProbe({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accent = ref.watch(appAccentProvider);
    final mode = ref.watch(appThemeModeProvider);
    return MaterialApp(
      theme: AppTheme.light(accent),
      darkTheme: AppTheme.dark(accent),
      themeMode: mode,
      home: child,
    );
  }
}

void main() {
  late AppDatabase db;
  Directory? tmp;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.customSelect('SELECT 1').getSingle();
  });

  tearDown(() async {
    if (tmp != null && tmp!.existsSync()) {
      await tmp!.delete(recursive: true);
      tmp = null;
    }
  });

  /// 建 tmp 目录（需要真实路径的用例才调用）。
  Future<void> makeTmp(WidgetTester tester) async {
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('settings_page_test');
      await BookFileStore(tmp!).ensureLayout();
    });
  }

  /// 卸载 widget 树并排空 drift 定时器（不关库；重启模拟用）。
  Future<void> unloadOnly(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 60));
  }

  /// 收尾：卸载后关闭库（残留 drift 定时器不排空会让测试级联挂起）。
  Future<void> shutdown(WidgetTester tester) async {
    await unloadOnly(tester);
    await tester.runAsync(() async => db.close());
  }

  Future<void> pumpSettings(
    WidgetTester tester, {
    bool withHydration = false,
    Future<void> Function()? cleaner,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          if (tmp != null)
            bookFileStoreProvider.overrideWith(
              (ref) async => BookFileStore(tmp!),
            ),
          // 统计注入固定值：fakeAsync 区不能做真实目录遍历。
          storageUsageProvider.overrideWith(
            (ref) => const StorageUsage(
              booksBytes: 1024,
              coversBytes: 2048,
              tmpBytes: 4096,
            ),
          ),
          if (cleaner != null)
            tmpCacheCleanerProvider.overrideWithValue(cleaner),
        ],
        child: withHydration
            ? AppPreferencesHydrator(
                child: _ThemeProbe(child: const SettingsPage()),
              )
            : _ThemeProbe(child: const SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  AppDesignTokens tokensOf(WidgetTester tester, String label) =>
      Theme.of(tester.element(find.text(label))).extension<AppDesignTokens>()!;

  /// 在指定分段控件里点某个选项（同一页多处出现相同文案，必须限界）。
  Future<void> tapSegment(
    WidgetTester tester,
    Key buttonKey,
    String label,
  ) async {
    await tester.tap(
      find.descendant(of: find.byKey(buttonKey), matching: find.text(label)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('四区卡片与关于信息渲染（外观/阅读/存储/关于）', (tester) async {
    await pumpSettings(tester);
    addTearDown(() => shutdown(tester));
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('阅读'), findsOneWidget);
    expect(find.text('存储'), findsOneWidget);
    expect(find.text('关于'), findsOneWidget);
    // 关于区：版本号与声明。
    expect(find.text('版本 $appVersion · MIT 开源许可 · 无账号 · 无遥测'), findsOneWidget);
    // 存储区：注入的统计值（1024/2048/4096 字节）。
    expect(find.text('books 目录 · 1.00 KB'), findsOneWidget);
    expect(find.text('covers 目录 · 2.00 KB'), findsOneWidget);
    expect(find.text('tmp 目录 · 4.00 KB'), findsOneWidget);
  });

  testWidgets('三套 accent 切换即时生效并落库 app.accent', (tester) async {
    await pumpSettings(tester);
    addTearDown(() => shutdown(tester));

    // 切到青瓷：主题令牌 accent 跟随。
    await tester.tap(find.text('青瓷'));
    await tester.pumpAndSettle();
    expect(tokensOf(tester, '外观').accent, AppAccent.teal);

    // 切到墨绿。
    await tester.tap(find.text('墨绿'));
    await tester.pumpAndSettle();
    expect(tokensOf(tester, '外观').accent, AppAccent.ink);

    // 落库：app_settings 表有 app.accent = ink。
    final stored = await tester.runAsync(
      () => db.appSettingsDao.getValue('app.accent'),
    );
    expect(stored, AppAccent.ink.name);

    // 切回赭石（默认）。
    await tester.tap(find.text('赭石'));
    await tester.pumpAndSettle();
    expect(tokensOf(tester, '外观').accent, AppAccent.terracotta);
    final stored2 = await tester.runAsync(
      () => db.appSettingsDao.getValue('app.accent'),
    );
    expect(stored2, AppAccent.terracotta.name);
  });

  testWidgets('外观模式切换即时生效并落库 app.theme_mode', (tester) async {
    await pumpSettings(tester);
    addTearDown(() => shutdown(tester));

    // 切深色：MaterialApp 改用 darkTheme。
    await tapSegment(tester, const ValueKey('app-settings-theme-mode'), '深色');
    expect(
      Theme.of(tester.element(find.text('外观'))).brightness,
      Brightness.dark,
    );
    expect(tokensOf(tester, '外观').isDark, isTrue);

    final stored = await tester.runAsync(
      () => db.appSettingsDao.getValue('app.theme_mode'),
    );
    expect(stored, ThemeMode.dark.name);

    // 切回跟随系统（测试环境平台亮度为浅色）。
    await tapSegment(tester, const ValueKey('app-settings-theme-mode'), '跟随系统');
    expect(
      Theme.of(tester.element(find.text('外观'))).brightness,
      Brightness.light,
    );
  });

  testWidgets('重启模拟：新容器经 AppPreferencesHydrator 读回相同 accent', (tester) async {
    addTearDown(() => shutdown(tester));

    // 第一「次启动」：切到墨绿（落库）。
    await pumpSettings(tester);
    await tester.tap(find.text('墨绿'));
    await tester.pumpAndSettle();
    await unloadOnly(tester);

    // 第二「次启动」：同一内存库 + 新 ProviderScope，经真实水合路径读回。
    await pumpSettings(tester, withHydration: true);
    expect(tokensOf(tester, '外观').accent, AppAccent.ink);
  });

  testWidgets('阅读区：字体与音量键翻页编辑落库 reader_settings 表', (tester) async {
    await pumpSettings(tester);
    addTearDown(() => shutdown(tester));

    // 默认字体 → 楷体。
    await tapSegment(tester, const ValueKey('app-settings-reader-font'), '楷体');
    // 音量键翻页开（长页面，先滚动到可见）。
    await tester.ensureVisible(
      find.byKey(const ValueKey('app-settings-volume-key')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-settings-volume-key')));
    await tester.pumpAndSettle();

    final raw = await tester.runAsync(
      () => db.readerSettingsDao.getValue(ReaderSettingsRepository.storageKey),
    );
    final settings = ReaderSettings.fromJson(
      jsonDecode(raw!) as Map<String, Object?>,
    );
    expect(settings.fontFamily, AppFonts.kai);
    expect(settings.volumeKeyPageTurn, isTrue);
  });

  group('v1.3.6/v1.3.7：翻页方式可在本页切换（移动端入口）', () {
    // 用户实测：「移动端无法切换滚动和分页模式」——移动端的 Aa 面板是
    // 底部弹层，翻页方式一项埋在面板下半部分不易发现；设置页补一个入口。
    // v1.3.7：只有「滚动 / 分页」两种方式（合并原「翻页模式 + 翻页动画」
    // 两个控件）；翻页方向不再作为选项（按设备形态自动选）。
    testWidgets('切到滚动：落库 reader_settings 表', (tester) async {
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      await tester.ensureVisible(
        find.byKey(const ValueKey('app-settings-reader-page-mode')),
      );
      await tester.pumpAndSettle();
      await tapSegment(
        tester,
        const ValueKey('app-settings-reader-page-mode'),
        '滚动',
      );

      final raw = await tester.runAsync(
        () =>
            db.readerSettingsDao.getValue(ReaderSettingsRepository.storageKey),
      );
      final settings = ReaderSettings.fromJson(
        jsonDecode(raw!) as Map<String, Object?>,
      );
      expect(settings.pageMode, ReaderPageMode.scroll);
    });

    testWidgets('重开设置页：显示改后的翻页方式（不是默认分页）', (tester) async {
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      await tester.ensureVisible(
        find.byKey(const ValueKey('app-settings-reader-page-mode')),
      );
      await tester.pumpAndSettle();
      await tapSegment(
        tester,
        const ValueKey('app-settings-reader-page-mode'),
        '滚动',
      );

      // 卸载 → 重挂（= 重开设置页）。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await pumpSettings(tester);

      await tester.ensureVisible(
        find.byKey(const ValueKey('app-settings-reader-page-mode')),
      );
      await tester.pumpAndSettle();
      final selected = tester.widget<AppSegmentRow<ReaderPageMode>>(
        find.byKey(const ValueKey('app-settings-reader-page-mode')),
      );
      expect(
        selected.selected,
        ReaderPageMode.scroll,
        reason: '重开设置页应显示改后的翻页方式',
      );
    });
  });

  testWidgets('390×844 手机宽度渲染无溢出（滚动查看）', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpSettings(tester);
    addTearDown(() => shutdown(tester));
    expect(find.text('外观'), findsOneWidget);
    // 滚到页面底部也不溢出（渲染异常会让 testWidgets 直接失败）。
    await tester.scrollUntilVisible(
      find.text('SyncReader'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('关于'), findsOneWidget);
  });

  group('v1.4.6：窄屏不分行 + 图标与文字对齐', () {
    /// 设置页内容宽（360px 屏）：屏宽 - 页内边距(s5×2) - 卡片内边距(s4×2)。
    const narrowContent = 360.0 - 20 * 2 - 16 * 2;

    testWidgets('360px 窄屏：主题风格描述与分段控件文案都单行', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      // 主题风格描述「纸墨暖调 · 默认」此前被挤成两行（「纸墨暖调 · 默 / 认」）。
      final descSize = tester.getSize(find.text('纸墨暖调 · 默认'));
      expect(
        descSize.height,
        lessThanOrEqualTo(18),
        reason: '主题风格描述必须单行（实测高 ${descSize.height}）',
      );
      expect(
        descSize.width,
        lessThanOrEqualTo(narrowContent),
        reason: '描述不得溢出卡片',
      );

      // 字体分段控件的「跟随系统」此前被挤成两行（「跟随 / 系统」）。
      final fontLabel = tester.getSize(
        find.descendant(
          of: find.byKey(const ValueKey('app-settings-reader-font')),
          matching: find.text('跟随系统'),
        ),
      );
      expect(
        fontLabel.height,
        lessThanOrEqualTo(18),
        reason: '分段控件标签必须单行（实测高 ${fontLabel.height}）',
      );

      // 外观模式的「跟随系统」同理。
      final modeLabel = tester.getSize(
        find.descendant(
          of: find.byKey(const ValueKey('app-settings-theme-mode')),
          matching: find.text('跟随系统'),
        ),
      );
      expect(modeLabel.height, lessThanOrEqualTo(18));
    });

    testWidgets('主题风格卡按原型 auto-fit 排布：窄屏竖排、宽屏三列', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      // 窄屏放不下两列（每列至少 140px）→ 每行一张。
      final y1 = tester.getTopLeft(find.text('赭石')).dy;
      final y2 = tester.getTopLeft(find.text('青瓷')).dy;
      final y3 = tester.getTopLeft(find.text('墨绿')).dy;
      expect(y2, greaterThan(y1), reason: '窄屏下第二张卡应换行');
      expect(y3, greaterThan(y2), reason: '窄屏下第三张卡应换行');
    });

    testWidgets('宽屏：主题风格卡三列并排', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      final y1 = tester.getTopLeft(find.text('赭石')).dy;
      final y2 = tester.getTopLeft(find.text('青瓷')).dy;
      final y3 = tester.getTopLeft(find.text('墨绿')).dy;
      expect(y2, closeTo(y1, 1.0), reason: '宽屏下三张卡并排');
      expect(y3, closeTo(y1, 1.0), reason: '宽屏下三张卡并排');
    });

    testWidgets('存储区：图标中心与标题首行行盒中心重合', (tester) async {
      await pumpSettings(tester);
      addTearDown(() => shutdown(tester));

      // 图标盒 18 高 vs 标题行盒 22 高 → 顶对齐时图标中心高出 2px。
      final iconRect = tester.getRect(find.byIcon(Icons.description_outlined));
      final titleRect = tester.getRect(find.text('正文'));
      expect(
        (iconRect.center.dy - titleRect.center.dy).abs(),
        lessThan(0.01),
        reason: '「正文」行的图标中心必须与标题行盒中心重合',
      );

      final clearIcon = tester.getRect(
        find.byIcon(Icons.cleaning_services_outlined),
      );
      final clearTitle = tester.getRect(find.text('清理缓存').first);
      expect(
        (clearIcon.center.dy - clearTitle.center.dy).abs(),
        lessThan(0.01),
        reason: '「清理缓存」行的图标中心必须与标题行盒中心重合',
      );
    });
  });

  testWidgets('清理缓存：确认弹窗后调用清理动作并提示', (tester) async {
    await makeTmp(tester);
    var called = 0;
    await pumpSettings(tester, cleaner: () async => called++);
    addTearDown(() => shutdown(tester));

    // 弹窗出现（弹窗标题与卡片行标题同文，共两处）。
    await tester.ensureVisible(
      find.byKey(const ValueKey('app-settings-clear-tmp')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-settings-clear-tmp')));
    await tester.pumpAndSettle();
    expect(find.text('清理缓存'), findsNWidgets(2));
    expect(find.textContaining('不影响书库与阅读进度'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    // 取消不清理。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(called, 0);

    // 确认清理 → 假动作被调用 + 轻提示。
    await tester.ensureVisible(
      find.byKey(const ValueKey('app-settings-clear-tmp')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('app-settings-clear-tmp')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('app-settings-clear-tmp-confirm')),
    );
    await tester.pumpAndSettle();
    expect(called, 1);
    expect(find.text('缓存已清理'), findsOneWidget);
    // SnackBar 收尾（定时器到点 + 退出动画），避免悬挂 Timer。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
