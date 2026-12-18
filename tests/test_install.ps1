# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests/test_install.ps1 [REPO_ROOT]
#        pwsh -NoProfile -File tests/test_install.ps1 [REPO_ROOT]
# Tests install.ps1 in a throwaway home. Cases: A ~/.codex exists, B CODEX_HOME elsewhere,
# C nothing exists, D different pre-existing skill is backed up, E AGENTS.md with CRLF and a
# UTF-8 BOM keeps both. Each runs twice; the second
# run must change nothing anywhere under the temp root.
#
# Isolation: on Windows the child's $HOME comes from the user profile, so the child gets
# USERPROFILE, HOMEDRIVE and HOMEPATH set to the temp home; on Linux/macOS it gets HOME.
# A probe checks that the child really sees the temp home. If it does not, the script
# refuses to run unless $env:CI -eq 'true' (CI runners are ephemeral); then it falls back to
# the runner's real home, which is wiped with the VM.
param([string]$Repo = (Join-Path $PSScriptRoot '..'))
$ErrorActionPreference = 'Stop'
$Repo = (Resolve-Path -LiteralPath $Repo).ProviderPath
$isWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or ($env:OS -eq 'Windows_NT')
$exe = (Get-Process -Id $PID).Path
$begin = '<!-- BEGIN 101-percent-of-astra-6.3 -->'
$end = '<!-- END 101-percent-of-astra-6.3 -->'
$script:pass = 0; $script:fail = 0; $script:case = '-'
$utf8 = New-Object System.Text.UTF8Encoding $false

function Ok($m) { Write-Host "PASS  [$script:case] $m"; $script:pass++ }
function Bad($m) { Write-Host "FAIL  [$script:case] $m"; $script:fail++ }
function Check($m, [bool]$c) { if ($c) { Ok $m } else { Bad $m } }
function Hash($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Snap($root) {
  $r = (Resolve-Path -LiteralPath $root).ProviderPath
  @(Get-ChildItem -LiteralPath $r -Recurse -Force | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($r.Length)
    # pwsh itself writes telemetry/cache files into $HOME on Linux/macOS; they are not the installer's.
    if ($rel -match '[\\/]\.(cache|local|config)[\\/]powershell' -or $rel -match '[\\/]\.(cache|local|config)$') { return }
    # On Windows, pwsh 7 keeps its own startup cache under the profile's AppData. Not the installer's.
    if ($rel -match '[\\/]AppData([\\/]|$)') { return }
    if ($_.PSIsContainer) { "D $rel" } else { "F $rel $(Hash $_.FullName)" }
  }) -join "`n"
}
function CountLine($file, $line) {
  @([System.IO.File]::ReadAllLines($file) | Where-Object { $_ -ceq $line }).Count
}

