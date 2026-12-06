# PureRead（净读）系统架构与核心接口契约

> **文档状态**：Active（v0.7+ 七层无环六边形架构，已接入 CI 强制守卫）  
> **关联文档**：[项目章程](./00-charter.md) | [PRD v1.0](./01-prd.md) | [数据库 Schema](./03-database-schema.md) | [ADR-0003](./adr/0003-storage-and-state.md) | [ADR-0004](./adr/0004-hexagonal-clean-architecture-and-fitness-guards.md) | [开发规范](../AGENTS.md)

---

## 1. 宏观分层架构与依赖规则（七层单向无环 DAG）

PureRead 采用 **严格七层单向无环六边形架构（Hexagonal Clean Architecture）**，确保“零依赖纯算法内核”“领域契约与端口”“排版与多驱动书源引擎”“持久化与原生适配”“状态编排”“双端自适应 UI”彻底解耦，并由 `test/architecture/` 在 CI 中自动强制执行：

```text
                       ┌───────────────────────────────────────┐
                       │    App Composition Root (lib/app/)    │
                       │  main.dart / router.dart / app/di/    │
                       └───────────────────┬───────────────────┘
                                           ▼
                       ┌───────────────────────────────────────┐
                       │   Presentation (lib/presentation/)    │
                       │  UI 页面 / 导航常量 / 断点 / 自绘视图  │
                       └───────────────────┬───────────────────┘
                                           ▼
                       ┌───────────────────────────────────────┐
                       │    Application (lib/application/)     │
                       │  Riverpod 状态 / 协作者 / 端口槽位 di/ │
                       └───────────────────┬───────────────────┘
                                           ▼
┌──────────────────────────────────────────┴──────────────────────────────────────────┐
│                 Domain Layer (lib/domain/) 【纯 Dart，零框架 / IO / UI 依赖】          │
│     entities / value_objects / failures / defaults / repositories / services / ports│
└──────────────────┬───────────────────────────────────────────────┬──────────────────┘
                   ▲                                               ▲
┌──────────────────┴──────────────────┐         ┌──────────────────┴──────────────────┐
│     Engine Layer (lib/engine/)      │         │Infrastructure Layer (infrastructure/)│
│  reader_engine (纯排版计算)         │         │ Drift SQLite + sqlite3 Native Assets │
│  source_engine (Legado/EPUB/TXT/净化)│         │ Dio(SSRF阻断) / QuickJS / 原生通道  │
└──────────────────┬──────────────────┘         └──────────────────┬──────────────────┘
                   │                                               │
                   └───────────────────────┬───────────────────────┘
                                           ▼
                       ┌───────────────────────────────────────┐
                       │    Shared Kernel (lib/shared/)        │
                       │  零 Flutter / 零三方包 纯 Dart 算法   │
                       │  PureCrypto / 简繁 / 内嵌图 / 稳定 ID │
                       └───────────────────────────────────────┘
```

### 硬性依赖边界规则（CI 自动校验）
1. `lib/shared/`：**只允许** `dart:*`（不含 `dart:ui`）与同层模块，**零**任何外部包或其它内部层导入。
2. `lib/domain/`：只允许引用 `lib/shared/` 与纯 Dart 库（禁止 `package:*`、`dart:io`、`dart:ui`），所有外部 I/O、网络、JS 沙箱、平台通道、TTS 与安装包安装能力统一收口于 `lib/domain/ports/`。
3. `lib/engine/`：只允许依赖 `shared/` 与 `domain/`，禁止导入 `infrastructure/`、`application/`、`presentation/`、`app/`；其中 `engine/source_engine/` **零** `package:flutter/*` 与 `dart:ui`，`engine/reader_engine/` 仅允许排版所需的 `foundation.dart` 与 `painting.dart`。
4. `lib/infrastructure/`：只允许依赖 `shared/` 与 `domain/`，禁止导入 `engine/`、`application/`、`presentation/`、`app/` 或 Flutter UI 组件库。
5. `lib/application/`：只允许依赖 `shared/` 与 `domain/`，禁止直连 `infrastructure/`、`engine/`、`presentation/`、`app/`，以及 `drift`、`dio`、`cookie_jar`、`qjs` 与 `flutter/{material,widgets,cupertino,services}.dart`。
6. `lib/presentation/`：只允许依赖 `shared/`、`domain/` 与 `application/`，**零** `app/`、`engine/`、`infrastructure/` 及底层三方库依赖。
7. `lib/app/` + `lib/main.dart`：作为唯一组合根装配全层实现，且禁止直接引入 `package:drift/*`（所有持久化动作经由仓储端口完成）。
8. **全库零环路（Tarjan SCC = 0）**：所有 `lib/**/*.dart` 导入图不允许存在任何双向或强连通环路。

