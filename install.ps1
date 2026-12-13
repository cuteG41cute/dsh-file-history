# dsh-file-history 安装 / 卸载脚本
# 把插件安装到一个 dsh profile 的 node_modules，并在该 profile 的 cordis.patch.yml 里登记加载项。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File install.ps1                 # 默认装到 web profile（复制文件）
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Profile web -Force
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Link           # 开发模式：Junction 链接源码目录（源码目录需先 npm install）
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Remove         # 卸载（已有快照不动）
#
# Junction 安全：-Remove 遇到 Junction/SymbolicLink 时只用 rmdir（不带 /s）摘除链接本身，
# 绝不用 Remove-Item -Recurse——那会沿链接递归删掉源码仓库内容。

param(
    [string]$Profile = 'web',
    [string]$DshHome = (Join-Path $env:USERPROFILE '.dsh'),
    [switch]$Remove,
    [switch]$Force,
    [switch]$Link
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$profileDir = Join-Path $DshHome "profiles\$Profile"
if (-not (Test-Path $profileDir)) { throw "找不到 profile 目录: $profileDir" }

$target = Join-Path $profileDir 'node_modules\dsh-file-history'
$patchFile = Join-Path $profileDir 'cordis.patch.yml'
$marker = 'dsh-file-history'
$block = @"

# ── dsh-file-history: 改前自动备份（静态常驻版）──────────────────────────
# 任何 write/edit 覆盖已存在文件前，先把原文备份进 <项目>/.dsh-backup/
# （按源路径镜像，文件名＝源文件名+时间戳，每个文件保留最近 N 代）。
# 项目级开关在 settings.yaml 的 file-history 段；版本/代数等也在那里。
# 模型侧用 file_history 工具做 list/show/restore/revert_turn；右上角有状态芯片。
- insert:
    - id: dsh-file-history
      name: 'dsh-file-history'
      inject: [tools, settings, timer, agents]
"@

# 对链接（Junction/SymbolicLink）返回 @{Type;Target}；实体目录或不存在返回 $null。
# 用 Get-Item -Force，目标缺失的「悬空链接」也能被识别出来。
function Get-LinkInfo([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return $null }
    if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $null }
    $type = [string]$item.LinkType
    if (-not $type) { $type = 'Link' }
    return @{ Type = $type; Target = (@($item.Target) | Select-Object -First 1) }
}

# JSON 合并读写 profile package.json：$DepValue 为 $null → 删除 dsh-file-history 依赖，否则写入该值。
# 改前备份为 .bak-<时间戳>；写回 UTF-8 无 BOM（npm/pnpm 惯例）。
function Update-ProfileDeps($DepValue) {
    $pkgPath = Join-Path $profileDir 'package.json'
    if (-not (Test-Path -LiteralPath $pkgPath)) { throw "找不到 profile package.json: $pkgPath" }
    Copy-Item -LiteralPath $pkgPath "$pkgPath.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
    $json = Get-Content -LiteralPath $pkgPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $json.PSObject.Properties['dependencies']) {
        $json | Add-Member -NotePropertyName 'dependencies' -NotePropertyValue ([pscustomobject]@{}) -Force
    }
    if ($null -eq $DepValue) {
        if ($json.dependencies.PSObject.Properties['dsh-file-history']) {
            $json.dependencies.PSObject.Properties.Remove('dsh-file-history')
        }
    } else {
        $json.dependencies | Add-Member -NotePropertyName 'dsh-file-history' -NotePropertyValue $DepValue -Force
    }
    [System.IO.File]::WriteAllText($pkgPath, (($json | ConvertTo-Json -Depth 100) + "`n"), (New-Object System.Text.UTF8Encoding($false)))
}

