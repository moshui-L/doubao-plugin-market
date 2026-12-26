#requires -Version 7.0
<#
.SYNOPSIS
  搜索 GitHub 上的 MCP 服务器 / Skill / 插件。
.DESCRIPTION
  优先读取 curated 索引（若 config.json 配了 indexUrl 且本机有缓存），未配置索引时自动走 GitHub Search API 实时检索。
  输出 JSON：{ ok, mode, terms, filters, total_matched, returned, items[] }
#>
param(
    [Parameter(Mandatory = $true)][string]$Query,
    [ValidateSet('all', 'mcp', 'skill', 'plugin', 'reference')][string]$Type = 'all',
    [switch]$Official,
    [ValidateSet('relevance', 'stars', 'new', 'trust')][string]$Sort = 'relevance',
    [int]$Limit = 10,
    [switch]$RefreshIndex,
    [switch]$LiveOnly
)

. "$PSScriptRoot\common.ps1"

$zhMap = [ordered]@{
    '电子表格' = 'excel spreadsheet'; '表格' = 'excel spreadsheet'; '文档' = 'document'; '图片' = 'image'; '图像' = 'image';
    '视频' = 'video'; '音频' = 'audio'; '音乐' = 'music'; '数据库' = 'database'; '网页' = 'web'; '爬虫' = 'crawler scraping';
    '浏览器' = 'browser'; '搜索' = 'search'; '邮件' = 'email'; '日历' = 'calendar'; '地图' = 'map'; '笔记' = 'notes';
    '知识库' = 'knowledge base'; '翻译' = 'translate'; '天气' = 'weather'; '文件' = 'filesystem file'; '代码' = 'code';
    '终端' = 'terminal'; '向量' = 'vector'; '思维导图' = 'mindmap'; '设计' = 'design'; '图表' = 'chart'; '发票' = 'invoice';
    '支付' = 'payment'; '监控' = 'monitor'; '日志' = 'log'; '部署' = 'deploy'; '测试' = 'test'; '安全' = 'security'
}

function ConvertTo-Terms([string]$q) {
    $t = $q.ToLowerInvariant()
    foreach ($k in $zhMap.Keys) {
        if ($t.Contains($k)) { $t = $t.Replace($k, ' ' + $zhMap[$k] + ' ') }
    }
    $t = $t -replace '[^\p{L}\p{N}\.\-_@/ ]+', ' '
    $terms = @($t -split '\s+' | Where-Object { $_ -and ($_ -notmatch '[\u4e00-\u9fff]') } | Select-Object -Unique)
    return $terms
}

function Slim-IndexItem($e) {
    $inst = $e.install
    $summary = ''
    $installable = $false
    switch ([string]$inst.kind) {
        'skill'        { $summary = 'SKILL.md → 复制到用户 Skills 目录'; $installable = $true }
        'mcp-stdio'    { $summary = ("{0} {1}" -f $inst.command, (@($inst.args) -join ' ')).Trim(); $installable = $true }
        'mcp-http'     { $summary = "远程 HTTP：$($inst.remote_url)"; $installable = $true }
        'doubao-plugin'{ $summary = '豆包标准插件包（dbx）'; $installable = $true }
        default        { $summary = '仅参考（自动安装不支持）' }
    }
    $desc = [string]$e.description
    if ($desc.Length -gt 180) { $desc = $desc.Substring(0, 180) + '…' }
    return [ordered]@{
        id           = $e.id
        full_name    = $e.full_name
        name         = $e.name
        owner        = $e.owner
        description  = $desc
        stars        = $e.stars
        pushed_at    = Format-IsoDate $e.pushed_at
        language     = $e.language
        license      = $e.license
        archived     = $e.archived
        official     = [bool]$e.official
        trust_score  = $e.trust_score
        trust_tier   = $e.trust_tier
        trust_label  = [string]$e.trust_label
        kind         = [string]$inst.kind
        installable  = $installable
        install_summary = $summary
        url          = $e.url
        topics       = @($e.topics | Select-Object -First 6)
    }
}

$terms = @(ConvertTo-Terms $Query)
$errors = @()

$index = $null
if (-not $LiveOnly) {
    try { $index = Get-Index -Force:$RefreshIndex } catch { $errors += [string]$_.Exception.Message }
}