# Run install.ps1 in a child PowerShell with an isolated home. Returns the exit code.
function Invoke-Install($home_, $codexHome, $outFile) {
  $save = @{}
  foreach ($n in 'HOME', 'USERPROFILE', 'HOMEDRIVE', 'HOMEPATH', 'CODEX_HOME') { $save[$n] = [Environment]::GetEnvironmentVariable($n) }
  try {
    if ($script:realHome) { } else {
      if ($isWin) {
        $env:USERPROFILE = $home_
        $env:HOMEDRIVE = [System.IO.Path]::GetPathRoot($home_).TrimEnd('\')
        $env:HOMEPATH = $home_.Substring($env:HOMEDRIVE.Length)
      } else { $env:HOME = $home_ }
    }
    if ($codexHome) { $env:CODEX_HOME = $codexHome } else { Remove-Item Env:CODEX_HOME -ErrorAction SilentlyContinue }
    $a = @('-NoProfile')
    if ($isWin) { $a += @('-ExecutionPolicy', 'Bypass') }
    $a += @('-File', (Join-Path $Repo 'install.ps1'))
    & $exe @a *> $outFile
    return $LASTEXITCODE
  } finally {
    foreach ($n in $save.Keys) { [Environment]::SetEnvironmentVariable($n, $save[$n]) }
  }
}

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("astra-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $work | Out-Null
$script:realHome = $false

# Isolation probe.
$probeHome = Join-Path $work 'probe'
New-Item -ItemType Directory -Force $probeHome | Out-Null
$save = @{}
foreach ($n in 'HOME', 'USERPROFILE', 'HOMEDRIVE', 'HOMEPATH') { $save[$n] = [Environment]::GetEnvironmentVariable($n) }
if ($isWin) {
  $env:USERPROFILE = $probeHome
  $env:HOMEDRIVE = [System.IO.Path]::GetPathRoot($probeHome).TrimEnd('\')
  $env:HOMEPATH = $probeHome.Substring($env:HOMEDRIVE.Length)
} else { $env:HOME = $probeHome }
$seen = (& $exe -NoProfile -Command '$HOME' | Out-String).Trim()
foreach ($n in $save.Keys) { [Environment]::SetEnvironmentVariable($n, $save[$n]) }
if ($seen -ne $probeHome) {
  if ($env:CI -eq 'true') {
    Write-Host "NOTE  could not isolate HOME (child saw '$seen'); CI is true, using the runner's real, ephemeral home."
    $script:realHome = $true
  } else {
    Write-Host "REFUSING to run: cannot isolate HOME (child saw '$seen', wanted '$probeHome') and CI is not 'true'."
    Remove-Item -Recurse -Force $work
    exit 2
  }
}

$skills = @(Get-ChildItem -LiteralPath (Join-Path $Repo 'skills') -Directory)
$repoBefore = Snap $Repo

function Run-Case($name) {
  $script:case = $name
  $T = Join-Path $work "case$name"
  $H = if ($script:realHome) { $HOME } else { Join-Path $T 'home' }
  $CH = $null
  $CD = Join-Path $H '.codex'
  New-Item -ItemType Directory -Force $H | Out-Null
  if ($name -eq 'B') { $CH = Join-Path $T 'elsewhere\codex-data'; $CD = $CH }
  $hasUser = $name -in 'A', 'B'
  $cfgRef = $null
  if ($hasUser) {
    New-Item -ItemType Directory -Force $CD | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $CD 'AGENTS.md'), "# my rules`nkeep me`n", $utf8)
    $cfgRef = "model = `"gpt-6.2-astra`"`n`n[profiles.mine]`nmodel = `"x`"`n"
    [System.IO.File]::WriteAllText((Join-Path $CD 'config.toml'), $cfgRef, $utf8)
  }
  if ($name -eq 'E') {
    New-Item -ItemType Directory -Force $CD | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $CD 'AGENTS.md'), "# my rules`r`nkeep me`r`n", (New-Object System.Text.UTF8Encoding $true))
  }
  if ($name -eq 'D') {
    $old = Join-Path $H '.agents\skills\astra-retro'
    New-Item -ItemType Directory -Force $old | Out-Null
    'old skill' | Set-Content -LiteralPath (Join-Path $old 'SKILL.md')
    'extra' | Set-Content -LiteralPath (Join-Path $old 'extra.txt')
  }
  $out1 = Join-Path $work "$name.out1"; $out2 = Join-Path $work "$name.out2"
  $rc1 = Invoke-Install $H $CH $out1
  $s1 = Snap $T
  $rc2 = Invoke-Install $H $CH $out2
  $s2 = Snap $T
  Check "exit 0 (run 1)" ($rc1 -eq 0)
  Check "exit 0 (run 2)" ($rc2 -eq 0)
  if ($rc1 -ne 0) { Get-Content $out1 -Tail 5 | ForEach-Object { Write-Host "      $_" } }
  Check "second run changed nothing under temp root" ($s1 -ceq $s2)
  if ($s1 -cne $s2) { Compare-Object ($s1 -split "`n") ($s2 -split "`n") | Select-Object -First 10 | ForEach-Object { Write-Host "      $($_.SideIndicator) $($_.InputObject)" } }

  foreach ($s in $skills) {
    $dest = Join-Path $H ".agents\skills\$($s.Name)"
    Check "skill $($s.Name) SKILL.md identical" ((Test-Path -LiteralPath (Join-Path $dest 'SKILL.md')) -and ((Hash (Join-Path $s.FullName 'SKILL.md')) -eq (Hash (Join-Path $dest 'SKILL.md'))))
  }
  if ($name -eq 'D') {
    $bk = @(Get-ChildItem -LiteralPath (Join-Path $H '.agents\skills-backup') -Directory -ErrorAction SilentlyContinue)
    $bkSkill = if ($bk.Count -ge 1) { Join-Path $bk[0].FullName 'astra-retro' } else { '' }
    Check "old astra-retro moved to skills-backup" ($bkSkill -and (Test-Path -LiteralPath (Join-Path $bkSkill 'extra.txt')))
    Check "extra file gone from installed skill" (-not (Test-Path -LiteralPath (Join-Path $H '.agents\skills\astra-retro\extra.txt')))
  } elseif (-not $script:realHome) {
    Check "no skills-backup created" (-not (Test-Path -LiteralPath (Join-Path $H '.agents\skills-backup')))
  }

  Check "astra.config.toml identical to repo" ((Hash (Join-Path $Repo 'config\astra.config.toml')) -eq (Hash (Join-Path $CD 'astra.config.toml')))
  $cfg = Join-Path $CD 'config.toml'
  if ($cfgRef) {
    Check "config.toml byte-identical" ([System.IO.File]::ReadAllText($cfg) -ceq $cfgRef)
    Check "no config.toml backup" (@(Get-ChildItem -LiteralPath $CD | Where-Object { $_.Name -like 'config.toml.*' }).Count -eq 0)
  } else {
    Check "config.toml absent" (-not (Test-Path -LiteralPath $cfg))
  }

  $ag = Join-Path $CD 'AGENTS.md'
  Check "BEGIN marker once" ((CountLine $ag $begin) -eq 1)
  Check "END marker once" ((CountLine $ag $end) -eq 1)
  $text = [System.IO.File]::ReadAllText($ag).Replace("`r`n", "`n")
  $blk = $text.Substring($text.IndexOf($begin) + $begin.Length + 1)
  $blk = $blk.Substring(0, $blk.IndexOf($end))
  $repoRules = [System.IO.File]::ReadAllText((Join-Path $Repo 'AGENTS.md')).Replace("`r`n", "`n").TrimEnd()
  Check "block holds repo AGENTS.md" ($blk.TrimEnd() -ceq $repoRules)
  if ($hasUser) {
    Check "user line '# my rules' kept" ($text.StartsWith("# my rules`nkeep me`n"))
    Check "AGENTS.md backup exists with original" (@(Get-ChildItem -LiteralPath $CD -Filter 'AGENTS.md.bak-101-percent-of-astra-6.3-*' | Where-Object { [System.IO.File]::ReadAllText($_.FullName) -ceq "# my rules`nkeep me`n" }).Count -ge 1)
  }
  if ($name -eq 'E') {
    $bytes = [System.IO.File]::ReadAllBytes($ag)
    Check "BOM kept" ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $raw = [System.IO.File]::ReadAllText($ag)
    Check "CRLF kept on every line" (-not ($raw -match '(?<!\r)\n'))
    Check "user lines kept, then one blank line, then the block" ($raw.StartsWith("# my rules`r`nkeep me`r`n`r`n$begin`r`n"))
    $want = [Convert]::ToBase64String([byte[]](@(0xEF, 0xBB, 0xBF) + [System.Text.Encoding]::ASCII.GetBytes("# my rules`r`nkeep me`r`n")))
    Check "AGENTS.md backup byte-identical to the original" (@(Get-ChildItem -LiteralPath $CD -Filter 'AGENTS.md.bak-101-percent-of-astra-6.3-*' | Where-Object { [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($_.FullName)) -ceq $want }).Count -eq 1)
  }
  if ($name -eq 'B') { Check "default ~/.codex not created" (-not (Test-Path -LiteralPath (Join-Path $H '.codex'))) }
  Check "no override note without override file" (-not (Select-String -LiteralPath $out1 -SimpleMatch 'AGENTS.override.md' -Quiet))
}

