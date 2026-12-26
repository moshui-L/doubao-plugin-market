#requires -Version 7.0
<#
.SYNOPSIS
  卸载已安装的插件（Skill 型移入备份目录；MCP 型的预填表标记为已移除，并提醒你在客户端里删除连接器）。
.DESCRIPTION
  默认只输出计划（dry-run）；加 -Apply 才执行。-Id 可填安装记录里的 id / full_name / slug。
#>
param(
    [Parameter(Mandatory = $true)][string]$Id,
    [switch]$Apply
)

. "$PSScriptRoot\common.ps1"

$ledger = Get-InstalledLedger
$key = $null
foreach ($k in @($ledger.items.Keys)) {
    $it = $ledger.items[$k]
    if ($k -ieq $Id -or [string]$it.slug -ieq $Id -or [string]$it.full_name -ieq $Id) { $key = $k; break }
}
if (-not $key) {
    Write-OutputJson ([ordered]@{ ok = $false; error = "没有找到安装记录：$Id。可用 list.ps1 查看已安装列表。" })
    exit 0
}
$item = $ledger.items[$key]

if ([string]$item.kind -eq 'skill') {
    $target = [string]$item.path
    $exists = Test-Path -LiteralPath $target
    $backup = Join-Path $script:BackupDir ("removed-{0}-{1}" -f $item.slug, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    if (-not $Apply) {
        Write-OutputJson ([ordered]@{
            ok = $true; dry_run = $true; id = $key; kind = 'skill'; slug = $item.slug
            actions = @(if ($exists) { [ordered]@{ action = 'move_to_backup'; from = $target; to = $backup } } else { [ordered]@{ action = 'none'; note = '目录已不存在，仅清理记录' } })
        })
        exit 0
    }
    if ($exists) {
        Initialize-Dirs
        Move-Item -LiteralPath $target -Destination $backup -Force
    }
    $item['status'] = 'removed'
    $item['removed_at'] = (Get-Date).ToString('o')
    $item['removed_backup'] = if ($exists) { $backup } else { '' }
    Save-InstalledLedger $ledger
    Write-OutputJson ([ordered]@{
        ok = $true; removed = $true; id = $key; kind = 'skill'
        backup = if ($exists) { $backup } else { '' }
        message = if ($exists) { "已卸载，目录已移入备份：$backup（需要恢复时把目录移回原处即可）" } else { '目录本就不存在，已清理安装记录。' }
    })
    exit 0
}

# MCP / 其他：只能撤销本机预填表记录，客户端里的连接器需要用户自己删除
if (-not $Apply) {
    Write-OutputJson ([ordered]@{
        ok = $true; dry_run = $true; id = $key; kind = [string]$item.kind; slug = $item.slug
        actions = @(
            [ordered]@{ action = 'remove_pending_form'; file = [string]$item.pending_file }
            [ordered]@{ action = 'manual'; note = "请到豆包工作「插件·技能·伙伴 → 插件 → 管理」删除连接器「$($item.slug)」" }
        )
    })
    exit 0
}
if ($item.pending_file -and (Test-Path -LiteralPath ([string]$item.pending_file))) {
    Remove-Item -LiteralPath ([string]$item.pending_file) -Force -ErrorAction SilentlyContinue
}
$item['status'] = 'removed'
$item['removed_at'] = (Get-Date).ToString('o')
Save-InstalledLedger $ledger
Write-OutputJson ([ordered]@{
    ok = $true; removed = $true; id = $key; kind = [string]$item.kind
    message = "已清理本机预填表记录。请在豆包工作「插件 → 管理」里手动删除连接器「$($item.slug)」，才算彻底卸载。"
})