#requires -Version 7.0
# GitHub 插件市场 Skill · 公共函数（由其他脚本 dot-source）

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:SkillRoot = Split-Path -Parent $PSScriptRoot
$script:DataDir   = Join-Path $script:SkillRoot 'data'
$script:BackupDir = Join-Path $script:SkillRoot 'backups'
$script:PendingDir = Join-Path $script:DataDir 'pending'
$script:ConfigCache = $null

function Get-Cfg {
    if (-not $script:ConfigCache) {
        $p = Join-Path $script:SkillRoot 'config.json'
        if (-not (Test-Path -LiteralPath $p)) { throw "config.json 不存在：$p" }
        $script:ConfigCache = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
    }
    return $script:ConfigCache
}

function Initialize-Dirs {
    foreach ($d in @($script:DataDir, $script:BackupDir, $script:PendingDir)) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
}

function Read-JsonFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    return $raw | ConvertFrom-Json -AsHashtable -Depth 40
}

function Write-JsonFile([string]$Path, $Obj, [int]$Depth = 40) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = $Obj | ConvertTo-Json -Depth $Depth
    [System.IO.File]::WriteAllText($Path, $json, [System.Text.UTF8Encoding]::new($false))
}

function Write-OutputJson($Obj) {
    $json = $Obj | ConvertTo-Json -Depth 20
    [Console]::Out.WriteLine($json)
}

function Get-GitHubHeaders {
    $cfg = Get-Cfg
    $h = @{
        'User-Agent'            = 'doubao-github-plugin-market-skill'
        'Accept'                = 'application/vnd.github+json'
        'X-GitHub-Api-Version'  = '2022-11-28'
    }
    $envName = 'GITHUB_TOKEN'
    if ($cfg.ContainsKey('githubTokenEnv') -and $cfg.githubTokenEnv) { $envName = [string]$cfg.githubTokenEnv }
    $tok = [Environment]::GetEnvironmentVariable($envName)
    if ($tok) { $h['Authorization'] = "Bearer $tok" }
    return $h
}

function Invoke-GitHub([string]$PathOrUrl) {
    $url = $PathOrUrl
    if ($url -notmatch '^https?://') { $url = 'https://api.github.com' + $url }
    try {
        return Invoke-RestMethod -Uri $url -Headers (Get-GitHubHeaders) -TimeoutSec 30
    } catch {
        $status = $null
        try { $status = [int]$_.Exception.Response.StatusCode } catch { }
        if ($status -eq 403 -or $status -eq 429) {
            throw "GitHub API 限流或拒绝（HTTP $status）。请稍后再试，或配置只读 GITHUB_TOKEN 环境变量提高额度。原始信息：$($_.Exception.Message)"
        }
        if ($status -eq 404) { throw "GitHub 上找不到：$PathOrUrl" }
        throw "GitHub API 请求失败：$($_.Exception.Message)"
    }
}

# raw.githubusercontent 在本机偶发断连，统一用 curl.exe 拉取（Windows 10+ 自带）
function Get-GitHubToken {
    $envName = 'GITHUB_TOKEN'
    try { $cfg = Get-Cfg; if ($cfg.ContainsKey('githubTokenEnv') -and $cfg.githubTokenEnv) { $envName = [string]$cfg.githubTokenEnv } } catch { }
    return [Environment]::GetEnvironmentVariable($envName)
}

