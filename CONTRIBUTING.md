# 参与贡献 PureRead（净读）

感谢你关注并愿意参与 **PureRead（净读）** 的开发与完善！在提交 Issue 或 Pull Request 之前，请先花几分钟阅读本指南。

---

## 1. 合规与开源底线（重要）

PureRead 采用 **MIT** 协议开源，是一款纯粹的本地阅读与解析工具。任何贡献必须严格遵守以下红线：

1. **严禁提交任何受版权保护的小说文本、盗版站点列表或内置书源合集**（测试夹具请使用自造虚构样本或开源/公版测试文本）。
2. **严禁提交任何密钥与签名敏感文件**（如 `android/key.properties`、`*.jks`、`*.keystore`、个人 API Token 等）。
3. **严禁引入第三方遥测、埋点统计或未经用户触发的后台联网行为**。
4. 引入新依赖时，请确认其开源协议与 **MIT** 兼容（优先 MIT / BSD / Apache-2.0，避免引入强传染性 Copyleft 依赖）。

---

## 2. 本地开发环境要求

| 组件 | 推荐版本 / 说明 |
| :--- | :--- |
| **Flutter SDK** | `3.47.7`（`stable` 通道） |
| **Dart SDK** | `^3.13.5`（随 Flutter 3.47.7 自带） |
| **Windows 桌面编译** | Visual Studio 2022 / 2026（勾选“使用 C++ 的桌面开发”与 Windows SDK） |
| **Android 编译** | JDK 21 + Android SDK 36（含构建 `qjs` 所需的 NDK） |
| **编辑器建议** | VS Code / Android Studio，仓库已内置 `.editorconfig` |

初始化工程并确认环境就绪：

```bash
flutter doctor
flutter pub get
```

---

## 3. 代码架构约定

项目采用 **严格七层单向无环六边形架构**（详见 [docs/02-architecture.md](./docs/02-architecture.md) 与 [ADR-0004](./docs/adr/0004-hexagonal-clean-architecture-and-fitness-guards.md)，AI 协作规范见 [AGENTS.md](./AGENTS.md)）：

```text
lib/
├── main.dart                     # 启动入口、运行时生命周期观察者与启动错误兜底
├── shared/                       # 零 Flutter / 零三方依赖纯算法（加密、简繁转换、内嵌图标记、字体表、稳定 ID）
├── domain/                       # 纯 Dart 实体、值对象、默认配置、AppFailure、仓储契约与外部端口 (ports/)
├── engine/                       # 纯计算管线：排版引擎 (reader_engine) 与书源/EPUB/TXT/净化引擎 (source_engine)
├── infrastructure/               # 驱动适配器：Drift SQLite、Dio 网络、QuickJS 沙箱、缓存存储、TTS/平台/更新通道
├── application/                  # Riverpod 状态控制器、领域协作者与端口 Provider 槽位 (di/)
├── presentation/                 # 纯 UI 页面、导航常量 (navigation/)、断点 (theme/) 与阅读自绘视图
└── app/                          # 唯一组合根 (di/runtime_container.dart + *_overrides.dart)、app.dart、router.dart
```

### 硬性架构守则与新增能力四步法
1. **严格分层与零环路**：`lib/shared/` 与 `lib/domain/` 零三方依赖；`engine`、`application`、`infrastructure` 互不依赖且仅面向 `domain/ports/` 编程；`presentation` 禁止直接导入 `app/`、`engine/`、`infrastructure/`；`lib/app/**` 禁止直接引入 `package:drift`；全库禁止任何文件/模块循环引用（Tarjan SCC = 0）。
2. **新增能力标准四步法**：
   - 先在 `lib/domain/ports/`（及 `entities/`、`defaults/`）定义契约，可复用的纯算法抽入 `lib/shared/`；
   - 在 `lib/infrastructure/` 或 `lib/engine/` 实现具体驱动；
   - 在 `lib/application/di/` 声明带内存/空实现默认值（供单测）的 Provider 槽位；
   - 在 `lib/app/di/` 的 `PureReadRuntime` 与 `*_overrides.dart` 完成生产绑定并由单一所有权统一释放生命周期。
3. **文件体积棘轮与重构纪律**：
   - 任何新增非生成 Dart 文件必须 **`<= 650` 行**（建议 `<= 450` 行）；
   - `test/architecture/architecture_fitness_test.dart` 对现有 23 个历史大文件维护只减不增的 `_legacyMaxLines` 上限，改动它们时应顺手拆分并下调上限。

