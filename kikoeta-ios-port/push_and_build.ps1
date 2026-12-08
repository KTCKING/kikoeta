#Requires -Version 5.1
<#
.SYNOPSIS
  一键完成 kikoeta 的 iOS 移植：Fork -> 推骨架 -> 开 Actions -> 触发构建 -> 下载 IPA。

.DESCRIPTION
  把 README 里的六步手工操作合成一条命令。只需要一个 GitHub Token。

  建 Token（30 秒）：
    https://github.com/settings/tokens/new
    勾选 repo 和 workflow 两个 scope，有效期随意。
    注意：workflow 这个 scope 必须有，否则推送 .github/workflows/ 会被拒绝。

.EXAMPLE
  .\push_and_build.ps1 -Owner 你的GitHub用户名

.EXAMPLE
  # 只推代码不触发构建
  .\push_and_build.ps1 -Owner 你的GitHub用户名 -SkipBuild
#>
param(
  [Parameter(Mandatory = $true)][string]$Owner,
  [string]$Upstream = 'chenflxs/kikoeta',
  [string]$RepoName = 'kikoeta',
  [string]$WorkDir = (Join-Path $env:TEMP 'kikoeta-ios-build'),
  [string]$OutDir = (Join-Path $PSScriptRoot 'out'),
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "    $msg" -ForegroundColor Green }
function Write-Warn2($msg) { Write-Host "    $msg" -ForegroundColor Yellow }

# PS 5.1 下原生命令写 stderr 会被 ErrorActionPreference=Stop 当成终止错误，
# 所以 git 调用统一走这里，临时把策略降回 Continue。
function Invoke-Git {
  param([string[]]$GitArgs, [switch]$Quiet)
  $prev = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    if ($Quiet) { & git @GitArgs 2>&1 | Out-Null }
    else { & git @GitArgs 2>&1 | ForEach-Object { Write-Host "    $_" } }
  }
  finally { $ErrorActionPreference = $prev }
  return $LASTEXITCODE
}

# ---------------------------------------------------------------- 凭据
Write-Step '读取 GitHub Token'
Write-Host '    粘贴 PAT 后回车（输入不回显，仅本次运行内存中使用）'
$secure = Read-Host -AsSecureString '    Token'
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $script:Pat = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr) }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }

if ([string]::IsNullOrWhiteSpace($script:Pat)) { throw 'Token 为空' }
if ($script:Pat -match '[\s/?#]') { throw 'Token 含非法字符，请重新复制' }

$script:Headers = @{
  Authorization          = "token $($script:Pat)"
  'User-Agent'           = 'kikoeta-ios-port'
  Accept                 = 'application/vnd.github+json'
  'X-GitHub-Api-Version' = '2022-11-28'
}

function Invoke-Gh {
  param([string]$Method, [string]$Path, $Body, [int]$TimeoutSec = 60)
  $uri = "https://api.github.com$Path"
  $p = @{ Method = $Method; Uri = $uri; Headers = $script:Headers; TimeoutSec = $TimeoutSec }
  if ($null -ne $Body) {
    $p.Body = ($Body | ConvertTo-Json -Depth 6)
    $p.ContentType = 'application/json'
  }
  Invoke-RestMethod @p
}

# ---------------------------------------------------------------- 0. 校验 token
Write-Step '校验 Token'
try {
  $me = Invoke-Gh -Method Get -Path '/user'
  Write-Ok "登录为 $($me.login)"
  if ($me.login -ne $Owner) {
    Write-Warn2 "Token 属于 $($me.login)，与 -Owner $Owner 不一致，按 $($me.login) 继续"
    $Owner = $me.login
  }
}
catch {
  throw "Token 无效或权限不足：$($_.Exception.Message)"
}

# ---------------------------------------------------------------- 1. Fork
Write-Step "Fork $Upstream"
$forkExists = $false
try {
  $null = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName"
  $forkExists = $true
  Write-Ok "已存在 $Owner/$RepoName，跳过 Fork"
}
catch { }

if (-not $forkExists) {
  try {
    $null = Invoke-Gh -Method Post -Path "/repos/$Upstream/forks" -Body @{ default_branch_only = $true }
    Write-Ok 'Fork 请求已提交，等待就绪…'
  }
  catch {
    throw "Fork 失败：$($_.Exception.Message)。请确认 Token 有 repo scope。"
  }

  $deadline = (Get-Date).AddMinutes(3)
  while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    try {
      $repo = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName"
      if ($repo.default_branch) { Write-Ok "就绪，默认分支 $($repo.default_branch)"; break }
    }
    catch { }
  }
}
else {
  $repo = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName"
}