function Format-IsoDate($v) {
    if ($null -eq $v) { return '' }
    if ($v -is [datetime]) { return $v.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
    if ($v -is [datetimeoffset]) { return $v.UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ') }
    return [string]$v
}

# 拉取 raw 文件：raw.githubusercontent.com 偶发断连 → jsDelivr → GitHub API contents
function Get-RawText([string]$FullName, [string]$File, [int]$TimeoutSec = 12) {
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        $bad = { param($t) (-not $t) -or ($t -match '^\s*404: Not Found') -or ($t -match '^\s*\{\s*"message"\s*:\s*"Not Found"') }
        $urls = @(
            "https://raw.githubusercontent.com/$FullName/HEAD/$File",
            "https://cdn.jsdelivr.net/gh/$FullName@main/$File",
            "https://cdn.jsdelivr.net/gh/$FullName@master/$File"
        )
        foreach ($u in $urls) {
            try {
                Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                & curl.exe -fsSL --max-time $TimeoutSec -A 'doubao-github-plugin-market-skill' -o $tmp $u 2>$null
                if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmp) -and ((Get-Item -LiteralPath $tmp).Length -gt 0)) {
                    $txt = [System.IO.File]::ReadAllText($tmp, [System.Text.Encoding]::UTF8)
                    if (-not (& $bad $txt)) { return $txt }
                }
            } catch { }
        }
        # 最后兜底：GitHub API contents（走 api.github.com）
        $tok = Get-GitHubToken
        $apiArgs = @('-fsSL', '--max-time', "$TimeoutSec", '-H', 'Accept: application/vnd.github.raw', '-A', 'doubao-github-plugin-market-skill', '-o', $tmp)
        if ($tok) { $apiArgs += @('-H', "Authorization: Bearer $tok") }
        $apiArgs += "https://api.github.com/repos/$FullName/contents/$File"
        try {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            & curl.exe @apiArgs 2>$null
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmp)) {
                $txt = [System.IO.File]::ReadAllText($tmp, [System.Text.Encoding]::UTF8)
                if (-not (& $bad $txt)) { return $txt }
            }
        } catch { }
        return $null
    } catch {
        return $null
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# 下载仓库 zip（Skill 型安装用）：api zipball → codeload → github archive，逐个重试
function Save-GitHubZip([string]$FullName, [string]$DestZip) {
    $urls = @(
        "https://api.github.com/repos/$FullName/zipball/HEAD",
        "https://codeload.github.com/$FullName/zip/HEAD",
        "https://github.com/$FullName/archive/HEAD.zip"
    )
    $tok = Get-GitHubToken
    foreach ($u in $urls) {
        Remove-Item -LiteralPath $DestZip -Force -ErrorAction SilentlyContinue
        $a = @('-fsSL', '--max-time', '300', '-A', 'doubao-github-plugin-market-skill', '-o', $DestZip)
        if ($u -like 'https://api.github.com/*' -and $tok) { $a += @('-H', "Authorization: Bearer $tok") }
        $a += $u
        try { & curl.exe @a 2>$null } catch { continue }
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $DestZip) -and ((Get-Item -LiteralPath $DestZip).Length -gt 1000)) {
            $fs = [System.IO.File]::OpenRead($DestZip)
            try { $b = New-Object byte[] 2; [void]$fs.Read($b, 0, 2) } finally { $fs.Close() }
            if ($b[0] -eq 0x50 -and $b[1] -eq 0x4B) { return $true }
        }
    }
    return $false
}

function Get-Frontmatter([string]$md) {
    $fm = @{}
    if (-not $md) { return $fm }
    $m = [regex]::Match($md, '(?s)^---\r?\n(.*?)\r?\n---')
    if (-not $m.Success) { return $fm }
    foreach ($line in ($m.Groups[1].Value -split '\r?\n')) {
        $kv = [regex]::Match($line, '^([A-Za-z0-9_-]+):\s*(.*)$')
        if ($kv.Success) { $fm[$kv.Groups[1].Value] = $kv.Groups[2].Value.Trim().Trim('"', "'") }
    }
    return $fm
}

function Split-CommandLine([string]$line) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($line, '"([^"]*)"|''([^'']*)''|(\S+)')) {
        if ($m.Groups[1].Success) { $out.Add($m.Groups[1].Value) }
        elseif ($m.Groups[2].Success) { $out.Add($m.Groups[2].Value) }
        else { $out.Add($m.Groups[3].Value) }
    }
    return $out.ToArray()
}

function Get-CleanPlaceholderArgs($ArgList) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($raw in @($ArgList)) {
        $a = [string]$raw
        if ($a -match '^\$\{[A-Za-z0-9_]+\}$' -or $a -match '^%[A-Za-z0-9_]+%$' -or $a -match '^<[^>]+>$') {
            if ($out.Count -gt 0 -and $out[$out.Count - 1] -match '^--(prefix|dir|cache|cwd|root|data-dir)$') { $out.RemoveAt($out.Count - 1) }
            continue
        }
        if ($a -match '\$\{[A-Za-z0-9_]+\}' -or $a -match '%[A-Za-z0-9_]+%') { continue }
        $out.Add($a)
    }
    return $out.ToArray()
}

