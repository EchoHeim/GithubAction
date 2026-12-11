#Requires -Version 5.1
<#
.SYNOPSIS
    在 UNC 路径（\\fs.local\...）下也能跑通的 wrangler 包装。

.DESCRIPTION
    这个仓库在 \\fs.local\工程\... 这种 UNC 路径上，而 npm/npx 会起一个 cmd.exe，
    cmd.exe 不支持 UNC 作为当前目录，会退回 C:\Windows —— 结果 wrangler 找不到
    wrangler.toml，报 "Could not detect a directory containing static files"。
    所以这里所有命令都显式带 -c <绝对路径>，绕开 cwd 问题。

.PARAMETER Token
    给了就顺手写入 GH_TOKEN 这个 secret（fine-grained PAT，Actions: Read and write）。
    不给则跳过，secret 保持原样。

.PARAMETER TriggerKey
    给了就顺手写入 TRIGGER_KEY（手动触发口令）。

.PARAMETER DryRun
    只打包不部署，用来验配置有没有写坏。

.EXAMPLE
    .\deploy.ps1 -DryRun

.EXAMPLE
    .\deploy.ps1 -Token github_pat_xxx -TriggerKey 'my-key'
#>
[CmdletBinding()]
param(
    [string]$Token,
    [string]$TriggerKey,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$cfg = Join-Path $PSScriptRoot 'wrangler.toml'

if (-not (Test-Path $cfg)) { throw "找不到 $cfg" }

if ($Token) {
    Write-Host '→ 写入 secret GH_TOKEN' -ForegroundColor Cyan
    $Token | & npx --yes wrangler@4 secret put GH_TOKEN -c $cfg
    if ($LASTEXITCODE -ne 0) { throw 'secret put GH_TOKEN 失败' }
}

if ($TriggerKey) {
    Write-Host '→ 写入 secret TRIGGER_KEY' -ForegroundColor Cyan
    $TriggerKey | & npx --yes wrangler@4 secret put TRIGGER_KEY -c $cfg
    if ($LASTEXITCODE -ne 0) { throw 'secret put TRIGGER_KEY 失败' }
}

$deployArgs = @('deploy', '-c', $cfg)
if ($DryRun) { $deployArgs += '--dry-run' }

Write-Host "→ wrangler $($deployArgs -join ' ')" -ForegroundColor Cyan
& npx --yes wrangler@4 @deployArgs
if ($LASTEXITCODE -ne 0) { throw 'wrangler deploy 失败' }