### 原生桥接、数据库与工作流规范
- **三端原生通道契约**：所有 `MethodChannel`/`EventChannel` 名称与方法常量统一声明在 [channel_contracts.dart](./lib/infrastructure/platform/channel_contracts.dart)，同步实现至 Windows C++（`windows/runner/`）与 Android Kotlin（`android/app/src/main/kotlin/com/pureread/pureread/`），并由 [native_channel_contract_test.dart](./test/architecture/native_channel_contract_test.dart) 校验一致。
- **Windows C++ 纯 7-bit ASCII**：`windows/runner/**/*.{h,cpp}` 内所有字符字节必须 `< 0x80`（MSVC CP936 `/W4 /WX` 下含中文注释会触发 C4819 编译失败）。
- **数据库修改与代码生成**：保持 SQLite `schemaVersion = 1` 向后兼容；涉及表结构变更须配套 `DatabaseBackupGuard` 迁移逻辑与迁移测试，并重新运行：

```bash
dart run build_runner build --delete-conflicting-outputs
```

- **书源解析修复**：修改 `lib/engine/source_engine/` 规则前，先在 `test/engine/source_engine/` 编写离线合成夹具单测复现。
- **GitHub Actions 工作流**：`.github/workflows/*.yml` 中**严禁**在任何 `if:` 条件表达式里引用 `secrets.*`（应通过 `env:` 注入并在 Shell 脚本中判空）。

---

## 4. 分支与提交规范

### 分支命名
- 功能开发：`feat/<short-topic>`
- 缺陷修复：`fix/<short-topic>`
- 重构优化：`refactor/<short-topic>`
- 文档或工程配置：`docs/<short-topic>` / `chore/<short-topic>`

### Commit Message 规范（Conventional Commits）
请使用 `<type>(<scope>): <subject>` 格式，例如：
- `feat(reader): add custom tap zone presets`
- `fix(legado): handle relative redirect url in toc parser`
- `refactor(di): wire gateway port via app composition root`
- `docs(readme): update installation guide`
- `test(epub): cover malformed opf manifest fallback`

常用 `type`：`feat`、`fix`、`refactor`、`perf`、`docs`、`test`、`ci`、`chore`。

---

## 5. 提交 PR 前的必检清单

请确保在本地通过以下全部检查后再提交 Pull Request（Windows PowerShell 5.1 下请用 `;` 连接命令，不要用 `&&`）：

```bash
# 1. 架构适应度与原生通道契约守卫（< 1s 快速失败）
flutter test --no-pub test/architecture/ --reporter expanded

# 2. 代码格式化检查
dart format --output=none --set-exit-if-changed lib test tool

# 3. 严格静态分析（零 warning / zero info）
flutter analyze --no-pub --fatal-infos --fatal-warnings

# 4. 运行全量自动化测试
flutter test --no-pub --reporter compact

# 5. 若修改过 Windows C++、Android Kotlin、pubspec.yaml 或构建脚本：
flutter build windows --debug
flutter build apk --debug
```

- 新增核心逻辑或修复 Bug 时，请补充对应的单元测试、Widget 测试或集成测试（放置于 `test/` 对应模块目录）。
- 涉及双端原生通道（`windows/runner/` 或 `android/app/src/main/kotlin/`）的改动，请在 PR 描述中注明实际编译与验证过的平台。
- 若改动影响用户可见行为或配置格式，请同步更新 [CHANGELOG.md](./CHANGELOG.md) 的 `[Unreleased]` 小节或相关文档。

---

## 6. 发版检查清单（Maintainers）

1. 同步更新版本号：
   - [pubspec.yaml](./pubspec.yaml)（`version: X.Y.Z+N`，仅改版本号）
   - [app_version.dart](./lib/domain/value_objects/app_version.dart)（`kFallbackAppVersion`）
   - [app_update_channel_handler.cpp](./windows/runner/app_update_channel_handler.cpp) 与 [AppUpdateChannelHandler.kt](./android/app/src/main/kotlin/com/pureread/pureread/AppUpdateChannelHandler.kt) 回退版本字符串
   - [CHANGELOG.md](./CHANGELOG.md)、[SECURITY.md](./SECURITY.md)、[README.md](./README.md) 与 [.github/ISSUE_TEMPLATE/bug_report.yml](./.github/ISSUE_TEMPLATE/bug_report.yml)
2. 跑通第 5 节全量检查及 Windows/Android 双端构建后提交并打注释标签 `git tag -a vX.Y.Z -m "..."`。
3. 推送 `master` 与 `vX.Y.Z` 触发 `PureRead Release`（GitHub Release + Gitee 镜像 + `update-channel`）；若需 Android 正式签名以支持覆盖升级，需在仓库 Secrets 配置全套 `ANDROID_KEYSTORE_*`。
