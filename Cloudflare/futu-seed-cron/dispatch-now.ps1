#Requires -Version 5.1
<#
.SYNOPSIS
    手动打一次富途种子的 workflow_dispatch（不依赖 Cloudflare，先用它验 PAT 好不好使）。

.DESCRIPTION
    等价于 Cloudflare Worker 里那条 POST，只是从本机发。
    成功时 GitHub 返回 204（无响应体），workflow 列表里立刻多一条
    event = workflow_dispatch 的 run。

.PARAMETER Token
    fine-grained PAT：仅 EchoHeim/GithubAction，权限 Actions: Read and write。
    不传则读环境变量 GH_TOKEN。

.EXAMPLE
    $env:GH_TOKEN = 'github_pat_xxx'
    .\dispatch-now.ps1

.EXAMPLE
    .\dispatch-now.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Repo = 'EchoHeim/GithubAction',
    [string]$Workflow = 'futu_seed.yml',
    [string]$Ref = 'master',
    [string]$Token = $env:GH_TOKEN
)

if (-not $Token) {
    Write-Host '没有 token。先设环境变量：' -ForegroundColor Yellow
    Write-Host '  $env:GH_TOKEN = ''github_pat_xxx''' -ForegroundColor Yellow
    Write-Host '或直接 -Token github_pat_xxx' -ForegroundColor Yellow
    exit 2
}

$uri = "https://api.github.com/repos/$Repo/actions/workflows/$Workflow/dispatches"
$body = @{ ref = $Ref } | ConvertTo-Json -Compress

if (-not $PSCmdlet.ShouldProcess("$Repo/$Workflow @ $Ref", 'dispatch')) { return }

try {
    $resp = Invoke-WebRequest -Uri $uri -Method Post -TimeoutSec 30 `
        -Headers @{
            Authorization          = "Bearer $Token"
            Accept                 = 'application/vnd.github+json'
            'X-GitHub-Api-Version' = '2022-11-28'
        } -Body $body -ContentType 'application/json'
    Write-Host ("OK {0} — 已触发 {1} @ {2}" -f $resp.StatusCode, $Workflow, $Ref) -ForegroundColor Green
    Write-Host ("查收：https://github.com/{0}/actions/workflows/{1}" -f $Repo, $Workflow)
}
catch {
    $status = $null
    $detail = $_.Exception.Message
    if ($_.Exception.Response) {
        $status = [int]$_.Exception.Response.StatusCode
        try {
            $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
            $detail = $reader.ReadToEnd()
        } catch { }
    }
    Write-Host ("失败 {0}：{1}" -f $status, $detail) -ForegroundColor Red
    Write-Host '401/403 = token 没权限或过期；404 = 仓库/文件名/分支写错' -ForegroundColor Yellow
    exit 1
}
