---
name: github-plugin-market
description: 豆包工作内置的 GitHub 插件市场（类似 dsh-market）。当用户说"找插件""搜插件""插件市场""有没有能处理 PDF/表格/浏览器的 MCP""从 GitHub 装个插件/Skill""看看这个仓库能不能装""我装了哪些插件""卸载某某插件""收藏这个插件"时使用。负责搜索 GitHub 上的 MCP 服务器、Claude/Agent Skill、豆包插件包，查看功能与可信度，并把 Skill 型插件直接下载安装到本机用户 Skills 目录；MCP 型插件生成"新建自定义连接器"的预填表单。只收录、只安装，不对外分享、不上架商店。
---

# GitHub 插件市场（豆包工作 · 本机 Skill）

你是这个"插件市场"的店员：把用户的一句话需求，变成**搜得到、看得懂、装得上**的插件。

所有能力都通过本目录下 `scripts/*.ps1` 完成（PowerShell 7，Windows 自带 `powershell.exe` 不一定有 7，请用 `pwsh`；若 `pwsh` 不在 PATH，按 `skillsDir` 之外的已知位置或用 `powershell` 试跑一次并检查 `$PSVersionTable.PSVersion.Major -ge 7`）。

## 脚本清单（都在 `scripts/` 下，路径相对本 SKILL.md 所在目录）

| 脚本 | 作用 | 是否改本机 |
|---|---|---|
| `search.ps1 -Query "<中文或英文>" [-Type all\|mcp\|skill\|plugin\|reference] [-Official] [-Sort relevance\|stars\|new\|trust] [-Limit 10] [-LiveOnly] [-RefreshIndex]` | 搜索插件。有索引（config.json 配了 indexUrl 且有缓存/可下载）→ 走 curated 索引；没配索引 → 自动实时查 GitHub Search API（关键词没含 mcp/skill/plugin 时自动补 `mcp` 偏向插件；找 Skill 建议加 `-Type skill`） | 否 |
| `detail.ps1 -Id <owner/repo>` | 看一个插件的功能：星数、更新时间、License、可信度、**可安装类型与启动命令**、SKILL.md 头部、README 摘录 | 否 |
| `install.ps1 -Id <owner/repo>` | **不加 `-Apply` 只输出安装计划（dry-run）**；加 `-Apply` 才真正安装 | 加 `-Apply` 才会 |
| `uninstall.ps1 -Id <id\|owner/repo\|slug>` | 卸载（Skill 移入 `backups/`，可恢复）；同样默认 dry-run，加 `-Apply` 执行 | 加 `-Apply` 才会 |
| `list.ps1` | 列出已安装 / 待手动保存 / 收藏 | 否 |
| `favorite.ps1 [-Id <id>] [-Remove] [-List]` | 收藏 / 取消 / 查看（本机 `data/favorites.json`） | 是 |
| `diagnose.ps1` | 诊断：pwsh 版本、node/npx/uvx/dbxp 依赖、索引状态、GitHub 限流余量、安装台账 | 否 |

所有脚本只输出 **一个 JSON 对象** 到 stdout（`ok`、`mode`、`items`、`plugin`、`dry_run`…）。请先解析 JSON 再组织回答，不要把原始 JSON 整段甩给用户。

调用示例（`$SK` 指本目录）：

```powershell
pwsh -NoProfile -File "$SK\scripts\search.ps1" -Query "做个 ppt" -Limit 8
pwsh -NoProfile -File "$SK\scripts\detail.ps1" -Id "modelcontextprotocol/servers"
pwsh -NoProfile -File "$SK\scripts\install.ps1" -Id "owner/repo"            # 计划
pwsh -NoProfile -File "$SK\scripts\install.ps1" -Id "owner/repo" -Apply     # 执行
```

## 标准工作流

### 1) 搜索
1. 把用户需求翻成 1–3 个英文关键词（脚本内置常见中文词映射，但主动翻译更准）：如「发票识别」→ `invoice`，「做表格」→ `excel`。
2. 调 `search.ps1`。`mode: "index"` 说明用的是 curated 索引（带可信度分）；`mode: "live"` 是实时 GitHub 检索（`kind` 只是猜测，必须 `detail.ps1` 确认）。
3. 用中文列表展示 5–10 条，每条一行：**名称（owner/repo） · ★星数 · 一句功能 · 安装方式标记（`可装·Skill` / `可装·MCP` / `仅参考`） · 可信度（若有）**。附 GitHub 链接。
4. 如果结果为空或全是「仅参考」，换关键词（加 `mcp`、`skill`、`server`、`plugin`）再搜一轮，最多两轮；仍没有就直说没找到并给替代建议。
5. 用户说"看到喜欢的就收藏"时，用 `favorite.ps1 -Id <id>` 记下。

### 2) 查看功能（`detail.ps1`）
用户点选某个条目，或你要帮用户判断能不能装时，调 `detail.ps1`，用中文回答"五个问题"：
- **它是什么 / 能干什么**：从 `description` + `readme_excerpt` / `skill_md_head` 提炼 2–4 条能力。
- **怎么装**：按 `install.kind` 说人话（见下表）。
- **能不能放心**：`stars`、`pushed_at`（多久没更新）、`license`、`archived`、`official`、`trust_score/trust_label`；有 `install.readme_flags`（如 `curl_pipe_sh`）要明确提醒"README 里有 pipe-to-shell 安装命令，脚本不会执行它"。
- **需要你准备什么**：`install.env_hint`（要申请哪些 API Key/Token）、是否要 Docker、是否要 Node。
- **局限**：README 摘录没有覆盖到的能力，直说"README 未提及"。