if ($index) {
    $scored = New-Object System.Collections.Generic.List[object]
    foreach ($e in $index.entries) {
        $kind = [string]$e.install.kind
        if ($Type -eq 'mcp' -and $kind -notin @('mcp-stdio', 'mcp-http')) { continue }
        if ($Type -eq 'skill' -and $kind -ne 'skill') { continue }
        if ($Type -eq 'plugin' -and $kind -ne 'doubao-plugin') { continue }
        if ($Type -eq 'reference' -and $kind -ne 'reference') { continue }
        if ($Official -and -not $e.official) { continue }
        $hayName = ("$($e.name) $($e.full_name)").ToLowerInvariant()
        $hayTopics = ((@($e.topics)) -join ' ').ToLowerInvariant()
        $hayDesc = ([string]$e.description).ToLowerInvariant()
        if ($terms.Count -gt 0) {
            $score = 0
            foreach ($term in $terms) {
                $pat = [regex]::Escape($term)
                if ($hayName -match $pat) { $score += 3 }
                elseif ($hayTopics -match $pat) { $score += 2 }
                elseif ($hayDesc -match $pat) { $score += 1 }
            }
            if ($score -le 0) { continue }
        } else {
            $score = 0
        }
        $scored.Add(@{ e = $e; s = $score })
    }
    $sorted = switch ($Sort) {
        'stars'  { $scored | Sort-Object @{ Expression = { if ($null -ne $_.e.stars) { $_.e.stars } else { -1 } }; Descending = $true } }
        'new'    { $scored | Sort-Object @{ Expression = { [string]$_.e.pushed_at }; Descending = $true } }
        'trust'  { $scored | Sort-Object @{ Expression = { $_.e.trust_score }; Descending = $true } }
        default  { $scored | Sort-Object @{ Expression = { $_.s }; Descending = $true }, @{ Expression = { if ($null -ne $_.e.stars) { $_.e.stars } else { -1 } }; Descending = $true } }
    }
    $top = @($sorted | Select-Object -First $Limit)
    Write-OutputJson ([ordered]@{
        ok                 = $true
        mode               = 'index'
        query              = $Query
        terms              = $terms
        filters            = @{ type = $Type; official = [bool]$Official; sort = $Sort; limit = $Limit }
        total_matched      = $scored.Count
        returned           = $top.Count
        index_generated_at = $index.generated_at
        index_stats        = $index.stats
        errors             = $errors
        items              = @($top | ForEach-Object { Slim-IndexItem $_.e })
    })
    exit 0
}

# ---------- 实时检索（无索引时的退化模式） ----------
if ($terms.Count -eq 0) {
    Write-OutputJson ([ordered]@{
        ok = $false; mode = 'live'; query = $Query; terms = @()
        error = '无法从查询中提取英文关键词。请把中文需求翻译成 2–4 个英文关键词后再调用，例如 Query="pdf reading"。'
    })
    exit 0
}
$q = ($terms -join ' ')
# 实时检索偏向「插件」语义：用户关键词里没提 mcp/skill/plugin 时补一个限定词，避免返回一堆普通代码库
if ($q -notmatch '\b(mcp|skill|skills|plugin|plugins|server|agent)\b') {
    switch ($Type) {
        'skill'  { $q = "$q skill" }
        'plugin' { $q = "$q plugin" }
        default  { $q = "$q mcp" }
    }
}
if ($Official) { $q = "$q org:modelcontextprotocol" }
$url = 'https://api.github.com/search/repositories?q=' + [uri]::EscapeDataString($q) + "&per_page=$([Math]::Min([Math]::Max($Limit,1),50))"
if ($Sort -eq 'stars') { $url += '&sort=stars&order=desc' }
elseif ($Sort -eq 'new') { $url += '&sort=updated&order=desc' }

try {
    $res = Invoke-GitHub $url
} catch {
    Write-OutputJson ([ordered]@{ ok = $false; mode = 'live'; query = $Query; terms = $terms; error = [string]$_.Exception.Message })
    exit 0
}

$items = @()
foreach ($r in @($res.items)) {
    $desc = [string]$r.description
    if ($desc.Length -gt 180) { $desc = $desc.Substring(0, 180) + '…' }
    $topics = @($r.topics)
    $kindGuess = 'unknown'
    $hay = ("$($r.name) $desc $($topics -join ' ')").ToLowerInvariant()
    if ($hay -match 'mcp') { $kindGuess = 'mcp?' }
    elseif ($hay -match 'skill') { $kindGuess = 'skill?' }
    $lic = ''
    if ($r.license -and $r.license.spdx_id -and $r.license.spdx_id -ne 'NOASSERTION') { $lic = [string]$r.license.spdx_id }
    $items += [ordered]@{
        id          = ([string]$r.full_name).ToLowerInvariant()
        full_name   = [string]$r.full_name
        name        = [string]$r.name
        owner       = [string]$r.owner.login
        description = $desc
        stars       = [int]$r.stargazers_count
        pushed_at   = Format-IsoDate $r.pushed_at
        language    = [string]$r.language
        license     = $lic
        archived    = [bool]$r.archived
        kind        = $kindGuess
        url         = [string]$r.html_url
        topics      = @($topics | Select-Object -First 6)
    }
}
Write-OutputJson ([ordered]@{
    ok            = $true
    mode          = 'live'
    note          = '实时 GitHub 检索：kind 仅为猜测，安装前必须调用 detail.ps1 确认可安装性。'
    query         = $Query
    terms         = $terms
    filters       = @{ type = $Type; official = [bool]$Official; sort = $Sort; limit = $Limit }
    total_matched = [int]$res.total_count
    returned      = $items.Count
    errors        = $errors
    items         = $items
})