function Add-NpxYes([string]$command, $ArgList) {
    $arr = @($ArgList)
    if ($command -ne 'npx') { return $arr }
    if ($arr -contains '-y' -or $arr -contains '--yes') { return $arr }
    $first = $arr | Where-Object { $_ -and -not ([string]$_).StartsWith('-') } | Select-Object -First 1
    if ($first -and ([string]$first -notmatch '^(\.|/|[A-Za-z]:)') -and -not ([string]$first).StartsWith('@modelcontextprotocol/inspector')) {
        return (@('-y') + $arr)
    }
    return $arr
}

function Get-InstallFromMcpJson([string]$mcpJson) {
    if (-not $mcpJson) { return $null }
    try { $mj = $mcpJson | ConvertFrom-Json -AsHashtable -Depth 20 } catch { return $null }
    $servers = $null
    if ($mj.ContainsKey('mcpServers') -and $mj.mcpServers) { $servers = $mj.mcpServers }
    elseif ($mj.ContainsKey('servers') -and $mj.servers) { $servers = $mj.servers }
    if (-not $servers -or $servers -isnot [System.Collections.IDictionary]) { return $null }
    foreach ($key in @($servers.Keys)) {
        $s = $servers[$key]
        if ($s -isnot [System.Collections.IDictionary]) { continue }
        if ($s.ContainsKey('url') -and $s.url -and ([string]$s.url) -match '^https?://' -and ([string]$s.url) -notmatch '\$\{') {
            $t = 'streamable-http'
            if ($s.ContainsKey('type') -and $s.type) { $t = [string]$s.type }
            return @{ kind = 'mcp-http'; remote_url = [string]$s.url; transport = $t }
        }
        if ($s.ContainsKey('command') -and $s.command -and ([string]$s.command) -notmatch '\$\{|%[A-Za-z0-9_]+%') {
            $rawArgs = @(); if ($s.ContainsKey('args') -and $s.args) { $rawArgs = @($s.args) }
            $clean = @(Get-CleanPlaceholderArgs $rawArgs)
            $a2 = @(Add-NpxYes ([string]$s.command) $clean)
            return @{ kind = 'mcp-stdio'; command = [string]$s.command; args = $a2; registry_type = 'mcp.json' }
        }
    }
    return $null
}

