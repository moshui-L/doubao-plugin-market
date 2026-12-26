#requires -Version 7.0
<#
.SYNOPSIS
  收藏 / 取消收藏 / 查看收藏（本机 JSON，不跨设备）。
#>
param(
    [string]$Id,
    [switch]$Remove,
    [switch]$List
)

. "$PSScriptRoot\common.ps1"

$fav = Get-Favorites
$items = @($fav.items)

if ($List -or -not $Id) {
    Write-OutputJson ([ordered]@{ ok = $true; action = 'list'; favorites = $items })
    exit 0
}

$target = $Id.Trim().ToLowerInvariant()
if ($Remove) {
    $items = @($items | Where-Object { $_ -ne $target })
    $action = 'removed'
} else {
    if ($items -notcontains $target) { $items += $target }
    $action = 'added'
}
Write-JsonFile (Join-Path $script:DataDir 'favorites.json') @{ updated_at = (Get-Date).ToString('o'); items = @($items) }
Write-OutputJson ([ordered]@{ ok = $true; action = $action; id = $target; favorites = @($items) })