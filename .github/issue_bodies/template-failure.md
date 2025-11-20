## 同步失败
@__OWNER__

同步失败，请先[查看运行日志](__RUN_URL__)，区分获取上游失败、推送权限不足、分支被同时更新或 rebase 冲突。

同步步骤失败时不会覆盖远程 `main`。`source` 可能已经更新到最新上游。

**上游新提交数:** __DIFF__
**上游 SHA:** `__UPSTREAM__`
**本地 SHA:** `__LOCAL__`

### 仅在 rebase 冲突时手动处理

在工作区干净且本地 `main` 已与远程一致的前提下执行：

```bash
git switch main
git fetch origin +refs/heads/source:refs/remotes/origin/source
git rebase origin/source
# 解决冲突后
git add <已解决冲突的文件>
git rebase --continue
git push --force-with-lease origin main
```

不要使用 `git pull` 的 merge 模式。远程与本地已经分叉时，请先按 `.github/SYNC_UPSTREAM.md` 处理。推送后手动运行 Sync Upstream，确认成功后关闭此 issue。

---
🤖 此 issue 由 GitHub Actions 自动创建