---

## 2. 仓库目录结构

```text
lib/
├── main.dart                         # 应用启动入口、生命周期观察者与启动错误兜底
├── shared/                           # 零 Flutter / 零三方依赖纯 Dart 算法内核
│   ├── crypto/                       # PureCrypto (MD5/SHA/HMAC/AES/DES/Base64/Hex) 与 Sha256Digest
│   ├── text/                         # 中文简繁转换
│   ├── reader/                       # 内嵌图片标记与平台字体回退清单
│   ├── ids/                          # 稳定确定性 ID 生成
│   └── network/                      # 纯 Dart URL 处理工具
├── domain/                           # 纯领域模型与端口契约（经 domain.dart 导出）
│   ├── defaults/                     # 内置默认分组与 4 套内置主题预设
│   ├── entities/                     # Book, ChapterMeta, BookSource, ReplaceRule, ReaderTheme, AppUpdate...
│   ├── value_objects/                # ReadingAnchor, PaginationConfig, PageSlice, AppVersion...
│   ├── failures/                     # AppFailure 密封错误体系
│   ├── repositories/                 # BookRepository(+Extension), SourceRepository, ThemeRepository, BackupRepository
│   ├── services/                     # BookProvider, ReaderPaginator, ContentSanitizer, JsRuntime, AppUpdateRepository...
│   └── ports/                        # PlatformBridge, TtsEngine, SourceHttpGateway, JsRuntimeFactory, Cache/Storage/LocalBook/Installer 端口
├── engine/                           # 纯计算引擎（仅依赖 domain + shared）
│   ├── reader_engine/                # 增量分页器、中文禁则、锚点映射、三章页缓存环
│   └── source_engine/                # local_txt / local_epub(模块化子解析) / js_plugin / legado_compat(selector/js_rewriter/pipeline/provider) / sanitizer
├── infrastructure/                   # 外部驱动与宿主适配器
│   ├── database/                     # Drift SQLite、流式备份还原、Migration 与升级前自动快照备份
│   ├── storage/                      # AppPathResolver（标准/便携模式）、章节磁盘缓存、字体与删书文件清理
│   ├── network/                      # SourceHttpClient（Dio + SSRF 私有网段拦截 + 按域名隔离 CookieJar 与限流）
│   ├── js/                           # QjsSandboxRuntime（QuickJS-NG 沙箱实现）
│   ├── tts/                          # MethodChannelTtsEngine 原生 TTS 适配器
│   ├── update/                       # MultiSourceUpdateClient、WindowsUpdateInstaller、MethodChannelAppUpdateBridge
│   └── platform/                     # channel_contracts.dart（三端通道常量单真相）与 MethodChannelPlatformBridge
├── application/                      # Riverpod 控制器、协调器与端口槽位
│   ├── di/                           # repository / reader_port / source_port / update_port 默认测试桩槽位
│   ├── bookshelf/                    # 书架状态、导入本地书、批量更新检查
│   ├── reader/                       # ReaderSessionController 门面 + coordinators/（6 大正交协作者）、TTS、全书搜索、预加载调度
│   ├── search/                       # 多源聚合搜索、详情与一键换源
│   ├── explore/                      # 书源发现分类与分页浏览
│   ├── source_lab/                   # 书源管理、批量测活、净化规则与调试台状态
│   ├── update/                       # 应用内多源检查更新、校验、下载安装状态机
│   └── backup/                       # .pureread.zip 备份导出导入用例
├── presentation/                     # 纯 UI 页面与自适应渲染视图
│   ├── navigation/                   # AppRoutes 路由常量
│   ├── theme/                        # 响应式断点 (kDesktopLayoutBreakpoint) 与主题扩展
│   ├── shells/                       # DesktopShell / MobileShell 自适应布局壳
│   ├── bookshelf/                    # 书架页
│   ├── reader/                       # ReaderPage 门面 + widgets/（输入与浮层）+ painting/（3 层纯画布绘制）+ 仿真翻页
│   ├── search/                       # 搜索与详情页
│   ├── sources/                      # 书源、替换规则与调试工作台 UI
│   └── settings/                     # 更新弹窗、缓存统计、备份恢复与系统设置页
└── app/                              # 唯一组合根
    ├── app.dart                      # MaterialApp.router 与自适应主题壳
    ├── router.dart                   # GoRouter 声明式路由装配
    ├── providers.dart                # 向后兼容的薄门面导出
    └── di/                           # PureReadRuntime 资源容器与 database/engine/platform/update 生产覆写装配
test/
├── architecture/                     # CI 架构适应度测试（分层矩阵、Tarjan 环路、行数棘轮、C++ ASCII）与三端通道契约测试
├── domain/                           # 实体、值对象与纯业务规则单测
├── engine/                           # reader_engine 与 source_engine（含 selector / epub 子模块与 Legado 合成/语料测试）
├── application/                      # 控制器、协作者（reader_coordinators_test）、更新/TTS/搜索单测
├── infrastructure/                   # Drift 迁移、流式备份、网络 SSRF、QuickJS 沙箱与桥接测试
├── presentation/                     # 页面组件、性能重建与手势/渲染测试
├── app/                              # 组合根 DI 与路由测试
└── integration/                      # TXT/EPUB/在线书源/发现与备份端到端测试
```