function Get-InstallCommands([string]$readme, [string]$pkgText) {
    $found = New-Object System.Collections.Generic.List[object]
    if ($readme) {
        foreach ($bm in [regex]::Matches($readme, '(?s)```[a-zA-Z0-9_-]*\r?\n(.*?)```')) {
            foreach ($rawLine in ($bm.Groups[1].Value -split '\r?\n')) {
                $line = $rawLine.Trim()
                if (-not $line) { continue }
                if ($line -match '\s#' -or $line.StartsWith('#') -or (($line -replace 'https?://', '') -match '[;&|]{1,2}\s*\S')) { continue }
                $item = $null
                if ($line -match '^(npx|pnpm\s+dlx)\s+') {
                    $t = Split-CommandLine ($line -replace '^pnpm\s+dlx\s+', 'npx ')
                    $item = @{ registryType = 'npm'; command = 'npx'; args = @($t | Select-Object -Skip 1) }
                } elseif ($line -match '^(uvx|pipx\s+run)\s+') {
                    $t = Split-CommandLine ($line -replace '^pipx\s+run\s+', 'uvx ')
                    $item = @{ registryType = 'pypi'; command = 'uvx'; args = @($t | Select-Object -Skip 1) }
                } elseif ($line -match '^docker\s+run\s+') {
                    $t = Split-CommandLine $line
                    $dArgs = @($t | Select-Object -Skip 1)
                    $hasI = @($dArgs | Where-Object { $_ -eq '-i' -or $_ -eq '--interactive' -or $_ -eq 'stdio' }).Count -gt 0
                    $hasD = @($dArgs | Where-Object { $_ -eq '-d' -or $_ -eq '--detach' }).Count -gt 0
                    if ($hasI -and -not $hasD) { $item = @{ registryType = 'oci'; command = 'docker'; args = $dArgs } }
                }
                if ($item) { $found.Add($item) }
            }
        }
    }
    if ($found.Count -eq 0 -and $pkgText) {
        try {
            $p = $pkgText | ConvertFrom-Json -AsHashtable
            if ($p.ContainsKey('bin') -and $p.bin -and $p.ContainsKey('name') -and $p.name) {
                $found.Add(@{ registryType = 'npm'; command = 'npx'; args = @('-y', [string]$p.name) })
            }
        } catch { }
    }
    $seen = @{}
    $filtered = @()
    foreach ($f in $found) {
        $aList = @($f.args | Where-Object { $_ -and -not ([string]$_).StartsWith('#') -and ([string]$_ -notmatch '^<.*>$') })
        $pkg = $aList | Where-Object { -not ([string]$_).StartsWith('-') } | Select-Object -First 1
        if (-not $pkg) { continue }
        if ([string]$pkg -match '^(skills|degit|yo|ccusage|create-[\w-]+|@anthropic-ai/claude-code|@modelcontextprotocol/inspector)(@.*)?$') { continue }
        # 安装器/维护类子命令不是服务器启动命令
        if (@($aList | Where-Object { [string]$_ -match '^(install|install-addon|add|remove|upgrade|update|init|create|setup|onboard|doctor|login|logout|auth|skills|configure)$' }).Count -gt 0) { continue }
        $joined = "$($f.command) $((@($aList)) -join ' ')"
        if ($joined -match '\b(tsc|eslint|prettier|vitest|jest|tsx|nodemon|vite)\b') { continue }
        $bad = $false
        foreach ($a in @($aList)) { $sa = [string]$a; if ($sa -notmatch '^@' -and $sa -match '[<>{}]') { $bad = $true; break } }
        if ($bad) { continue }
        $a2 = @(Add-NpxYes ([string]$f.command) @($aList))
        $joined = "$($f.command) $($a2 -join ' ')"
        if ($seen.ContainsKey($joined)) { continue }
        $seen[$joined] = $true
        $filtered += @{ registryType = $f.registryType; command = $f.command; args = $a2 }
    }
    # 只保留看起来是 MCP 的命令（包名/参数里带 mcp 或 modelcontextprotocol），最多 2 条
    $mcpish = @($filtered | Where-Object { "$($_.command) $($_.args -join ' ')" -match 'mcp|modelcontextprotocol' })
    return @($mcpish | Select-Object -First 2)
}

# 只认「像 MCP 端点」的 URL，避免把文档站链接（docs.xxx/mcp）当成服务地址
function Get-RemoteUrl([string]$text) {
    if (-not $text) { return $null }
    foreach ($m in [regex]::Matches($text, 'https?://[^\s"''`<>\)\]]+/mcp/?(?=["''\s`<>\)\]]|$)', 'IgnoreCase')) {
        $u = $m.Value -replace '/$', ''
        if ($u -match '[?#=]') { continue }
        try { $uri = [uri]$u } catch { continue }
        $hostName = $uri.Host.ToLowerInvariant()
        if ($hostName -match '(^|\.)(docs?|documentation|wiki|help|blog|guide|guides)\.') { continue }
        if ($hostName -eq 'github.com' -or $hostName.EndsWith('.github.com') -or $hostName.EndsWith('githubusercontent.com')) { continue }
        if ($hostName -eq 'modelcontextprotocol.io' -or $hostName.EndsWith('.modelcontextprotocol.io')) { continue }
        if ($hostName -match '(^|\.)(pypi\.org|npmjs\.com|npms\.io|crates\.io|central\.sonatype\.com|huggingface\.co|shields\.io|github\.io|reddit\.com|twitter\.com|x\.com|youtube\.com|youtu\.be|medium\.com|dev\.to|stackoverflow\.com|discord\.gg|discord\.com|linkedin\.com|wikipedia\.org|awesome\.re|producthunt\.com|codecov\.io|coveralls\.io|codacy\.com|sonarcloud\.io|scorecard\.dev)$') { continue }
        if ($hostName -match 'example\.(com|org)|^localhost$|^127\.|your-?domain|your-?server|yourhost') { continue }
        $path = $uri.AbsolutePath.ToLowerInvariant()
        if ($path -match '/(docs?|documentation|wiki|blog|guides?|configuration|reference|cli|changelog|releases?|issues?|blob|tree|project|artifact|package|packages|r|u|user|users|org|company|status|servers|server|listings|directory)/') { continue }
        if ($path -match '/(docs?|documentation|wiki|blog|guides?|configuration|reference|project|artifact|package|r)$') { continue }
        return $u
    }
    return $null
}

