#requires -Version 7.0
<#
.SYNOPSIS
  安装一个插件（按类型：Skill 型直接复制到用户 Skills 目录；MCP 型生成自定义连接器预填表）。
.DESCRIPTION
  默认只输出「安装计划」（dry-run），不修改任何东西；加 -Apply 才真正执行。
  -Id 支持 owner/repo 或 GitHub 仓库链接。
#>
param(
    [Parameter(Mandatory = $true)][string]$Id,
    [switch]$Apply
)

. "$PSScriptRoot\common.ps1"

$full = $Id.Trim()
$m = [regex]::Match($full, 'github\.com/([^/\s]+)/([^/\s#?]+)')
if ($m.Success) { $full = "$($m.Groups[1].Value)/$($m.Groups[2].Value -replace '\.git$', '')" }
if ($full -notmatch '^[^/\s]+/[^/\s]+$') {
    Write-OutputJson ([ordered]@{ ok = $false; error = "Id 需为 owner/repo 或 GitHub 仓库链接，收到：$Id" })
    exit 0
}

try { $d = Get-Detail $full } catch {
    Write-OutputJson ([ordered]@{ ok = $false; error = [string]$_.Exception.Message })
    exit 0
}

$cfg = Get-Cfg
$skillsDir = if ($cfg.skillsDir) { [string]$cfg.skillsDir } else { Join-Path $HOME 'DoubaoWork\skills' }
$install = $d.install
$kind = [string]$install.kind
$slugSource = $d.name
if ($kind -eq 'skill' -and $install.skill_name) { $slugSource = [string]$install.skill_name }
$slug = Get-Slug $slugSource
$ledger = Get-InstalledLedger