---

## 3. 核心领域契约（MVP 冻结边界）

以下 Dart 接口骨架作为 Phase 2 冻结边界，保障各层可并行开发与独立测试：

### 3.1 统一书籍供给接口 `BookProvider`

```dart
enum ProviderType { localTxt, localEpub, jsPlugin, legado }

class ProviderCapabilities {
  final bool isLocal;
  final bool supportsSearch;
  final bool supportsUpdateCheck;
  final bool supportsChangeSource;
  const ProviderCapabilities({
    required this.isLocal,
    required this.supportsSearch,
    required this.supportsUpdateCheck,
    required this.supportsChangeSource,
  });
}

class SourceDebugTrace {
  final String step;          // search / detail / toc / content
  final int elapsedMs;
  final int? httpStatus;
  final String? requestUrl;
  final String? matchedPreview;
  final List<String> logs;
  final String? errorMessage;
  const SourceDebugTrace({...});
}

abstract interface class BookProvider {
  String get providerId;
  ProviderType get type;
  ProviderCapabilities get capabilities;

  Future<({List<BookSearchItem> items, SourceDebugTrace trace})> search(
    String keyword, {
    int page = 1,
    CancellationToken? cancelToken,
  });

  Future<({BookDetail detail, SourceDebugTrace trace})> getBookDetail(
    String bookUrl, {
    CancellationToken? cancelToken,
  });

  Future<({List<ChapterMeta> chapters, SourceDebugTrace trace})> getToc(
    String tocUrl, {
    CancellationToken? cancelToken,
  });

  Future<({ChapterContent content, SourceDebugTrace trace})> getChapterContent(
    ChapterMeta chapter, {
    CancellationToken? cancelToken,
  });
}
```

### 3.2 统一正文净化管道 `ContentSanitizer`

```dart
class SanitizeContext {
  final String bookId;
  final String? sourceId;
  final String chapterTitle;
  const SanitizeContext({required this.bookId, this.sourceId, required this.chapterTitle});
}

abstract interface class ContentSanitizer {
  /// 按优先级顺序应用全局、书源级与单书级净化规则；
  /// 同时执行段首/空行标准化，不修改磁盘上保留的原始正文快照。
  Future<String> sanitize(String rawContent, SanitizeContext context);
}
```

### 3.3 排版与阅读锚点契约

```dart
class ReadingAnchor {
  final int chapterIndex;
  final int charOffset;             // 章节净化后正文中的字符偏移（唯一真实进度锚点）
  final String chapterTitleSnapshot;
  const ReadingAnchor({
    required this.chapterIndex,
    required this.charOffset,
    required this.chapterTitleSnapshot,
  });
}

class PaginationConfig {
  final double columnWidth;         // 单栏宽（双栏模式下为 (viewportWidth - columnGap) / 2）
  final double columnHeight;
  final int columnCount;            // 1 或 2
  final double columnGap;
  final String fontFamily;
  final String? fontFilePath;
  final double fontSize;
  final int fontWeightValue;
  final double lineHeightMultiplier;
  final double paragraphSpacing;
  final double letterSpacing;
  final int paragraphIndentChars;
  final bool enablePunctuationHanging; // 行尾标点避头尾
  final bool enableCjkSpacing;         // 中英数字混排微距
  const PaginationConfig({...});
}

class PageSlice {
  final int chapterIndex;
  final int pageIndex;
  final int startCharOffset;        // 闭区间起点
  final int endCharOffset;          // 开区间终点（满足相邻页端到端严格连续，零丢字零重字）
  final List<LayoutLine> lines;     // 供 CustomPainter 直接绘制的预处理行信息
  const PageSlice({...});
}

abstract interface class ReaderPaginator {
  /// 优先定位并计算包含 targetOffset 的首屏附近页，支持时间片增量补全整章页序列
  Future<List<PageSlice>> paginateChapter({
    required int chapterIndex,
    required String sanitizedText,
    required PaginationConfig config,
    int? priorityCharOffset,
  });
}
```