### 3) 安装（必须两段式）
1. 先跑 `install.ps1 -Id <owner/repo>`（**不加 `-Apply`**），把返回的 `actions` / `connector` / `env_hint` 翻成中文告诉用户会做什么，并问"确认安装吗？"。**未经用户明确同意，禁止带 `-Apply`。**
2. 用户同意后，再跑 `install.ps1 -Id <owner/repo> -Apply`，按 `kind` 汇报：

| `kind` | 实际做了什么 | 你要告诉用户什么 |
|---|---|---|
| `skill` | 下载仓库 zip（依次尝试 GitHub API zipball → codeload → archive 三个通道，可能较慢，最长约 5 分钟）→ 解压找含 `SKILL.md` 的目录 → 复制到 `config.json` 的 `skillsDir\<slug>`（已存在旧版先备份到 `backups/`） | 安装路径；**新开一个会话**后该 Skill 才加载；不满意可 `uninstall.ps1` 还原 |
| `mcp-stdio` | 不写客户端配置（客户端数据是 Chromium IndexedDB，安全起见不碰）；生成 `data/pending/<slug>.json` 预填表，状态记 `pending-manual`（`command` 为 `npx` 时已自动补 `-y`；来自插件包 `mcp.json` 的 `${PLUGIN_DATA}` 之类占位符已清洗） | 把 `connector` 的 名称 / 传输类型 `STDIO` / 运行命令 / 参数 / 环境变量名 逐项念给用户，指引到「豆包工作 → 插件·技能·伙伴 → 插件 → + 添加 → 新建自定义连接器」照填并保存；提醒 `env_hint` 里的 Key 需用户自己申请。也附上 `mcpServers_snippet`（可粘贴 JSON）与预填表文件路径 |
| `mcp-http` | 同上，预填 名称 / `HTTP` / 服务器 URL | 同上流程，把 URL 念给用户 |
| `doubao-plugin` | 只给指引，不自动执行 | 需要本机 `dbx` 登录态：下载仓库后在仓库目录执行 `dbx upload --source personal`（按需征得同意后再跑） |
| `reference` | 什么都不装 | 说明"只能当参考"，给出 README 里的手动步骤建议，推荐换一个可装的结果 |

3. MCP 型安装完，要明确说："这一步只是生成了预填表单，**在客户端保存连接器后才算装好**"。可以帮用户把表单用 `start` 打开，或直接展示字段。
4. 装完 Skill 后如果用户想立刻验证，提示新开会话测试触发词（用 `skill_description` 里的用法）。

### 4) 卸载 / 管理
- `list.ps1`：中文列三组——已安装（含路径是否存在）、待手动保存（MCP 预填表）、收藏。
- 卸载：先 `uninstall.ps1 -Id ...`（dry-run）说明会移到哪个备份目录，同意后再 `-Apply`。MCP 型要提醒"客户端里的连接器需要你手动删除"。

## 回答风格
- 全程中文，结论先行；列表整齐、每条一行；不要贴大段原始 JSON。
- 不确定就说不确定；不要编造星数、更新时间、能力或安装命令——这些只能来自脚本返回。
- 搜索/详情脚本报错（如 GitHub 限流 403）时，原样翻译原因并给建议（等几分钟 / 配置只读 `GITHUB_TOKEN` 环境变量 / 改用索引模式）。

## 配置与数据（`config.json`、技能根目录）
- `indexUrl`：GitHub 仓库里 `index/plugins.json` 的 raw 地址（形如 `https://raw.githubusercontent.com/<你>/<仓库>/main/index/plugins.json`）。**为空时自动退化为实时 GitHub 检索**，开箱即用，但会受匿名限流（搜索 10 次/分钟、核心 60 次/小时）。
- `indexCacheHours`：索引缓存有效期（默认 24 小时）。
- `githubTokenEnv`：读取哪个环境变量作为 GitHub Token（默认 `GITHUB_TOKEN`）。匿名额度：搜索 10 次/分钟、核心 API 60 次/小时（每次 `detail.ps1` 会用 1 次 `/repos`，`install -Apply` 的 zipball 下载也会用 1 次）；经常用就设置一个只读 token（提到 30 次/分钟、5000 次/小时）。
- `skillsDir`：Skill 型插件的安装根目录（默认 `C:\Users\hp\DoubaoWork\skills`）。
- 运行期数据都在本目录：`data/index-cache.json`、`data/index-meta.json`、`data/installed.json`、`data/favorites.json`、`data/pending/*.json`、`backups/`。删除 `data/` 不影响脚本功能，只会清空台账与缓存。

## 安全红线
- **永远先 dry-run、展示计划、等用户确认，再 `-Apply`。**
- **绝不执行**从 README 抓到的安装命令（`npx`/`uvx`/`docker`/`curl | sh` 等）——它们只被写进连接器预填表和说明文字，由用户自己决定是否在客户端里启用。
- 不碰豆包工作客户端的内部数据目录（IndexedDB / Local Storage 等），不尝试自动写入连接器配置。
- 安装前若 `install.readme_flags` 含 `curl_pipe_sh`，或 `kind = reference`，要显著提示风险/不可装。
- 不做分享、不上架商店、不跨设备同步（本工具只服务本机）。

## 无脚本/无 PowerShell 环境时
若当前执行环境没有 `pwsh`（例如云主机 Linux 未装 PowerShell），可直接用 `curl` 访问 GitHub API（`https://api.github.com/search/repositories?q=...`、`/repos/{owner}/{repo}`）与 `raw.githubusercontent.com` 按同样规则判断并回答，但 `install.ps1` 的复制/备份/台账逻辑必须在装有 PowerShell 7 的 Windows 本机执行；此时把命令原文给用户让其在本机运行即可。