try {
  foreach ($c in 'A', 'B', 'C', 'D', 'E') { Run-Case $c }

  if (-not $script:realHome) {
    foreach ($case in @(
      @{ Name = 'orphan BEGIN'; Body = "# user rules`n$begin`nkeep this user content`n" },
      @{ Name = 'orphan END'; Body = "# user rules`nkeep this user content`n$end`n" },
      @{ Name = 'duplicate pair'; Body = "# user rules`n$begin`nold`n$end`n$begin`nagain`n$end`nkeep this user content`n" }
    )) {
      $badHome = Join-Path $work ("bad-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
      $badCodex = Join-Path $badHome '.codex'
      New-Item -ItemType Directory -Force $badCodex | Out-Null
      $badAgents = Join-Path $badCodex 'AGENTS.md'
      [System.IO.File]::WriteAllText($badAgents, $case.Body, $utf8)
      $beforeBad = Snap $badHome
      $badOut = Join-Path $work ("bad-" + [guid]::NewGuid().ToString('N') + '.out')
      $badRc = Invoke-Install $badHome $null $badOut
      $afterBad = Snap $badHome
      Check "$($case.Name) malformed markers rejected" ($badRc -ne 0)
      Check "$($case.Name) rejection made no filesystem changes" ($beforeBad -ceq $afterBad)
      Check "$($case.Name) original user content preserved" ([System.IO.File]::ReadAllText($badAgents) -ceq $case.Body)
    }
  }
  $script:case = '-'
  Check "repo files unchanged" ((Snap $Repo) -ceq $repoBefore)
} finally {
  if (-not $script:realHome) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
}
Write-Host ""
Write-Host "PASS: $script:pass  FAIL: $script:fail"
if ($script:fail -eq 0) { Write-Host 'ALL PASS'; exit 0 } else { Write-Host 'FAILED'; exit 1 }
