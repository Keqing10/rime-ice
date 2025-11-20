# 在小狼毫用户目录运行；仅检查环境可加 -CheckOnly。
# 流程：拉取两份私有仓库 → Rime 合并词库 → 提交推送 → 更新另一份目录。
# 自动同步 *.custom.yaml 和 custom_phrase*.txt；冲突默认停止，确认后可加 -ConfigConflict Local 或 Remote。
[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [ValidateSet('Stop', 'Local', 'Remote')]
    [string]$ConfigConflict = 'Stop'
)

$ErrorActionPreference = 'Stop'

function Invoke-SyncGit {
    param([string]$Repository, [string[]]$Arguments)

    $previousPreference = $ErrorActionPreference
    $previousEncoding = [Console]::OutputEncoding
    try {
        # Windows PowerShell 5.1 将 Git 正常输出到 stderr 的进度也包装成错误；
        # 同时将控制台输出编码临时设为 UTF-8，避免 CP936 环境下解码 Git 输出乱码。
        $ErrorActionPreference = 'Continue'
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
        $output = @(& git -C $Repository @Arguments 2>&1)
        $code = $LASTEXITCODE
    }
    finally {
        [Console]::OutputEncoding = $previousEncoding
        $ErrorActionPreference = $previousPreference
    }
    $message = ($output | ForEach-Object { $_.ToString() }) -join "`n"
    if ($code -ne 0) {
        throw "Git 操作失败（退出码 $code）：git $($Arguments -join ' ')`n$message"
    }
    return $message
}

function Get-InstallationScalar {
    param([string]$File, [string]$Name)

    $line = Get-Content -LiteralPath $File -Encoding UTF8 |
        Where-Object { $_ -match ('^' + [regex]::Escape($Name) + ':') } |
        Select-Object -First 1
    if (-not $line) { return $null }
    $value = ($line -replace ('^' + [regex]::Escape($Name) + ':\s*'), '').Trim()
    if ($value -match "^'((?:[^']|'')*)'\s*(?:#.*)?$") {
        return $Matches[1].Replace("''", "'")
    }
    if ($value -match '^("(?:[^"\\]|\\.)*")\s*(?:#.*)?$') {
        return ($Matches[1] | ConvertFrom-Json)
    }
    return ($value -replace '\s+#.*$', '').Trim()
}