---

## 4. 关键技术深水区与并发模型

### 4.1 `dart:ui` / `TextPainter` Isolate 约束与破局方案

Flutter 的 `TextPainter` 与 `ParagraphBuilder` 底层依赖 `dart:ui` 原生引擎，**不能在普通后台 `Isolate`（无 UI 上下文）中直接实例化调用**。针对这一硬约束，PureRead 采用 **“计算下沉 Isolate + 主线程时间片增量分页”** 的混合模型：

1. **纯后台 `Isolate` 工作池（CPU / I/O 密集型）**：
   - 30MB+ 本地 TXT 编码识别（UTF-8 / GB18030 / UTF-16）与正则章节字节索引扫描；
   - `RandomAccessFile` 章节分片读取；
   - EPUB ZIP 解包、OPF/NCX XML 与 XHTML 纯文本抽取；
   - 网络抓取、HTML/XPath/JSONPath/Legado 规则解析与 QuickJS 脚本执行；
   - `ContentSanitizer` 正则替换管道（为单条规则设置执行超时与正则保护，防恶意规则 ReDoS 卡死）。
2. **排版分页双策略（将在 Phase 0 PoC-1 实测选优）**：
   - **基线方案（时间片增量分页）**：进入阅读或切换字号时，基于 `ReadingAnchor.charOffset` 估算字符切片窗口，主线程先只对锚点所在段前后排布 2~3 页（目标耗时 `< 8ms`）立即出图；随后利用每帧空闲时间片预算（`<= 4ms/帧`）增量排完当前章全部页并写入「上一章 / 当前章 / 下一章」三章页缓存环，翻页阶段 `CustomPainter` 仅做纯 Canvas 绘制。
   - **可选优化（字宽查表预排版）**：针对当前字体和字号缓存高频汉字、ASCII 字符与标点的排版宽度表，在后台 Isolate 预先完成大致折行与段高估算，主线程仅校验标点避头尾细节。

### 4.2 桌面宽屏双栏分页模型

PureRead 不为双栏单独编写两套折行逻辑，而是采用 **逻辑单页等价复用模型**：
- 当系统判定当前为双栏模式时，将逻辑单页宽计算为 `columnWidth = (contentWidth - columnGap) / 2`；
- 分页器输出统一的线性逻辑页序列 `[P0, P1, P2, ..., Pn]`；
- 桌面画布渲染第 `k` 屏时，左栏绘制 `P_{2k}`，右栏绘制 `P_{2k+1}`（若总页数为奇数且翻到末屏，右栏自然留白）；
- 单/双栏切换、拖拽窗口改变宽度时，直接读取当前左栏（或单栏）的 `startCharOffset` 触发重排与重锚，**天然保证左栏尾字与右栏首字零丢字、零重字**。

### 4.3 在线预加载与域名限流调度器

- **优先级队列**：用户当前阅读请求（点击目录/手动翻页）拥有最高优先级并立即执行；读到第 `N` 章时，调度器低优先级静默入队 `N+1`、`N+2`、`N+3` 章（每章检查 `chapters.is_cached`，已缓存直接跳过）。
- **域名级隔离限流**：按书源主域名（Host）维护独立令牌桶（遵循 `book_sources.rate_limit_ms`，默认例如 500ms/次）与独立 `CookieJar`，避免批量缓存触发反爬封 IP。
- **生命周期取消**：离开阅读页或切换书籍时，通过 `CancellationToken` 自动取消队列中尚未发出的过期预加载任务。

---

## 5. 双端本地存储目录规划

严格遵循 **“元数据进 SQLite，大正文文本进独立缓存文件，严禁把整本小说正文塞入数据库”** 原则，防止数据库体积膨胀导致查询、备份与迁移变慢：

