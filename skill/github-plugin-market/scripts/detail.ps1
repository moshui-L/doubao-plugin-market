#requires -Version 7.0
<#
.SYNOPSIS
  获取单个插件的详情：实时仓库信息 + README/SKILL.md 抽取 + 可安装性判定。
.DESCRIPTION
  -Id 支持 owner/repo 或 GitHub 仓库链接。输出 JSON：{ ok, plugin: {...} }
#>
param(
    [Parameter(Mandatory = $true)][string]$Id
)

. "$PSScriptRoot\common.ps1"

$full = $Id.Trim()
$m = [regex]::Match($full, 'github\.com/([^/\s]+)/([^/\s#?]+)')
if ($m.Success) {
    $full = "$($m.Groups[1].Value)/$($m.Groups[2].Value -replace '\.git$', '')"
}
if ($full -notmatch '^[^/\s]+/[^/\s]+$') {
    Write-OutputJson ([ordered]@{ ok = $false; error = "Id 需为 owner/repo 或 GitHub 仓库链接，收到：$Id" })
    exit 0
}

try {
    $d = Get-Detail $full
} catch {
    Write-OutputJson ([ordered]@{ ok = $false; error = [string]$_.Exception.Message })
    exit 0
}

# 若本机有 curated 索引，补充索引里的可信度与 Registry 信息
try {
    $idx = Get-Index
    if ($idx) {
        $hit = $idx.entries | Where-Object { $_.full_name -ieq $d.full_name } | Select-Object -First 1
        if ($hit) {
            $d['in_index'] = $true
            $d['trust_score'] = $hit.trust_score
            $d['trust_tier'] = $hit.trust_tier
            $d['trust_label'] = $hit.trust_label
            $d['official'] = [bool]$hit.official
            $d['index_install'] = $hit.install
            if ($hit.ContainsKey('registry') -and $hit.registry) { $d['registry'] = $hit.registry }
            # 实时探测没认出来、但索引里有确定性安装方式时，以索引为准
            if ([string]$d.install.kind -eq 'reference' -and $hit.install -and $hit.install.kind -and [string]$hit.install.kind -ne 'reference') {
                $d['install'] = $hit.install
                $d['install_source'] = 'index'
            }
        }
    }
} catch { }
if (-not $d.ContainsKey('in_index')) { $d['in_index'] = $false }

Write-OutputJson ([ordered]@{ ok = $true; plugin = $d })