# 个人 fork 的上游同步

目标分支关系：`source` 精确指向 `iDvel/rime-ice` 的最新 `main`；个人 `main` 基于它保留至多一个个人配置提交。

## 首次启用

1. 在 GitHub 创建 fine-grained PAT，只选择本 fork 仓库，授予 **Contents: Read and write** 和 **Workflows: Read and write**。同步上游会涉及 `.github/workflows/`，默认 `GITHUB_TOKEN` 无法通过 YAML 中的 `workflows: write` 获得该权限。
2. 将 PAT 存为本仓库的 Actions secret：`SYNC_TOKEN`。Issue 通知使用自动提供的 `GITHUB_TOKEN`，PAT 不需要 Issues 权限。
3. 默认分支设为 `main`，在 Actions 页面启用工作流。`main`、`source` 的分支规则须允许该 PAT 所属用户强制推送。
4. 将这些修改合并到个人配置提交，推送后，在 Actions → Sync Upstream → Run workflow 中选择 `main` 手动运行一次。

定时任务每周日北京时间 08:17 运行。公共仓库连续 60 天没有活动时，GitHub 可能自动禁用定时任务，需要在 Actions 页面重新启用。PAT 到期后也需要更新 secret。

## 自动同步行为

- 每次都检查 `source`，即使 `main` 已包含最新上游，也会修正错误的 `source`，不存在时创建。
- 计算最新上游和 `main` 的共同祖先。若 fork 存在多个独有提交或 merge，先把共同祖先以来的累计改动合成一个提交，再 rebase 到最新上游；保留最近一个个人非 merge 提交的作者和提交信息。
- 已经是最新上游加一个个人提交时，不改写提交。若个人改动全部已被上游吸收，允许 `main` 与 `source` 相同。
- 遇到真正的配置冲突，停止并保留远程 `main`，不使用自动选边策略。`source` 仍可更新到上游。
- 使用显式旧 SHA 的 `--force-with-lease`，运行期间分支被别人更新时拒绝覆盖；同一工作流的运行排队执行。
- 同步有变化时创建并关闭成功 Issue；同步失败时创建或更新一个失败 Issue。通知 API 错误会显示为失败，不会被静默忽略。

## 本地更新个人配置

如果本地最初只克隆了 `main`，先执行一次 `git remote set-branches origin main source`，让后续 `git fetch origin` 同时维护 `origin/main` 和 `origin/source`。

自动 rebase 会改写远程 `main`。本地干净、没有未推送的个人修改时，先同步：

```bash
git switch main
git fetch origin
git reset --hard origin/main
```

随后修改文件，只暂存自己需要的文件，再合入现有个人提交：

```bash
git add <本次修改的文件>
git commit --amend --no-edit
git push --force-with-lease origin main
```

若 `main` 与 `source` 完全相同，第一次个人修改应使用普通 `git commit`，不要 amend 上游提交。自动任务也能在下次运行时把多个个人提交合并为一个。

本地有未提交或未推送的修改时，不要直接 reset。先暂存未提交内容并创建备份分支，再基于 `origin/main` 重放自己的修改；不要用 merge 方式的 `git pull` 恢复分叉历史。

检查个人差异：

```bash
git fetch origin
git log --oneline origin/source..origin/main
git diff origin/source origin/main
```

本地 `source` 不会随 Actions 自动移动。查看上游时使用 `origin/source`，不要把个人提交放入 `source`。