$script:EnvDeny = @('README','API','URL','HTTP','HTTPS','JSON','MCP','STDIO','SSE','MIT','TODO','NOTE','CLI','SDK','NODE','PATH','LLM','REST','YAML','HTML','CSS','UUID','OAUTH','CORS','TLS','SSL','DNS','IDE','UI','AI','ENV','PID','CPU','RAM','SSH','GIT','PR','CI','CD','WSL','MAC','WINDOWS','LINUX','DOCKER','PYTHON','TYPESCRIPT','JAVASCRIPT','JAVA','RUST','GO','SQL','CSV','PDF','PNG','JPG')

function Get-EnvHints([string]$readme) {
    $hints = @()
    if (-not $readme) { return $hints }
    $counts = @{}
    foreach ($m in [regex]::Matches($readme, '\b([A-Z][A-Z0-9_]{3,40})\b')) {
        $name = $m.Groups[1].Value
        if ($script:EnvDeny -contains $name) { continue }
        if ($name -notmatch '_') { continue }
        if ($name -notmatch '(KEY|TOKEN|SECRET|ID|URL|URI|HOST|PORT|PATH|DIR|PASSWORD|PASS|USER|NAME|ENDPOINT|REGION|ENV|DSN)$') { continue }
        if ($counts.ContainsKey($name)) { $counts[$name]++ } else { $counts[$name] = 1 }
    }
    $hints = @($counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 6 | ForEach-Object { $_.Key })
    return $hints
}

function Get-Slug([string]$text) {
    if (-not $text) { return 'plugin' }
    $s = $text.ToLowerInvariant() -replace '[^a-z0-9]+', '-'
    $s = $s.Trim('-')
    if (-not $s) { $s = 'plugin' }
    if ($s.Length -gt 48) { $s = $s.Substring(0, 48).Trim('-') }
    return $s
}

function Get-DetectedInstall([string]$fullName, [string]$readme, [string]$skillMd, [string]$pkgText, [string]$pluginJson, [string]$mcpJson, [string]$name = '', [string]$description = '', $topics = @()) {
    $install = @{ kind = 'reference' }
    if ($skillMd) {
        $fm = Get-Frontmatter $skillMd
        $install.kind = 'skill'
        if ($fm.ContainsKey('name') -and $fm.name) { $install.skill_name = $fm.name } else { $install.skill_name = ($fullName -split '/')[-1] }
        if ($fm.ContainsKey('description') -and $fm.description) { $install.skill_description = $fm.description }
    } elseif ($pluginJson -and $mcpJson) {
        $isDoubao = $false
        try {
            $pj = $pluginJson | ConvertFrom-Json -AsHashtable
            if ($pj.ContainsKey('extensions') -and $pj.extensions -and $pj.extensions.ContainsKey('com.doubao')) { $isDoubao = $true }
        } catch { }
        if ($isDoubao) {
            $install.kind = 'doubao-plugin'
            $install.has_doubao_ext = $true
        } else {
            # 通用 agent 插件包（plugin.json + mcp.json）：按 mcp.json 里声明的 server 来装
            $fromMcp = Get-InstallFromMcpJson $mcpJson
            if ($fromMcp) { foreach ($k in $fromMcp.Keys) { $install[$k] = $fromMcp[$k] } }
        }
    } else {
        $hay = "$name $description $((@($topics)) -join ' ')"
        $mcpRelated = ($hay -match '\bmcp\b') -or ($hay -match 'model[- ]context[- ]protocol') -or ($hay -match 'modelcontextprotocol')
        if ($mcpRelated) {
            $remote = Get-RemoteUrl $readme
            if ($remote) {
                $install.kind = 'mcp-http'
                $install.remote_url = $remote
                $install.transport = 'streamable-http'
            } else {
                $cmds = @(Get-InstallCommands $readme $pkgText)
                if ($cmds.Count -gt 0) {
                    $install.kind = 'mcp-stdio'
                    $install.registry_type = $cmds[0].registryType
                    $install.command = $cmds[0].command
                    $install.args = @($cmds[0].args)
                    if ($cmds.Count -gt 1) { $install.alt = $cmds[1] }
                }
            }
        }
    }
    $envH = Get-EnvHints $readme
    if ($envH.Count -gt 0) { $install.env_hint = @($envH) }
    if ($readme -and $readme -match '(curl|wget)[^\r\n]{0,120}\|\s*(ba)?sh\b') { $install.readme_flags = @('curl_pipe_sh') }
    return $install
}

