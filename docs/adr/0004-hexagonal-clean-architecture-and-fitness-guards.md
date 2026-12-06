# ADR-0004：七层无环六边形架构、单一组合根与 CI 架构守卫

- **状态**：已采纳（已在 `swarm/arch-perfection` 落地并接入 CI 前置门禁）
- **日期**：2026-12-06
- **关联文档**：[系统架构设计](./../02-architecture.md) | [ADR-0002](./0002-unified-book-provider.md) | [ADR-0003](./0003-storage-and-state.md) | [开发规范](../../AGENTS.md)

---

## 1. 背景

在完成本地 TXT/EPUB 阅读、Legado v4 书源引擎、QuickJS 沙箱、双端原生 TTS 与跨源应用内更新等高复杂度能力（`v0.7.0`）后，早期五层结构在快速演进中逐步暴露出 4 类结构性技术债：

1. **跨层耦合与隐藏环路**：全库累计出现 42 处跨层引用与 4 处文件/模块级循环依赖（包括 `engine ↔ infrastructure`、`app ↔ presentation`、`application → infrastructure/engine`、`app_database ↔ drift_mappers`、`source_registry ↔ provider` 与 `m2_providers ↔ chapter_preload_scheduler`）。
2. **组合根割裂与生命周期隐患**：DI 装配分散在 `app/providers.dart`、`application/core_providers.dart` 与历史命名 `m2_providers.dart`（含 210+ 行重复书源导入解析逻辑）；组合根中曾存在 4 处重复注册 `ref.onDispose(epubProvider.dispose)` 与直接编写 Drift SQL Companion 更新的代码。
3. **核心热点高度膨胀**：17 个手写文件超过 `1,000` 行，集中在 `legado_selector_engine.dart`（2,729 行）、`epub_container_parser.dart`（2,079 行）、`reader_session_controller.dart`（1,836 行）与 `reader_page*.dart`（1,180+ 行）等核心文件。
4. **缺少机器强制约束与 EOL 依赖包袱**：跨层规范缺少自动化阻断；`pubspec.yaml` 中仍残留已停止维护的占位依赖 `sqlite3_flutter_libs: ^0.6.0+eol`。

---

## 2. 核心架构决策

### 2.1 七层单向无环六边形模型
- 抽离零 Flutter / 零三方依赖的 **`lib/shared/`** 作为纯算法内核（`PureCrypto`、简繁转换、内嵌图标记、字体目录、稳定 ID、URL 工具），根除 `infrastructure ↔ engine`、`application → engine` 与 `presentation → engine` 共享代码带来的耦合。
- 在 **`lib/domain/ports/`** 与 **`lib/domain/defaults/`** 收口全部外部宿主与 I/O 端口契约（`PlatformBridge`、`TtsEngine`、`SourceHttpGateway`、`JsRuntimeFactory`、`ChapterCacheGateway`、`LocalBookGateway`、`WindowsUpdateInstallerPort` 等），确保 `engine/`、`application/` 与 `infrastructure/` 三者互不直接导入，统一面向 `domain` 编程。

### 2.2 单一组合根与显式资源所有权
- 删除历史 `m2_providers.dart` 及其重复实现；将 `lib/application/core_providers.dart` 与 `lib/app/providers.dart` 收口为向后兼容的薄门面。
- 应用层端口槽位模块化至 `lib/application/di/`（仅保留内存/空实现测试桩）；所有生产驱动实例化与 `PureReadRuntime` 逆序幂等释放统一收口至 `lib/app/di/`（[runtime_container.dart](../../lib/app/di/runtime_container.dart) 与各 `*_overrides.dart`），彻底消除重复 `dispose` 与 `lib/app/**` 原始 `drift` 依赖。

### 2.3 核心热点门面兼容的正交拆解
- 在保留 100% 对外公开签名与已有测试零回退的前提下，将 `ReaderSessionController`（`1,836 → 362` 行）、`ReaderPage`（`1,196 → 451` 行）、`ReaderPagePainter`（`1,186 → 224` 行）、`LegadoSelectorEngine`（`2,729 → 204` 行）、`LegadoJsAsyncRewriter`（`1,863 → 288` 行）、`LegadoRuleEvaluatorPipeline`（`1,849 → 195` 行）、`LegadoCompatProvider`（`1,803 → 167` 行）与 `EpubContainerParser`（`2,079 → 415` 行）拆解为独立可单测的协作者/子管线。

### 2.4 架构即代码（Architecture-as-Code）与 EOL 依赖移除
- 新增 [architecture_fitness_test.dart](../../test/architecture/architecture_fitness_test.dart)（分层允许矩阵、Tarjan 强连通环路检测 `== 0`、650 行文件棘轮 + 23 项只减不增历史基线、`windows/runner/` 纯 7-bit ASCII 校验）与 [native_channel_contract_test.dart](../../test/architecture/native_channel_contract_test.dart)（以 [channel_contracts.dart](../../lib/infrastructure/platform/channel_contracts.dart) 为单真相源校验 Dart/C++/Kotlin 三端通道一致性）。
- 将 `flutter test --no-pub test/architecture/ --reporter expanded` 接入 `ci.yml` 与 `release.yml` 作为前置 Fast-Fail 门禁。
- 验证 `drift: 2.35.4` 通过 `sqlite3: 3.9.2` Dart Native Assets 已在 Windows（`sqlite3.dll`）与 Android（三 ABI `libsqlite3.so`）自动打包原生库后，正式移除冗余 EOL 占位依赖 `sqlite3_flutter_libs`。

---

## 3. 备选方案与权衡

| 决策点 | 选定方案 | 备选方案 | 权衡理由 |
| :--- | :--- | :--- | :--- |
| **边界强制手段** | **单 Package 严格七层目录 + CI 适应度测试** | Dart Pub Workspace 多包拆分（5 个本地 Package） | 零路径大迁移、完整保留 Git 历史追溯与已有测试稳定运行；目录已严格单向解耦，未来随时可平滑物理拆包。 |
| **双端通道契约** | **手写 `channel_contracts.dart` 单真相源 + 自动化三端扫描测试** | 引入 `pigeon` 代码生成 | 延续项目零额外原生插件的极简依赖原则，无构建脚本侵入，且能通过静态合约测试即时捕获方法名拼写与双端漏实现。 |

---

## 4. 长期演进约定

1. **新功能四步落位**：新增能力固定按 `domain/ports (shared)` → `infrastructure/engine` → `application/di`（内存测试桩）→ `app/di`（组合根覆写与生命周期托管）推进。
2. **童子军行数棘轮**：不得放大 `_legacyMaxLines` 中的任何历史基线值；每次改动仍 `> 650` 行的遗留文件时应优先拆分并同步调低或移除其豁免条目。
3. **不可绕过护栏**：任何合并进 `master` 的 PR 都必须通过 `test/architecture/`、严格 `flutter analyze` 与全量 `flutter test`。