if ($null -eq $repo) {
  $repo = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName"
}
$branch = if ($repo.default_branch) { $repo.default_branch } else { 'main' }
if ($repo.private -eq $true) {
  Write-Warn2 '仓库是 Private：macOS runner 按 10 倍计费，一次约 200-350 分钟额度。'
  Write-Warn2 '想免费就先去 Settings -> General -> 底部 Change visibility 改成 Public。'
}

# ---------------------------------------------------------------- 2. 克隆
Write-Step '克隆到本地临时目录'
if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }
$cloneUrl = "https://$($Owner):$($script:Pat)@github.com/$Owner/$RepoName.git"
$code = Invoke-Git -GitArgs @('clone', '--depth', '1', $cloneUrl, $WorkDir)
if ($code -ne 0) { throw 'git clone 失败，检查仓库是否存在、Token 是否有 repo scope' }
# 立刻把 token 从 remote 里抹掉，避免留在 .git/config
$null = Invoke-Git -GitArgs @('-C', $WorkDir, 'remote', 'set-url', 'origin', "https://github.com/$Owner/$RepoName.git") -Quiet
Write-Ok $WorkDir

# ---------------------------------------------------------------- 3. 落文件
Write-Step '写入移植骨架与工作流'
$target = Join-Path $WorkDir 'kikoeta-ios-port'
if (Test-Path $target) { Remove-Item $target -Recurse -Force }
Copy-Item -Path $PSScriptRoot -Destination $target -Recurse -Force
# 不把本脚本和产物带进仓库
Remove-Item (Join-Path $target 'push_and_build.ps1') -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $target 'out') -Recurse -Force -ErrorAction SilentlyContinue

$wfDir = Join-Path $WorkDir '.github/workflows'
New-Item -ItemType Directory -Path $wfDir -Force | Out-Null
Copy-Item (Join-Path $PSScriptRoot '.github/workflows/ios-unsigned.yml') (Join-Path $wfDir 'ios-unsigned.yml') -Force
Write-Ok 'kikoeta-ios-port/ + .github/workflows/ios-unsigned.yml'

# ---------------------------------------------------------------- 4. 推送
Write-Step '提交并推送'
$null = Invoke-Git -GitArgs @('-C', $WorkDir, 'add', '-A') -Quiet
$prev = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$status = & git -C $WorkDir status --porcelain 2>&1
$ErrorActionPreference = $prev
if ([string]::IsNullOrWhiteSpace(($status -join ''))) {
  Write-Ok '没有变更，跳过提交'
}
else {
  $code = Invoke-Git -GitArgs @('-C', $WorkDir, '-c', "user.name=$Owner",
    '-c', "user.email=$Owner@users.noreply.github.com",
    'commit', '-m', 'chore: add iOS port skeleton (kikoeta-ios-port)')
  if ($code -ne 0) { throw 'git commit 失败' }
  $code = Invoke-Git -GitArgs @('-C', $WorkDir, 'push', 'origin', $branch)
  if ($code -ne 0) {
    throw '推送失败。最常见原因：Token 缺少 workflow scope（推送 .github/workflows/ 必须有）。'
  }
  Write-Ok "已推送到 $Owner/${RepoName}:$branch"
}

if ($SkipBuild) {
  Write-Host "`n已跳过构建。需要时去 Actions 页面手动 Run workflow。" -ForegroundColor Yellow
  return
}

# ---------------------------------------------------------------- 5. 开 Actions
Write-Step '启用 Actions'
try {
  $null = Invoke-Gh -Method Put -Path "/repos/$Owner/$RepoName/actions/permissions" `
    -Body @{ enabled = $true; allowed_actions = 'all' }
  Write-Ok '已启用'
}
catch {
  Write-Warn2 "自动启用失败（$($_.Exception.Message)），若构建触发报 404 请手动到 Actions 页面点一次启用。"
}

# ---------------------------------------------------------------- 6. 触发
Write-Step '触发构建'
$dispatched = $false
for ($i = 1; $i -le 12; $i++) {
  try {
    $null = Invoke-Gh -Method Post -Path "/repos/$Owner/$RepoName/actions/workflows/ios-unsigned.yml/dispatches" `
      -Body @{ ref = $branch; inputs = @{ flutter_channel = 'stable' } }
    $dispatched = $true
    break
  }
  catch {
    Write-Warn2 "第 $i 次触发未成功（$($_.Exception.Message)），10 秒后重试…"
    Start-Sleep -Seconds 10
  }
}
if (-not $dispatched) {
  throw "无法触发工作流。请打开 https://github.com/$Owner/$RepoName/actions 手动点 Run workflow。"
}
Write-Ok '已触发'

