# github-plugin-market

豆包工作内置的 **GitHub 插件市场**（思路对齐 dsh-market，但不依赖任何托管服务器）：

- 用 GitHub 公开仓库当"目录"：`index/plugins.json` 是定时生成的 curated 索引（GitHub Actions 每天自动重建并提交回仓库）。
- 客户端只装一个本机 Skill：`skill/github-plugin-market/`。它读你仓库里的 `plugins.json` 做搜索，搜到后自己能看详情、下载并安装 Skill 型插件；MCP 型插件生成"新建自定义连接器"的预填表单。
- 没配索引也能用：`indexUrl` 留空时自动退化为实时 GitHub Search API（关键词会自动偏向 mcp/skill/plugin）。
- 网络容错：raw 文件按 raw.githubusercontent.com → jsDelivr → GitHub API contents 依次回退；仓库 zip 按 API zipball → codeload → archive 依次回退；索引按 raw → jsDelivr 回退并重试。

## 目录结构

```
github-plugin-market/
├─ index/
│  ├─ sources.json        # 收录词条、官方 owner 白名单、可信度打分规则（想改收录范围就改这里）
│  ├─ plugins.json        # 构建产物（已 .gitignore；由 Actions 提交或本机构建生成）
│  └─ stats.json          # 构建统计
├─ scripts/
│  └─ build_index.mjs     # Node 22 零依赖索引生成器
├─ .github/workflows/
│  └─ build-index.yml     # 每天定时 + 手动触发重建索引
└─ skill/github-plugin-market/   # 这就是要装进豆包工作的那个 Skill
   ├─ SKILL.md
   ├─ config.json
   └─ scripts/            # common/search/detail/install/uninstall/list/favorite/diagnose (.ps1)
```

## 一、把这个仓库推到 GitHub（一次性）

1. 在 GitHub 新建一个 **public** 仓库（名字随意，如 `doubao-plugin-market`），不要勾选自动生成 README。
2. 本仓库已经推送到 `moshui-L/doubao-plugin-market`，无需再执行；下面是首次推送的原始步骤，仅作参考：

```powershell
git init
git add .
git commit -m "init: github plugin market"
git branch -M main
git remote add origin https://github.com/moshui-L/doubao-plugin-market.git
git push -u origin main
```

3. 打开仓库 **Settings → Actions → General → Workflow permissions**，选择 **Read and write permissions** 并保存（Actions 需要写回 `index/plugins.json`）。
4. 仓库里已经带了一份本机预先生成的 `index/plugins.json`（约 1.4 MB，1633 条），推送后 raw 地址立刻可用；想刷新就打开 **Actions → Build plugin index → Run workflow** 手动跑一次（约 2–5 分钟），之后每天 UTC 02:17 自动更新并提交。

想改收录范围：编辑 `index/sources.json` 里的 `queries`（GitHub 搜索式 + 抓取页数，每页 100 条）、`officialOwners`、`trust` 打分权重，推送后 Actions 会自动重建。

## 二、`index/plugins.json` 的 raw 地址

第一次 Actions 成功后，仓库里 `index/plugins.json` 的 Raw 地址是：

```
https://raw.githubusercontent.com/<你的账号>/doubao-plugin-market/main/index/plugins.json
```

把它填进 `skill/github-plugin-market/config.json` 的 `indexUrl`（Windows 本机上的实际配置文件位于 `C:\Users\hp\DoubaoWork\skills\github-plugin-market\config.json`）。

> `indexUrl` 先留空也没关系：Skill 会自动改用 GitHub 实时搜索（匿名额度：搜索 10 次/分钟、核心 API 60 次/小时）。建议在系统里设一个只读的 `GITHUB_TOKEN` 环境变量，可提到 30 次/分钟、5000 次/小时。

## 三、安装这个 Skill 到豆包工作

把 `skill/github-plugin-market` 整个文件夹复制到：

```
C:\Users\hp\DoubaoWork\skills\github-plugin-market\
```

确认至少包含：`SKILL.md`、`config.json`、`scripts\*.ps1`。新开一个会话后，对豆包说「帮我搜一下有没有能处理 Excel 的插件」即可触发。

## 索引条目字段（`plugins.json`）

| 字段 | 说明 |
|---|---|
| `id` / `full_name` | `owner/repo` |
| `stars` / `pushed_at` / `license` / `archived` / `topics` / `language` | GitHub 仓库元信息 |
| `official` | 是否官方 owner 白名单（`officialOwners`） |
| `trust_score` / `trust_tier` / `trust_label` | 0–100 可信度分与档位：`mature`（成熟/官方）≥70、`active`（社区活跃）≥40、`experimental`（实验性）<40。权重：官方 30 + 星数分档 6–30 + 180 天内更新 15 + 有 License 10 + 可确定性安装 15 |
| `sources` | `github` / `registry`（MCP 官方 Registry） |
| `install.kind` | `skill`（根目录有 SKILL.md）/ `mcp-stdio`（README、package.json 或插件包 mcp.json 里解析出含 mcp 的 npx·uvx·docker 启动命令）/ `mcp-http`（README 里的 `/mcp` 服务地址，或 mcp.json 声明的 url）/ `doubao-plugin`（plugin.json 里声明了 `extensions.com.doubao`）/ `reference`（其余，含文档站链接、安装器命令等误报已过滤） |
| `install.*` | 对应启动命令 `command`/`args`、远程 `remote_url`、环境变量提示 `env_hint`、风险标记 `readme_flags` |

> 可安装性只由确定性规则判定，不靠模型猜测；安装动作永远先 dry-run、由用户确认后执行。

## 本机调试（可选）

```powershell
node scripts/build_index.mjs --max-repos 300 --registry-max-pages 3 --out index   # 快速本地试跑
pwsh -NoProfile -File skill/github-plugin-market/scripts/diagnose.ps1
```