#Requires -Version 5.1
<#
.SYNOPSIS
    一条命令把 github-cron 这个 Worker 部署到 Cloudflare，并现场验证。

.DESCRIPTION
    串起四步（跳过已完成的）：
      1. 检查 Cloudflare 登录态（API Token 或 wrangler login 任一种）
      2. wrangler deploy —— 先把脚本传上去（第一次部署时 worker 还不存在，
         所以 secrets 必须排在部署之后；Cloudflare 不接受给不存在的脚本存 secret）
      3. 写入 secret GH_TOKEN / TRIGGER_KEY
      4. 拿 workers.dev 域名打 /health 和 /run 验一遍

    PAT 的三种给法（优先级从高到低）：
      -Token github_pat_xxx
      $env:GH_TOKEN
      本目录下的 .gh_token 文件（已 gitignore，一行就够）

    Cloudflare 认证：本目录 .cf_token（API Token，一行）或 $env:CLOUDFLARE_API_TOKEN；
    都没有就走 wrangler login（浏览器授权）。

.PARAMETER AutoLogin
    没有 API Token 且没登录时，直接跑 wrangler login（会弹浏览器，需要你点 Allow）。

.PARAMETER VerifyTarget
    部署完用 /run 验哪一条（默认 futu_seed）。签到跑一趟十几分钟，
    重复触发只会多一张飞书卡片，所以默认不碰它。传 all 表示两条都打。

.PARAMETER DryRun
    只打包不部署：验 wrangler.toml 和代码，不写 secret、不需要认证。

.EXAMPLE
    .\setup.ps1 -DryRun

.EXAMPLE
    .\setup.ps1

.EXAMPLE
    .\setup.ps1 -Token github_pat_xxx -VerifyTarget all
#>
[CmdletBinding()]
param(
    [string]$Token,
    [string]$TriggerKey,
    [string]$WorkerName = 'github-cron',
    [string]$VerifyTarget = 'futu_seed',
    [switch]$AutoLogin,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$cfg = Join-Path $PSScriptRoot 'wrangler.toml'
if (-not (Test-Path $cfg)) { throw "找不到 $cfg" }

# 不想走 OAuth 就用 API Token：本目录 .cf_token，或环境变量 CLOUDFLARE_API_TOKEN。
# wrangler 认这个环境变量，设了就不需要 login。
if (-not $env:CLOUDFLARE_API_TOKEN -and (Test-Path (Join-Path $PSScriptRoot '.cf_token'))) {
    $env:CLOUDFLARE_API_TOKEN = (Get-Content (Join-Path $PSScriptRoot '.cf_token') -Raw).Trim()
    Write-Host '检测到 .cf_token，用 API Token 认证（不走 OAuth）。' -ForegroundColor Green
}

# 这台机器的 DNS 偶尔会抖一下（wrangler 报 "Unable to resolve Cloudflare's API hostname"），
# 那次 8 秒内自己就好了 —— 所以遇到这类错误先重试，别让人手动再来一遍。
function Invoke-Wrangler {
    param([string[]]$Arguments, [string]$What = '')

    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $log = & npx --yes wrangler@4 @Arguments -c $cfg 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0) { return @{ ok = $true; log = $log } }

        $dns = $log -match 'Unable to resolve|ENOTFOUND|EAI_AGAIN|getaddrinfo'
        if ($dns -and $attempt -lt 3) {
            Write-Host ("  {0} 遇到 DNS 抖动，3 秒后重试（{1}/3）…" -f $What, $attempt) -ForegroundColor Yellow
            Start-Sleep -Seconds 3
            continue
        }
        return @{ ok = $false; log = $log }
    }
    return @{ ok = $false; log = '' }
}

function Test-LoggedIn {
    # 有 API Token 就算已认证：用它时 whoami 依赖 User: Read 权限，不一定过
    if ($env:CLOUDFLARE_API_TOKEN) { return $true }
    $out = & npx --yes wrangler@4 whoami 2>&1 | Out-String
    return -not ($out -match 'not authenticated|You are not authenticated')
}

Write-Host ''
Write-Host '=== 1/4 检查 Cloudflare 登录态 ===' -ForegroundColor Cyan

$loggedIn = Test-LoggedIn
if (-not $loggedIn) {
    if ($DryRun) {
        Write-Host '未登录，但 -DryRun 不需要账号，继续只做打包验证。' -ForegroundColor Yellow
    }
    elseif ($AutoLogin) {
        Write-Host '未登录，拉起 wrangler login …（浏览器里点 Allow）' -ForegroundColor Yellow
        & npx --yes wrangler@4 login
        $loggedIn = Test-LoggedIn
        if (-not $loggedIn) { throw 'wrangler login 没有成功（浏览器里没点 Allow？）' }
    }
    else {
        Write-Host '还没登录 Cloudflare。放一份 .cf_token，或先跑：' -ForegroundColor Yellow
        Write-Host '  npx --yes wrangler@4 login' -ForegroundColor Yellow
        exit 3
    }
}
if ($loggedIn) { Write-Host '已认证。' -ForegroundColor Green }

# ---------- 2/4 部署 ----------
Write-Host ''
Write-Host '=== 2/4 部署 ===' -ForegroundColor Cyan

