## 变更说明

<!-- 请简述本 PR 的目的、核心改动内容与设计思路 -->

## 关联 Issue

- Closes #

## 变更类型

- [ ] ✨ 新功能（`feat`）
- [ ] 🐛 Bug 修复（`fix`）
- [ ] ♻️ 代码重构 / 性能优化（`refactor` / `perf`）
- [ ] 📚 文档更新（`docs`）
- [ ] 🔧 CI/CD、构建配置或依赖维护（`ci` / `chore`）

## 验证平台

- [ ] Windows (x64)
- [ ] Android
- [ ] 仅单元测试 / 文档变更

## 提交前自检清单

- [ ] 已运行 `flutter test --no-pub test/architecture/ --reporter expanded`（分层边界、零环路、文件棘轮、C++ ASCII 与三端通道契约全部通过）
- [ ] 已运行 `flutter analyze --no-pub --fatal-infos --fatal-warnings` 且零错误零警告
- [ ] 已运行 `flutter test --no-pub --reporter compact` 且全量测试通过，新增逻辑已附带对应测试
- [ ] 若改动原生代码或依赖：已更新 `channel_contracts.dart`（如适用）、确认 Windows C++ 保持纯 7-bit ASCII，并验证 Windows/Android 调试构建
- [ ] 若改动 SQLite 表结构：已接入 `DatabaseBackupGuard` 并补充 Migration 回归测试
- [ ] 已确认未包含密钥（`key.properties`、`*.jks`）、受版权保护的小说文本或盗版书源合集
- [ ] 如变更影响用户可见行为，已同步更新 `README.md` 或 `CHANGELOG.md`