# 已登记块的 inject 若缺 agents 就地修正：只动本插件块内的 inject 行，不碰其它插件条目；改前备份。
function Repair-PatchInject {
    $text = [System.IO.File]::ReadAllText($patchFile)
    $idIdx = $text.IndexOf('id: dsh-file-history')
    if ($idIdx -lt 0) { return }
    $window = $text.Substring($idIdx, [Math]::Min(150, $text.Length - $idIdx))
    $m = [regex]::Match($window, 'inject:\s*\[([^\]]*)\]')
    if (-not $m.Success -or $m.Groups[1].Value -match 'agents') { return }
    Copy-Item -LiteralPath $patchFile "$patchFile.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
    $newText = $text.Substring(0, $idIdx) +
        $window.Substring(0, $m.Index) + 'inject: [tools, settings, timer, agents]' + $window.Substring($m.Index + $m.Length) +
        $text.Substring($idIdx + $window.Length)
    [System.IO.File]::WriteAllText($patchFile, $newText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host '[install] 已把登记块 inject 修正为 [tools, settings, timer, agents]'
}

if ($Remove) {
    $linkInfo = Get-LinkInfo $target
    if ($linkInfo) {
        # Junction/SymbolicLink：只摘链接本身——不带 /s 的 rmdir 不会递归目标目录内容；
        # 这里绝不能用 Remove-Item -Recurse，那会沿链接删掉源码仓库。
        cmd /c rmdir "$target"
        if ($LASTEXITCODE -ne 0) { throw "摘除链接失败（rmdir exit=$LASTEXITCODE）: $target" }
        Write-Host "[remove] 已摘除 $($linkInfo.Type): $target（未触碰目标内容）"
        # 同步删掉 profile package.json 里的 link 依赖声明（JSON 合并、改前备份）
        if (Test-Path -LiteralPath (Join-Path $profileDir 'package.json')) {
            Update-ProfileDeps $null
            Write-Host '[remove] 已从 profile package.json 移除 dsh-file-history 依赖声明'
        }
    } elseif (Test-Path $target) {
        # 实体目录：保留原有备份+删除行为
        $backup = Join-Path $here ('.backup-remove-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        Copy-Item $target (Join-Path $backup 'dsh-file-history') -Recurse -Force
        Remove-Item $target -Recurse -Force
        Write-Host "[remove] 已移除插件副本（备份在 $backup）"
    }
    if (Test-Path $patchFile) {
        Copy-Item $patchFile "$patchFile.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
        $lines = @(Get-Content $patchFile -Encoding utf8)
        $kept = New-Object System.Collections.Generic.List[string]
        $i = 0
        while ($i -lt $lines.Count) {
            $line = $lines[$i]
            # 只匹配「独占一行的注释」，避免碰到其它插件注释里恰好含本名字的情况
            if ($line -match "^\s*#.*$([regex]::Escape($marker)).*$") {
                # 删除本插件的登记块：紧跟的注释行 + 紧随其后的一个 - insert: 块（其缩进子行）
                $i += 1
                while ($i -lt $lines.Count -and $lines[$i] -match '^\s*#') { $i += 1 }
                if ($i -lt $lines.Count -and $lines[$i] -match '^\s*-\s*insert:') {
                    $i += 1
                    while ($i -lt $lines.Count -and ($lines[$i] -match '^\s+\S' -or $lines[$i] -match '^\s*$')) { $i += 1 }
                }
                continue
            }
            $kept.Add($line)
            $i += 1
        }
        Set-Content -Path $patchFile -Value $kept -Encoding utf8
        Write-Host '[remove] 已从 cordis.patch.yml 移除加载项（原文件已备份）'
    }
    Write-Host '[remove] 完成。重启 dsh 服务后生效；~/.dsh/file-history 里的历史快照没有被删除。'
    exit 0
}

# 注意：PS 变量名不区分大小写——局部变量不能叫 $link，会覆盖 -Link 开关变量
$linkInfo = Get-LinkInfo $target
if ($linkInfo) {
    # 已是链接：不复制文件（复制会穿链接写源码目录自身），只确保登记条目
    Write-Host "[install] already linked（$($linkInfo.Type) → $($linkInfo.Target)），跳过复制"
} elseif ($Link) {
    # -Link 开发模式：Junction 链接源码目录，不复制文件
    $srcFwd = $here -replace '\\', '/'
    # 1) 往 profile package.json dependencies 写 link 声明（JSON 合并、改前备份）
    Update-ProfileDeps "link:$srcFwd"
    Write-Host "[install] 已写入 package.json link 声明: link:$srcFwd"
    # 2) 目标处若是实体目录，先改名移出 node_modules（避免被扫成重复插件）
    if (Test-Path $target) {
        $backupsDir = Join-Path $DshHome 'plugin-backups'
        New-Item -ItemType Directory -Force -Path $backupsDir | Out-Null
        $moved = Join-Path $backupsDir ('dsh-file-history.bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        # 注意：PS 5.1 的 Move-Item 没有 -LiteralPath 参数（6.0 才加）；路径无通配符，用 -Path 安全
        Move-Item -Path $target -Destination $moved -Force
        Write-Host "[install] 已将原实体目录移出 node_modules: $moved"
    }
    # 3) 建 Junction（父目录先确保存在）
    # 注意：PS 5.1 的 Split-Path 没有 -LiteralPath 参数（6.0 才加），改用 .NET 方法
    New-Item -ItemType Directory -Force -Path ([System.IO.Path]::GetDirectoryName($target)) | Out-Null
    cmd /c mklink /J "$target" "$here"
    if ($LASTEXITCODE -ne 0) { throw "mklink 失败（exit=$LASTEXITCODE）: $target → $here" }
    $verify = Get-LinkInfo $target
    if (-not $verify) { throw "Junction 创建后校验失败（目标不是重解析点）: $target" }
    Write-Host "[install] 已创建 Junction: $target → $here"
    # 4) 依赖自包含检查：link 化后宿主按源码目录真实路径解析裸导入
    if (-not (Test-Path (Join-Path $here 'node_modules'))) {
        Write-Warning '源码目录没有 node_modules：link 模式要求先在源码目录执行 npm install（本插件静态 import @deepseek-ai/schemastery），否则宿主重启后插件会加载失败。'
    }
} else {
    # 默认复制模式（行为不变）
    if ((Test-Path $target) -and -not $Force) {
        Copy-Item $target (Join-Path $here ('.backup-install-{0}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))) -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $target 'lib') | Out-Null
    Copy-Item (Join-Path $here 'package.json') (Join-Path $target 'package.json') -Force
    Copy-Item (Join-Path $here 'lib\index.js') (Join-Path $target 'lib\index.js') -Force
    Copy-Item (Join-Path $here 'lib\client.js') (Join-Path $target 'lib\client.js') -Force
    Write-Host "[install] 插件已写入 $target（宿主 index.js + 客户端 client.js）"
}

if (-not (Test-Path $patchFile)) { New-Item -ItemType File -Path $patchFile | Out-Null }
$patchText = Get-Content $patchFile -Raw -Encoding utf8
if ($patchText -notmatch [regex]::Escape($marker)) {
    Copy-Item $patchFile "$patchFile.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')" -Force
    Add-Content -Path $patchFile -Value $block -Encoding utf8
    Write-Host "[install] 已在 $patchFile 登记加载项"
} else {
    Write-Host '[install] cordis.patch.yml 已登记过，跳过'
    Repair-PatchInject
}

Write-Host ''
Write-Host '[install] 完成。注意：宿主侧 HMR 是关闭的，**必须重启 dsh 服务（或桌面版窗口）**插件才会加载。'
Write-Host '[install] 重启后跑一次：powershell -ExecutionPolicy Bypass -File after-restart-check.ps1'