function Get-RimeSyncContext {
    $settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Rime\Weasel'
    $registeredDir = $settings.RimeUserDir
    if (-not $registeredDir) { $registeredDir = Join-Path $env:APPDATA 'Rime' }
    $registeredDir = (Resolve-Path -LiteralPath $registeredDir).ProviderPath.TrimEnd('\', '/')
    $rimeDir = (Resolve-Path -LiteralPath $PSScriptRoot).ProviderPath.TrimEnd('\', '/')
    if (-not [string]::Equals($rimeDir, $registeredDir, [StringComparison]::OrdinalIgnoreCase)) {
        throw '请把脚本放在当前小狼毫用户目录中运行，避免同步工具与 Git 操作指向不同目录。'
    }
    $installation = Join-Path $rimeDir 'installation.yaml'
    $deviceId = Get-InstallationScalar $installation 'installation_id'
    if ($deviceId -notin @('local', 'otherpc')) {
        throw "当前 installation_id 为 '$deviceId'；本脚本适用于 sync/local 和 sync/otherpc 的双克隆布局。"
    }
    $syncDir = Get-InstallationScalar $installation 'sync_dir'
    if (-not $syncDir) { $syncDir = Join-Path $rimeDir 'sync' }
    $syncDir = (Resolve-Path -LiteralPath $syncDir).ProviderPath

    $server = Get-Process -Name WeaselServer -ErrorAction SilentlyContinue |
        Where-Object { $_.Path } | Select-Object -First 1
    $deployer = $null
    if ($server) {
        $deployer = Join-Path (Split-Path -Parent $server.Path) 'WeaselDeployer.exe'
    }
    if (-not $deployer -or -not (Test-Path -LiteralPath $deployer -PathType Leaf)) {
        throw '请先启动小狼毫输入法；脚本会使用正在运行的 WeaselServer 对应的部署工具。'
    }
    $otherId = if ($deviceId -eq 'local') { 'otherpc' } else { 'local' }
    return [pscustomobject]@{
        RimeDir = $rimeDir
        DeviceId = $deviceId
        CurrentRepository = Join-Path $syncDir $deviceId
        OtherRepository = Join-Path $syncDir $otherId
        Deployer = $deployer
    }
}

function Assert-SyncRepository {
    param([string]$Repository)

    $resolved = (Resolve-Path -LiteralPath $Repository).ProviderPath.TrimEnd('\', '/')
    $top = (Invoke-SyncGit $resolved @('rev-parse', '--show-toplevel')).Trim()
    $top = [IO.Path]::GetFullPath($top).TrimEnd('\', '/')
    if (-not [string]::Equals($resolved, $top, [StringComparison]::OrdinalIgnoreCase)) {
        throw "$Repository 不是独立 Git 仓库，已停止，避免误操作外层公开配置仓库。"
    }
    $branch = (Invoke-SyncGit $resolved @('symbolic-ref', '--short', 'HEAD')).Trim()
    $upstream = (Invoke-SyncGit $resolved @('rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}')).Trim()
    if ($upstream -ne "origin/$branch") {
        throw "$Repository 的上游为 $upstream；请先将当前分支设置为跟踪 origin 上的同名分支。"
    }
    $pending = Invoke-SyncGit $resolved @('status', '--porcelain')
    if ($pending) {
        throw "$Repository 有未提交的改动。请先检查并提交这些改动，再运行脚本。`n$pending"
    }
    return [pscustomobject]@{
        Path = $resolved
        Branch = $branch
        Remote = (Invoke-SyncGit $resolved @('remote', 'get-url', 'origin')).Trim()
    }
}

function Invoke-WeaselDeployer {
    param(
        [string]$Deployer,
        [string]$Argument,
        [string]$ActionName
    )

    # 避免 Windows PowerShell 5.1 的 Start-Process 在参数末尾附加空格，
    # 导致 WeaselDeployer.exe 的 wcscmp(L"/sync", lpCmdLine) 匹配失败并弹出隐藏设置窗。
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Deployer
    $psi.Arguments = $Argument
    $psi.UseShellExecute = $false
    $process = [System.Diagnostics.Process]::Start($psi)
    try {
        $process.WaitForExit()
        $exitCode = $process.ExitCode
    }
    finally {
        $process.Dispose()
    }
    if ($exitCode -ne 0) {
        throw "小狼毫${ActionName}失败（退出码 $exitCode）。请检查是否正在部署，并查看小狼毫日志。"
    }
}

function Invoke-WeaselUserSync {
    param([string]$Deployer)

    Invoke-WeaselDeployer -Deployer $Deployer -Argument '/sync' -ActionName '用户资料同步'
}

function Invoke-WeaselDeploy {
    param([string]$Deployer)

    Invoke-WeaselDeployer -Deployer $Deployer -Argument '/deploy' -ActionName '重新部署'
}

function Get-PersonalConfigPlan {
    param($Context, [string]$ConfigConflict)

    # 当前设备克隆尚未推进，其文件是上次同步的基线。另一份克隆已拉取远程。
    $directories = @($Context.RimeDir, $Context.CurrentRepository, $Context.OtherRepository)
    $names = @(foreach ($directory in $directories) {
        Get-ChildItem -LiteralPath $directory -File |
            Where-Object { $_.Name -match '^(?:.+\.custom\.yaml|custom_phrase[^/\\]*\.txt)$' } |
            Select-Object -ExpandProperty Name
    }) | Sort-Object -Unique
    $copies = @()
    $conflicts = @()
    $deploy = $false
    foreach ($name in $names) {
        $localPath = Join-Path $Context.RimeDir $name
        $basePath = Join-Path $Context.CurrentRepository $name
        $remotePath = Join-Path $Context.OtherRepository $name
        $hasLocal = Test-Path -LiteralPath $localPath -PathType Leaf
        $hasBase = Test-Path -LiteralPath $basePath -PathType Leaf
        $hasRemote = Test-Path -LiteralPath $remotePath -PathType Leaf
        $localText = if ($hasLocal) { [IO.File]::ReadAllText($localPath).Replace("`r`n", "`n").TrimEnd("`n") } else { $null }
        $baseText = if ($hasBase) { [IO.File]::ReadAllText($basePath).Replace("`r`n", "`n").TrimEnd("`n") } else { $null }
        $remoteText = if ($hasRemote) { [IO.File]::ReadAllText($remotePath).Replace("`r`n", "`n").TrimEnd("`n") } else { $null }
        if ($hasLocal -and (-not $hasBase -or $localText -cne $baseText)) { $deploy = $true }
        if (-not $hasRemote) {
            if ($hasBase -and -not ($hasLocal -and $ConfigConflict -eq 'Local')) {
                $conflicts += "$name（远程文件已删除，需手动确认；脚本不自动删除根目录文件）"
            }
            continue
        }
        if ($hasLocal -and $localText -ceq $remoteText) { continue }
        if ($hasLocal -and $hasBase -and $remoteText -ceq $baseText) { continue }
        if (-not $hasLocal -or ($hasBase -and $localText -ceq $baseText)) {
            $copies += $name
            $deploy = $true
            continue
        }
        if ($ConfigConflict -eq 'Local') { continue }
        if ($ConfigConflict -eq 'Remote') {
            $copies += $name
            $deploy = $true
            continue
        }
        $conflicts += $name
    }
    if ($conflicts.Count) {
        throw "个人配置存在冲突，根目录和当前设备克隆均未覆盖：`n$($conflicts -join "`n")`n本地：$($Context.RimeDir)`n远程副本：$($Context.OtherRepository)`n确认取舍后可用 -ConfigConflict Local 或 Remote；也可先把选定的远程文件复制到根目录再重试。"
    }
    return [pscustomobject]@{ Copies = @($copies); Deploy = $deploy }
}

function Invoke-RimeGitSync {
    param([switch]$CheckOnly, [string]$ConfigConflict = 'Stop')

    $null = Get-Command git -CommandType Application -ErrorAction Stop
    $context = Get-RimeSyncContext
    $current = Assert-SyncRepository $context.CurrentRepository
    $other = Assert-SyncRepository $context.OtherRepository
    if ($current.Remote -ne $other.Remote -or $current.Branch -ne $other.Branch) {
        throw '两个目录没有连接到同一远程仓库的同一分支，已停止。'
    }
    Write-Host "Rime 用户目录：$($context.RimeDir)"
    Write-Host "当前设备：$($context.DeviceId)；私有仓库分支：$($current.Branch)"
    if ($CheckOnly) {
        Write-Host '检查通过。未调用 Rime 同步，未拉取、提交或推送。' -ForegroundColor Green
        return
    }

    Write-Host '[1/6] 拉取另一份目录，保留当前设备的配置基线'
    Write-Host (Invoke-SyncGit $other.Path @('pull', '--ff-only', 'origin', $other.Branch))
    Write-Host '[2/6] 比较并同步个人配置，更新当前设备目录'
    $plan = Get-PersonalConfigPlan $context $ConfigConflict
    $incoming = (Invoke-SyncGit $other.Path @('rev-parse', 'HEAD')).Trim()
    $null = Invoke-SyncGit $current.Path @('fetch', 'origin', $current.Branch)
    try {
        $null = Invoke-SyncGit $current.Path @('merge-base', '--is-ancestor', 'HEAD', $incoming)
    }
    catch { throw "当前设备仓库有未推送或分叉提交，无法快进。请先处理该目录的 Git 状态。`n$($_.Exception.Message)" }
    foreach ($name in $plan.Copies) {
        Copy-Item -LiteralPath (Join-Path $other.Path $name) -Destination (Join-Path $context.RimeDir $name)
        Write-Host "恢复个人配置：$name"
    }
    Write-Host (Invoke-SyncGit $current.Path @('merge', '--ff-only', $incoming))
    Write-Host '[3/6] 调用小狼毫用户资料同步，合并并导出用户词库'
    Invoke-WeaselUserSync $context.Deployer
    Write-Host '[4/6] 应用个人配置'
    if ($plan.Deploy) { Invoke-WeaselDeploy $context.Deployer }
    else { Write-Host '个人配置未变化，跳过重新部署。' }

    Write-Host '[5/6] 提交并推送当前设备的 YAML/TXT 备份'
    $null = Invoke-SyncGit $current.Path @('add', '--', '*.yaml', '*.txt')
    $changed = Invoke-SyncGit $current.Path @('diff', '--cached', '--name-only')
    if ($changed) {
        $message = "chore(sync): 同步 $($context.DeviceId) 用户资料"
        Write-Host (Invoke-SyncGit $current.Path @('commit', '-m', $message))
    }
    else {
        Write-Host '没有新的快照或配置改动，跳过提交。'
    }
    # 普通推送。另一台机器同时推送时会拒绝覆盖，保留本机提交供手动处理。
    Write-Host (Invoke-SyncGit $current.Path @('push', 'origin', $current.Branch))
    Write-Host '[6/6] 更新另一份目录'
    Write-Host (Invoke-SyncGit $other.Path @('pull', '--ff-only', 'origin', $other.Branch))
    Write-Host '同步完成：用户词库已经由 Rime 合并，两个 Git 目录均已更新。' -ForegroundColor Green
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-RimeGitSync -CheckOnly:$CheckOnly -ConfigConflict $ConfigConflict
    }
    catch {
        Write-Host "同步已停止：$($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
}