| 目录类别 | 逻辑路径 | 存放内容 | 清理/迁移策略 |
| :--- | :--- | :--- | :--- |
| **持久化数据区** (`AppDataDir`) | `db/pureread.db` | SQLite 主库（书架、章节索引、进度、书源、规则、主题） | 随应用持久化，升级前自动备份 |
| **持久化数据区** | `db/backups/` | 升级前自动生成的历史 DB 快照（滚动保留最近 3 份） | 仅保留最近 3 个版本，防磁盘占满 |
| **持久化数据区** | `fonts/` | 用户手动导入的 `.ttf / .otf` 字体文件 | 可随 `.pureread.zip` 备份包可选导出 |
| **持久化数据区** | `covers/` | 书籍封面图片本地缓存 | 删除书籍时联动清理对应封面 |
| **可重建缓存区** (`AppCacheDir`) | `chapters/{bookId}/{chapterIndex}.txt` | 在线书源抓取后的**原始正文文本**（按需持久化） | 用户“清理缓存”时可安全清除，不影响书架与进度 |
| **可重建缓存区** | `tmp/` | 解包 EPUB 或导入备份包时的临时工作区 | 任务结束或启动时自动清理 |
| **可重建缓存区** | `updates/` | 应用内更新 `.part`/安装包与 SHA-256 校验暂存区 | 安装完成或过期时隔离清理（与章节缓存互不干扰） |

> **Windows 便携模式预留**：`AppPathResolver` 在启动时若检测到可执行文件同级存在 `portable/` 目录或 `.portable` 标记文件，自动将数据区与缓存区重定向至程序同级 `portable/data/`，否则使用系统标准 `ApplicationSupport` 目录。

---

## 6. 异常隔离与统一错误处理

`domain/failures/` 定义统一的密封错误基类 `AppFailure`，所有引擎层与基础设施层异常必须在边界处转换为可解释的领域错误，**禁止未捕获异常传播到 UI 导致崩溃**：

| 错误类型 | 触发场景示例 | 业务表现与恢复策略 |
| :--- | :--- | :--- |
| `NetworkFailure` | 连接超时、DNS 失败、HTTP 403/404/5xx | 预加载静默记录跳过；前台阅读展示“重试 / 一键换源”引导按钮 |
| `SourceParseFailure` | CSS/XPath/JSONPath 规则未命中关键字段 | 写入 `SourceDebugTrace` 并标记该源最近状态异常；支持单源隔离 |
| `UnsupportedLegadoRuleFailure` | 遇到需要 `webView: true` 或未支持的 `java.*` 方法 | 明确提示“当前源使用了暂未支持的 Legado 高级特性”，建议换源 |
| `JsExecutionFailure` | QuickJS 脚本语法错误、运行时异常或执行超时 | 沙箱强制终止脚本并释放实例，返回结构化 JS 错误栈给调试工作台 |
| `EncodingFailure` | 未知本地 TXT 编码或文件损坏无法解码 | 回退尝试常见编码并提示用户手动指定编码重新导入 |
| `FileAccessFailure` | 原本地 TXT/EPUB 文件被用户移动或删除 | 提示“源文件不存在”并允许重新定位关联本地文件路径 |
| `DatabaseFailure` | 数据库写入/迁移失败 | 触发回滚并提示从 `db/backups/` 恢复最近安全快照 |

---

## 7. 架构即代码护栏（Architecture-as-Code）

为了防止随着功能迭代出现边界渗漏、依赖成环或巨型单文件回潮，仓库内置了两套零网络、`< 1s` 运行的自动化守卫测试，并作为 [ci.yml](../.github/workflows/ci.yml) 与 [release.yml](../.github/workflows/release.yml) 的前置 Fast-Fail 门禁：

1. **[architecture_fitness_test.dart](../test/architecture/architecture_fitness_test.dart)**：
   - **分层依赖白名单矩阵**：逐条解析 `lib/**/*.dart`（排除 `*.g.dart`）的全部 `import`/`export`，强制拦截跨层导入及越权三方包引用（含禁止 `lib/app/**` 直接导入 `package:drift`）。
   - **Tarjan 强连通分量检测**：构造 `lib/` 全量有向依赖图，断言模块环路数量 `== 0`。
   - **文件体积棘轮（Ratchet）**：新增非生成文件硬上限 `650` 行；对历史遗留的 23 个大文件维护只减不增的 `_legacyMaxLines` 精确基线。
   - **Windows C++ 7-bit ASCII 守卫**：校验 `windows/runner/**/*.{h,cpp}` 全字节 `< 0x80`，避免 MSVC CP936 `/W4 /WX` 编译失败。
2. **[native_channel_contract_test.dart](../test/architecture/native_channel_contract_test.dart)**：
   - 以 [channel_contracts.dart](../lib/infrastructure/platform/channel_contracts.dart) 为单一真相源，跨语言扫描 Dart 适配器、Windows Win32 C++ 与 Android Kotlin 源码，确保 5 条通道与方法/事件名严格对齐，并显式审计单端特有方法白名单。
