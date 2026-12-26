#requires -Version 7.0
<#
.SYNOPSIS
  诊断：本机依赖、索引状态、GitHub 限流余量、Registry 连通性、安装台账。
#>
param()

. "$PSScriptRoot\common.ps1"

$cfg = Get-Cfg
$checks = [ordered]@{}
foreach ($t in @('node', 'npx', 'git', 'curl.exe', 'uvx', 'dbx', 'docker')) {
    $c = Get-Command $t -ErrorAction SilentlyContinue
    $checks[$t] = if ($c) { $true } else { $false }
}
$skillsDir = if ($cfg.skillsDir) { [string]$cfg.skillsDir } else { Join-Path $HOME 'DoubaoWork\skills' }

$indexState = [ordered]@{ configured = [bool]($cfg.indexUrl); url = [string]$cfg.indexUrl; cache = $null }
try {
    if ($cfg.indexUrl) {
        $idx = Get-Index
        if ($idx) {
            $indexState.cache = @{
                generated_at = $idx.generated_at
                fetched_at   = $idx.meta.fetched_at
                total        = @($idx.entries).Count
            }
        }
    }
} catch { $indexState['error'] = [string]$_.Exception.Message }

$gh = $null
try {
    $rl = Invoke-GitHub 'https://api.github.com/rate_limit'
    $gh = @{ core_remaining = $rl.resources.core.remaining; core_limit = $rl.resources.core.limit; search_remaining = $rl.resources.search.remaining; search_limit = $rl.resources.search.limit; authenticated = [bool]([Environment]::GetEnvironmentVariable('GITHUB_TOKEN')) }
} catch { $gh = @{ error = [string]$_.Exception.Message } }

$reg = $null
try {
    $r = Invoke-WebRequest -Uri 'https://registry.modelcontextprotocol.io/v0.1/servers?version=latest&limit=1' -TimeoutSec 20 -UseBasicParsing
    $reg = @{ ok = ($r.StatusCode -eq 200) }
} catch { $reg = @{ ok = $false; error = [string]$_.Exception.Message } }

$ledger = Get-InstalledLedger
$fav = Get-Favorites
$active = @($ledger.items.Keys | Where-Object { $ledger.items[$_].status -in @('installed', 'pending-manual') })

Write-OutputJson ([ordered]@{
    ok = $true
    powershell = $PSVersionTable.PSVersion.ToString()
    skill_root = $script:SkillRoot
    skills_dir = @{ path = $skillsDir; exists = (Test-Path -LiteralPath $skillsDir) }
    commands   = $checks
    index      = $indexState
    github     = $gh
    registry   = $reg
    installed  = @{ active = $active.Count; favorites = @($fav.items).Count }
})