function Get-Index([switch]$Force) {
    $cfg = Get-Cfg
    Initialize-Dirs
    $cache = Join-Path $script:DataDir 'index-cache.json'
    $metaPath = Join-Path $script:DataDir 'index-meta.json'
    $url = ''
    if ($cfg.ContainsKey('indexUrl') -and $cfg.indexUrl) { $url = [string]$cfg.indexUrl }
    if ([string]::IsNullOrWhiteSpace($url)) { return $null }

    $meta = Read-JsonFile $metaPath
    $maxAgeH = 24.0
    if ($cfg.ContainsKey('indexCacheHours') -and $cfg.indexCacheHours) { $maxAgeH = [double]$cfg.indexCacheHours }
    $fresh = $false
    if (-not $Force -and $meta -and (Test-Path -LiteralPath $cache)) {
        try {
            $ageH = ((Get-Date) - [datetime]$meta.fetched_at).TotalHours
            if ($ageH -lt $maxAgeH) { $fresh = $true }
        } catch { }
    }
    if (-not $fresh) {
        $tmp = "$cache.tmp"
        $okDl = $false
        $variants = @($url)
        $mm = [regex]::Match($url, '^https?://raw\.githubusercontent\.com/([^/]+)/([^/]+)/([^/]+)/(.+)$')
        if ($mm.Success) { $variants += "https://cdn.jsdelivr.net/gh/$($mm.Groups[1].Value)/$($mm.Groups[2].Value)@$($mm.Groups[3].Value)/$($mm.Groups[4].Value)" }
        # 镜像轮询（每轮 raw → jsDelivr 各试一次，重试更快）：raw 偶发断连/卡住时尽快落到 jsDelivr
        for ($round = 0; $round -lt 3 -and -not $okDl; $round++) {
            foreach ($vu in $variants) {
                if ($okDl) { break }
                try {
                    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
                    & curl.exe -fsSL --connect-timeout 8 --max-time 100 --speed-limit 1500 --speed-time 15 -A 'doubao-github-plugin-market-skill' -o $tmp $vu 2>$null
                    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $tmp) -and ((Get-Item -LiteralPath $tmp).Length -gt 50)) { $okDl = $true }
                } catch { }
                if (-not $okDl) { Start-Sleep -Seconds 2 }
            }
        }
        if ($okDl) {
            Move-Item -LiteralPath $tmp -Destination $cache -Force
            $d = Read-JsonFile $cache
            Write-JsonFile $metaPath @{ fetched_at = (Get-Date).ToString('o'); url = $url; generated_at = $d.generated_at; total = $d.entries.Count }
            $meta = Read-JsonFile $metaPath
        } elseif (Test-Path -LiteralPath $cache) {
            Write-Warning '远端索引下载失败，使用本机过期缓存'
        } else {
            throw "无法获取远端索引：$url"
        }
    }
    $d = Read-JsonFile $cache
    return @{ meta = $meta; entries = $d.entries; generated_at = $d.generated_at; stats = $d.stats }
}

