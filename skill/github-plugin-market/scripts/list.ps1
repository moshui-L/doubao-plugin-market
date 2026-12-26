#requires -Version 7.0
<#
.SYNOPSIS
  列出已安装 / 待手动保存 / 已收藏的插件。
#>
param()

. "$PSScriptRoot\common.ps1"

$ledger = Get-InstalledLedger
$fav = Get-Favorites

$installed = @()
$pending = @()
$removed = @()
foreach ($k in @($ledger.items.Keys)) {
    $it = $ledger.items[$k]
    $status = [string]$it.status
    $row = [ordered]@{
        id = $k; full_name = [string]$it.full_name; name = [string]$it.name; kind = [string]$it.kind; slug = [string]$it.slug
        status = $status; installed_at = Format-IsoDate $it.installed_at
    }
    if ($it.ContainsKey('path') -and $it.path) {
        $row['path'] = [string]$it.path
        $row['exists'] = Test-Path -LiteralPath ([string]$it.path)
    }
    if ($it.ContainsKey('pending_file') -and $it.pending_file) { $row['pending_file'] = [string]$it.pending_file }
    switch ($status) {
        'installed'      { $installed += $row }
        'pending-manual' { $pending += $row }
        default          { $removed += $row }
    }
}
Write-OutputJson ([ordered]@{
    ok        = $true
    counts    = @{ installed = $installed.Count; pending = $pending.Count; removed = $removed.Count; favorites = @($fav.items).Count }
    installed = $installed
    pending   = $pending
    removed   = $removed
    favorites = @($fav.items)
})