switch ($kind) {
    'skill' {
        $target = Join-Path $skillsDir $slug
        $existing = Test-Path -LiteralPath $target
        $backup = if ($existing) { Join-Path $script:BackupDir ("{0}-{1}" -f $slug, (Get-Date -Format 'yyyyMMdd-HHmmss')) } else { '' }
        $plan = [ordered]@{
            ok = $true; dry_run = (-not $Apply); kind = 'skill'; id = $d.id; full_name = $d.full_name; name = $d.name; slug = $slug
            skill_name = [string]$install.skill_name
            target = $target
            actions = @(
                [ordered]@{ action = 'download'; url = "https://github.com/$($d.full_name)/archive/HEAD.zip" }
                if ($existing) { [ordered]@{ action = 'backup_existing'; from = $target; to = $backup } }
                [ordered]@{ action = 'extract_to_skills_dir'; to = $target }
            )
            note = '安装后新开一个会话（或新任务）即可加载该 Skill。'
        }
        if (-not $Apply) { Write-OutputJson $plan; exit 0 }

        $tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("gpm-" + [guid]::NewGuid().ToString('N').Substring(0, 10))
        New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
        $zip = Join-Path $tmpRoot 'repo.zip'
        $exp = Join-Path $tmpRoot 'ex'
        try {
            if (-not (Save-GitHubZip $d.full_name $zip)) { throw "下载失败：$($d.full_name) 的仓库压缩包（已依次尝试 GitHub API、codeload、archive 三个通道）。网络较慢时可稍后重试，或在浏览器打开 $($d.url) 手动下载。" }
            Expand-Archive -LiteralPath $zip -DestinationPath $exp -Force
            $inner = Get-ChildItem -LiteralPath $exp -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'SKILL.md') } | Select-Object -First 1
            if (-not $inner) { $inner = Get-ChildItem -LiteralPath $exp -Recurse -Filter 'SKILL.md' -File | Select-Object -First 1 | ForEach-Object { $_.Directory } }
            if (-not $inner) { throw '仓库里没找到根目录 SKILL.md，可能不是标准 Skill 包，已中止（未改动任何文件）。' }

            if (-not (Test-Path -LiteralPath $skillsDir)) { New-Item -ItemType Directory -Path $skillsDir -Force | Out-Null }
            if ($existing) {
                Initialize-Dirs
                Move-Item -LiteralPath $target -Destination $backup -Force
            }
            # 直接「改名搬过去」而不是逐文件复制：避免 Copy-Item 递归时同名子目录冲突
            Move-Item -LiteralPath $inner.FullName -Destination $target
            if (-not (Test-Path -LiteralPath (Join-Path $target 'SKILL.md'))) { throw '搬移后未找到 SKILL.md，安装失败。' }

            $ledger.items[$d.id] = [ordered]@{
                id = $d.id; full_name = $d.full_name; name = $d.name; kind = 'skill'; slug = $slug
                path = $target; status = 'installed'; installed_at = (Get-Date).ToString('o')
                source_url = $d.url; pushed_at = $d.pushed_at; backup = $backup
            }
            Save-InstalledLedger $ledger
            Write-OutputJson ([ordered]@{
                ok = $true; installed = $true; kind = 'skill'; id = $d.id; slug = $slug; target = $target; backup = $backup
                message = "已安装到 $target。新开一个会话即可加载该 Skill。"
            })
        } catch {
            Write-OutputJson ([ordered]@{ ok = $false; error = [string]$_.Exception.Message })
        } finally {
            Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
        exit 0
    }

    'mcp-stdio' {
        $cmd = [string]$install.command
        $cmdArgs = @($install.args)
        if (-not $cmd -or $cmdArgs.Count -eq 0) {
            Write-OutputJson ([ordered]@{ ok = $false; error = '没有解析出可用的启动命令（npx/uvx/docker），无法生成连接器配置。请查看详情页的 README 摘录后手动配置。' })
            exit 0
        }
        $envList = @()
        if ($install.env_hint) { $envList = @($install.env_hint) }
        $envMap = [ordered]@{}
        foreach ($en in $envList) { $envMap[$en] = '' }
        $slugConn = Get-Slug ("$($d.name)-mcp")
        $connector = [ordered]@{
            name = $slugConn; transport = 'STDIO'; command = $cmd; args = $cmdArgs; env = @($envList)
        }
        $snippet = [ordered]@{ mcpServers = [ordered]@{ $slugConn = [ordered]@{ command = $cmd; args = $cmdArgs; env = $envMap } } }
        $pendingFile = Join-Path $script:PendingDir ("$slugConn.json")
        $pending = [ordered]@{
            id = $d.id; full_name = $d.full_name; name = $d.name; kind = 'mcp-stdio'; slug = $slugConn
            connector = $connector; env_hint = @($envList); mcpServers_snippet = $snippet
            source_url = $d.url; created_at = (Get-Date).ToString('o')
            steps = @(
                '打开 豆包工作 → 左侧「插件·技能·伙伴」→ 插件 → 右上角「+ 添加」→「新建自定义连接器」',
                "服务器名称：$slugConn",
                '传输类型：STDIO（本地命令）',
                ("运行命令：{0}；参数：{1}" -f $cmd, ($cmdArgs -join ' '))
                if ($envList.Count -gt 0) { '环境变量（逐条添加，值需你到对应服务申请）：' + ($envList -join ', ') } else { '环境变量：无需填写（若对方服务要求 token，以 README 为准）' }
                '保存后即可在对话里调用该连接器'
            )
        }
        if (-not $Apply) {
            Write-OutputJson ([ordered]@{
                ok = $true; dry_run = $true; kind = 'mcp-stdio'; id = $d.id; full_name = $d.full_name
                connector = $connector; env_hint = @($envList); mcpServers_snippet = $snippet
                actions = @([ordered]@{ action = 'write_pending_form'; to = $pendingFile })
                note = 'MCP 型插件无法由脚本写入豆包工作客户端，将生成一份预填表单，由你在「新建自定义连接器」里保存。'
            })
            exit 0
        }
        Initialize-Dirs
        Write-JsonFile $pendingFile $pending
        $ledger.items[$d.id] = [ordered]@{
            id = $d.id; full_name = $d.full_name; name = $d.name; kind = 'mcp-stdio'; slug = $slugConn
            status = 'pending-manual'; pending_file = $pendingFile; installed_at = (Get-Date).ToString('o'); source_url = $d.url
        }
        Save-InstalledLedger $ledger
        Write-OutputJson ([ordered]@{
            ok = $true; installed = $false; status = 'pending-manual'; kind = 'mcp-stdio'; id = $d.id
            connector = $connector; env_hint = @($envList); mcpServers_snippet = $snippet
            pending_file = $pendingFile; steps = $pending.steps
            message = '已生成预填表。请在豆包工作「新建自定义连接器」里按字段保存，保存后即生效。'
        })
        exit 0
    }

    'mcp-http' {
        $url = [string]$install.remote_url
        $slugConn = Get-Slug ("$($d.name)-mcp")
        $connector = [ordered]@{ name = $slugConn; transport = 'HTTP'; url = $url; headers = @() }
        $snippet = [ordered]@{ mcpServers = [ordered]@{ $slugConn = [ordered]@{ type = 'streamable-http'; url = $url } } }
        $pendingFile = Join-Path $script:PendingDir ("$slugConn.json")
        $pending = [ordered]@{
            id = $d.id; full_name = $d.full_name; name = $d.name; kind = 'mcp-http'; slug = $slugConn
            connector = $connector; mcpServers_snippet = $snippet; source_url = $d.url; created_at = (Get-Date).ToString('o')
            steps = @(
                '打开 豆包工作 → 左侧「插件·技能·伙伴」→ 插件 → 右上角「+ 添加」→「新建自定义连接器」',
                "服务器名称：$slugConn",
                '传输类型：HTTP',
                "服务器 URL：$url",
                '如需鉴权，在「自定义 Headers」里按 README 添加（如 Authorization: Bearer xxx）'
            )
        }
        if (-not $Apply) {
            Write-OutputJson ([ordered]@{
                ok = $true; dry_run = $true; kind = 'mcp-http'; id = $d.id; full_name = $d.full_name
                connector = $connector; mcpServers_snippet = $snippet
                actions = @([ordered]@{ action = 'write_pending_form'; to = $pendingFile })
                note = 'MCP 型插件无法由脚本写入豆包工作客户端，将生成一份预填表单，由你在「新建自定义连接器」里保存。'
            })
            exit 0
        }
        Initialize-Dirs
        Write-JsonFile $pendingFile $pending
        $ledger.items[$d.id] = [ordered]@{
            id = $d.id; full_name = $d.full_name; name = $d.name; kind = 'mcp-http'; slug = $slugConn
            status = 'pending-manual'; pending_file = $pendingFile; installed_at = (Get-Date).ToString('o'); source_url = $d.url
        }
        Save-InstalledLedger $ledger
        Write-OutputJson ([ordered]@{
            ok = $true; installed = $false; status = 'pending-manual'; kind = 'mcp-http'; id = $d.id
            connector = $connector; mcpServers_snippet = $snippet; pending_file = $pendingFile; steps = $pending.steps
            message = '已生成预填表。请在豆包工作「新建自定义连接器」里按字段保存，保存后即生效。'
        })
        exit 0
    }

    'doubao-plugin' {
        Write-OutputJson ([ordered]@{
            ok = $true; installable = $true; kind = 'doubao-plugin'; id = $d.id; dry_run = (-not $Apply)
            actions = @([ordered]@{ action = 'manual'; tool = 'dbx'; command = 'dbx upload --source personal' })
            note = '这是豆包标准插件包。需要本机 dbx 登录态，下载仓库后在仓库目录执行 dbx upload --source personal（自动安装启用）。本轮未自动执行。'
        })
        exit 0
    }

    default {
        Write-OutputJson ([ordered]@{
            ok = $true; installable = $false; kind = 'reference'; id = $d.id; full_name = $d.full_name
            message = '这个仓库不是 Skill，也没有识别出可直接接入的 MCP 启动命令或远程地址，只能作为参考。'
            guidance = @(
                '如果 README 里说明了需要自建服务 / 编译 / 下载二进制，请按 README 手动部署后用「新建自定义连接器」接入',
                '可以换一个关键词再搜，或在结果里挑带「可安装」标记的条目'
            )
            detail = $d.url
        })
        exit 0
    }
}