# ---------------------------------------------------------------- 7. 等待
Write-Step '等待构建（首次约 25-35 分钟）'
Start-Sleep -Seconds 8
$run = $null
for ($i = 1; $i -le 10; $i++) {
  $runs = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName/actions/runs?event=workflow_dispatch&per_page=10"
  $run = $runs.workflow_runs | Where-Object { $_.path -eq '.github/workflows/ios-unsigned.yml' } | Select-Object -First 1
  if ($run) { break }
  Start-Sleep -Seconds 6
}
if (-not $run) { throw "没找到刚触发的 run，请到 https://github.com/$Owner/$RepoName/actions 查看" }

Write-Ok "run #$($run.run_number): $($run.html_url)"
$lastStatus = ''
$deadline = (Get-Date).AddMinutes(120)
while ($run.status -ne 'completed') {
  if ((Get-Date) -gt $deadline) { throw '等待超时（120 分钟），请到 Actions 页面查看' }
  Start-Sleep -Seconds 30
  $run = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName/actions/runs/$($run.id)"
  if ($run.status -ne $lastStatus) {
    $lastStatus = $run.status
    Write-Host "    [$((Get-Date).ToString('HH:mm:ss'))] $($run.status)"
  }
}

if ($run.conclusion -ne 'success') {
  Write-Host "`n构建失败：$($run.conclusion)" -ForegroundColor Red
  Write-Host "看日志：$($run.html_url)" -ForegroundColor Yellow
  throw "构建未成功，IPA 没有产出"
}
Write-Ok '构建成功'

# ---------------------------------------------------------------- 8. 下载
Write-Step '下载 IPA'
$arts = Invoke-Gh -Method Get -Path "/repos/$Owner/$RepoName/actions/runs/$($run.id)/artifacts"
$art = $arts.artifacts | Where-Object { $_.name -like 'kikoeta-ios-unsigned-*' } | Select-Object -First 1
if (-not $art) { throw '找不到 IPA artifact，请到 run 页面手动下载' }

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$zip = Join-Path $OutDir ($art.name + '.zip')
Invoke-WebRequest -Uri "https://api.github.com/repos/$Owner/$RepoName/actions/artifacts/$($art.id)/zip" `
  -Headers $script:Headers -OutFile $zip -TimeoutSec 900

$extract = Join-Path $OutDir 'extracted'
if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }
Expand-Archive -Path $zip -DestinationPath $extract -Force
$ipa = Get-ChildItem -Path $extract -Filter '*.ipa' -Recurse | Select-Object -First 1
if (-not $ipa) { throw "压缩包里没有 .ipa，请检查 $zip" }

$final = Join-Path $OutDir $ipa.Name
Move-Item $ipa.FullName $final -Force
Remove-Item $zip -Force
Remove-Item $extract -Recurse -Force

Write-Host "`n完成。IPA 在：" -ForegroundColor Green
Write-Host "  $final" -ForegroundColor White
Write-Host "  大小 $([math]::Round((Get-Item $final).Length / 1MB, 1)) MB" -ForegroundColor Gray
Write-Host @"

下一步（Windows 侧载）：
  1) 装 Sideloadly（sideloadly.io）和微软商店的 Apple Devices
  2) iPhone 连电脑并「信任此电脑」
  3) Sideloadly 选设备 -> 拖入上面的 .ipa -> 填 Apple ID -> Start
  4) 手机：设置 -> 通用 -> VPN与设备管理 -> 信任开发者证书
  5) 免费账号 7 天过期，到期重跑本脚本第 4 步之后（或直接重签同一个 IPA）

装完先验：播放中切后台 10 分钟不断流；锁屏有封面且能拖动；歌词库「从文件夹导入」能弹系统选择器。
"@ -ForegroundColor Gray