function Get-Detail([string]$FullName) {
    if (-not $FullName) { throw '缺少插件标识（owner/repo）' }
    try {
        $repo = Invoke-GitHub "/repos/$FullName"
    } catch {
        # GitHub API 限流/断连时退回本机索引缓存里的条目（若曾收录过），保证还能看信息、能安装
        $apiErr = $_
        $hit = $null
        try {
            $idx = Get-Index
            if ($idx) { $hit = $idx.entries | Where-Object { $_.full_name -ieq $FullName } | Select-Object -First 1 }
        } catch { }
        if ($hit -and $hit.install) {
            return @{
                id = [string]$hit.id; full_name = [string]$hit.full_name; name = [string]$hit.name; owner = [string]$hit.owner
                url = [string]$hit.url; description = [string]$hit.description; stars = [int]$hit.stars; forks = [int]$hit.forks
                open_issues = $null; pushed_at = Format-IsoDate $hit.pushed_at; created_at = Format-IsoDate $hit.created_at
                license = [string]$hit.license; archived = [bool]$hit.archived; topics = @($hit.topics); language = [string]$hit.language
                homepage = [string]$hit.homepage; default_branch = ''
                install = $hit.install; install_source = 'index'
                has_readme = $false; has_skill_md = ([string]$hit.install.kind -eq 'skill'); skill_md_head = ''
                readme_excerpt = ''; readme_length = 0
                detail_note = "GitHub API 暂时不可用（限流或网络），以下详情来自本机索引缓存。原始错误：$apiErr"
            }
        }
        throw $apiErr
    }
    $fn = [string]$repo.full_name
    $readme = Get-RawText $fn 'README.md'
    if (-not $readme) { $readme = Get-RawText $fn 'readme.md' }
    if (-not $readme) { $readme = Get-RawText $fn 'README.markdown' }
    $skillMd = Get-RawText $fn 'SKILL.md'
    $pkgText = Get-RawText $fn 'package.json'
    $pluginJson = Get-RawText $fn 'plugin.json'
    $mcpJson = Get-RawText $fn 'mcp.json'

    $install = Get-DetectedInstall $fn $readme $skillMd $pkgText $pluginJson $mcpJson -name ([string]$repo.name) -description ([string]$repo.description) -topics @($repo.topics)
    $lic = ''
    if ($repo.license -and $repo.license.spdx_id -and $repo.license.spdx_id -ne 'NOASSERTION') { $lic = [string]$repo.license.spdx_id }

    return @{
        id              = $fn.ToLowerInvariant()
        full_name       = $fn
        name            = [string]$repo.name
        owner           = [string]$repo.owner.login
        url             = [string]$repo.html_url
        description     = [string]$repo.description
        stars           = [int]$repo.stargazers_count
        forks           = [int]$repo.forks_count
        open_issues     = [int]$repo.open_issues_count
        pushed_at       = Format-IsoDate $repo.pushed_at
        created_at      = Format-IsoDate $repo.created_at
        license         = $lic
        archived        = [bool]$repo.archived
        topics          = @($repo.topics)
        language        = [string]$repo.language
        homepage        = [string]$repo.homepage
        default_branch  = [string]$repo.default_branch
        install         = $install
        has_readme      = [bool]$readme
        has_skill_md    = [bool]$skillMd
        skill_md_head   = if ($skillMd) { $skillMd.Substring(0, [Math]::Min(1500, $skillMd.Length)) } else { '' }
        readme_excerpt  = if ($readme) { $readme.Substring(0, [Math]::Min(6000, $readme.Length)) } else { '' }
        readme_length   = if ($readme) { $readme.Length } else { 0 }
    }
}

function Get-InstalledLedger {
    Initialize-Dirs
    $p = Join-Path $script:DataDir 'installed.json'
    $ledger = Read-JsonFile $p
    if (-not $ledger) { $ledger = @{ updated_at = ''; items = @{} } }
    if (-not $ledger.ContainsKey('items') -or -not $ledger.items) { $ledger.items = @{} }
    return $ledger
}

function Save-InstalledLedger($Ledger) {
    $Ledger.updated_at = (Get-Date).ToString('o')
    Write-JsonFile (Join-Path $script:DataDir 'installed.json') $Ledger
}

function Get-Favorites {
    Initialize-Dirs
    $p = Join-Path $script:DataDir 'favorites.json'
    $f = Read-JsonFile $p
    if (-not $f) { $f = @{ items = @() } }
    if (-not $f.ContainsKey('items') -or -not $f.items) { $f.items = @() }
    return $f
}