$deployArgs = @('deploy')
if ($DryRun) { $deployArgs += '--dry-run' }

$deploy = Invoke-Wrangler -Arguments $deployArgs -What 'deploy'
Write-Host $deploy.log
if (-not $deploy.ok) {
    if ($deploy.log -match 'account') {
        Write-Host '看起来是账号/权限问题：token 需要 Account · Workers Scripts · Edit；' -ForegroundColor Yellow
        Write-Host '必要时再显式给账号：$env:CLOUDFLARE_ACCOUNT_ID = ''<dash 右侧的 Account ID>''' -ForegroundColor Yellow
    }
    if ($deploy.log -match 'subdomain|workers\.dev') {
        Write-Host '账号还没设 workers.dev 子域：Dashboard → Workers & Pages，按提示设一个再重跑。' -ForegroundColor Yellow
    }
    throw 'wrangler deploy 失败'
}

if ($DryRun) {
    Write-Host '打包通过（-DryRun 到此为止，没有真的部署）。' -ForegroundColor Green
    exit 0
}

$url = ([regex]::Match($deploy.log, 'https://[^\s]+\.workers\.dev')).Value
$cronLines = [regex]::Matches($deploy.log, 'schedule:\s*(\S+ \S+ \S+ \S+ \S+)') |
    ForEach-Object { $_.Groups[1].Value }

# ---------- 3/4 secrets ----------
Write-Host ''
Write-Host '=== 3/4 写入 secrets ===' -ForegroundColor Cyan

if (-not $Token) {
    if ($env:GH_TOKEN) {
        $Token = $env:GH_TOKEN
        Write-Host '用环境变量 GH_TOKEN。' -ForegroundColor Green
    }
    elseif (Test-Path (Join-Path $PSScriptRoot '.gh_token')) {
        $Token = (Get-Content (Join-Path $PSScriptRoot '.gh_token') -Raw).Trim()
        Write-Host '用本目录 .gh_token 文件。' -ForegroundColor Green
    }
    else {
        $secure = Read-Host '粘贴 GitHub PAT（输入不回显）' -AsSecureString
        $Token = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
            [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    }
}
if (-not $Token) { throw '没有 PAT，没法写 GH_TOKEN' }

Write-Host '→ secret GH_TOKEN' -ForegroundColor Cyan
$Token | & npx --yes wrangler@4 secret put GH_TOKEN -c $cfg
if ($LASTEXITCODE -ne 0) { throw 'secret put GH_TOKEN 失败' }

if (-not $TriggerKey) {
    $chars = 'abcdefghijkmnpqrstuvwxyz23456789'.ToCharArray()
    $TriggerKey = -join (1..20 | ForEach-Object { $chars | Get-Random })
    Write-Host "→ 自动生成 TRIGGER_KEY：$TriggerKey（记下来，手动触发要用）" -ForegroundColor Yellow
}
Write-Host '→ secret TRIGGER_KEY' -ForegroundColor Cyan
$TriggerKey | & npx --yes wrangler@4 secret put TRIGGER_KEY -c $cfg
if ($LASTEXITCODE -ne 0) { throw 'secret put TRIGGER_KEY 失败' }

# ---------- 4/4 验证 ----------
Write-Host ''
Write-Host '=== 4/4 现场验证 ===' -ForegroundColor Cyan

if (-not $url) {
    Write-Host '没从输出里认出 worker URL，请到 Dashboard 里看，或手动访问 /health。' -ForegroundColor Yellow
    exit 1
}

try {
    $health = Invoke-WebRequest -Uri "$url/health" -TimeoutSec 20 -UseBasicParsing
    Write-Host ("/health      → {0} {1}" -f $health.StatusCode, $health.Content.Trim()) -ForegroundColor Green
}
catch { Write-Host ("/health 失败：{0}" -f $_.Exception.Message) -ForegroundColor Red }

if ($TriggerKey) {
    # 默认只验富途那条：签到跑一趟要十几分钟，重复触发只会多一张飞书卡片。
    $query = "/run?key=$TriggerKey"
    if ($VerifyTarget -and $VerifyTarget -ne 'all') { $query += "&target=$VerifyTarget" }
    try {
        $r = Invoke-WebRequest -Uri "$url$query" -TimeoutSec 60 -UseBasicParsing
        Write-Host ("/run ({0})  → {1}" -f $VerifyTarget, $r.StatusCode) -ForegroundColor Green
        Write-Host ("  {0}" -f $r.Content.Trim())
    }
    catch { Write-Host ("/run 失败：{0}" -f $_.Exception.Message) -ForegroundColor Red }
}

Write-Host ''
Write-Host '=== 完成 ===' -ForegroundColor Green
Write-Host ("Worker : {0}" -f $url)
if ($cronLines) { Write-Host ("Cron   : {0}" -f ($cronLines -join ' | ')) }
else { Write-Host 'Cron   : 没从输出里读到，去 Dashboard → Triggers 确认两条都在' -ForegroundColor Yellow }
Write-Host ("手动触发: {0}/run?key={1}" -f $url, $TriggerKey)
Write-Host ''
Write-Host '下一步：去 Actions 看刚触发的那条 run，event 应该是 workflow_dispatch。' -ForegroundColor Cyan
