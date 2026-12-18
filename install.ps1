# Installs the GPT-6.3 Astra skills, the Codex profile and the AGENTS.md rules.
# Safe to run twice: a second run changes nothing. Nothing of yours is lost:
# anything that differs is backed up first, and the AGENTS.md rules go in one
# marked block that is replaced on re-run. Your config.toml is never touched.
$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
$skillsDir = Join-Path $HOME '.agents\skills'
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$stamp = (Get-Date -Format 'yyyyMMdd-HHmmss') + "-$PID"
$begin = '<!-- BEGIN 101-percent-of-astra-6.3 -->'
$end = '<!-- END 101-percent-of-astra-6.3 -->'
$utf8 = New-Object System.Text.UTF8Encoding $false

# Validate the managed block before creating directories or changing any files.
# A malformed marker pair must never cause the replacement pass to discard
# the user's remaining AGENTS.md content.
$agents = Join-Path $codexHome 'AGENTS.md'
if (Test-Path -LiteralPath $agents -PathType Leaf) {
  $inside = $false
  $beginCount = 0
  $endCount = 0
  foreach ($line in [System.IO.File]::ReadAllLines($agents)) {
    if ($line -ceq $begin) {
      if ($inside) { throw "Error: $agents has nested or duplicated 101-percent BEGIN markers. No files were changed." }
      $inside = $true
      $beginCount++
    } elseif ($line -ceq $end) {
      if (-not $inside) { throw "Error: $agents has an unmatched or out-of-order 101-percent END marker. No files were changed." }
      $inside = $false
      $endCount++
    }
  }
  if ($inside -or $beginCount -ne $endCount -or $beginCount -gt 1) {
    throw "Error: $agents has an unmatched or duplicated 101-percent marker. No files were changed."
  }
}

function Test-SameDir($a, $b) {
  if (-not (Test-Path -LiteralPath $b -PathType Container)) { return $false }
  $a = (Resolve-Path -LiteralPath $a).ProviderPath
  $b = (Resolve-Path -LiteralPath $b).ProviderPath
  $fa = @(Get-ChildItem -LiteralPath $a -Recurse -File | ForEach-Object { $_.FullName.Substring($a.Length) } | Sort-Object)
  $fb = @(Get-ChildItem -LiteralPath $b -Recurse -File | ForEach-Object { $_.FullName.Substring($b.Length) } | Sort-Object)
  if (($fa -join '|') -cne ($fb -join '|')) { return $false }
  foreach ($f in $fa) {
    if ((Get-FileHash -LiteralPath ($a + $f)).Hash -ne (Get-FileHash -LiteralPath ($b + $f)).Hash) { return $false }
  }
  return $true
}

New-Item -ItemType Directory -Force $skillsDir, $codexHome | Out-Null

Write-Host "Skills -> $skillsDir"
Get-ChildItem (Join-Path $here 'skills') -Directory | ForEach-Object {
  $dest = Join-Path $skillsDir $_.Name
  if (Test-Path -LiteralPath $dest) {
    if (Test-SameDir $_.FullName $dest) {
      Write-Host "  = $($_.Name) (already up to date)"
      return
    }
    # Backups go outside the skills dir, so Codex never loads two skills with one name.
    $bk = Join-Path $HOME ".agents\skills-backup\$stamp"
    New-Item -ItemType Directory -Force $bk | Out-Null
    Move-Item -LiteralPath $dest (Join-Path $bk $_.Name)
    Write-Host "  backed up old $($_.Name) -> $bk"
  }
  Copy-Item -LiteralPath $_.FullName $dest -Recurse
  Write-Host "  + $($_.Name)"
}

$profileSrc = Join-Path $here 'config\astra.config.toml'
$profileFile = Join-Path $codexHome 'astra.config.toml'
Write-Host "Profile -> $profileFile"
if ((Test-Path -LiteralPath $profileFile) -and ((Get-FileHash -LiteralPath $profileSrc).Hash -eq (Get-FileHash -LiteralPath $profileFile).Hash)) {
  Write-Host '  = already up to date'
} else {
  if (Test-Path -LiteralPath $profileFile) {
    Copy-Item -LiteralPath $profileFile "$profileFile.bak-101-percent-of-astra-6.3-$stamp"
    Write-Host "  backed up old profile -> $profileFile.bak-101-percent-of-astra-6.3-$stamp"
  }
  Copy-Item -LiteralPath $profileSrc $profileFile -Force
  Write-Host '  + astra.config.toml'
}

Write-Host "AGENTS.md rules -> $agents"
$kept = ''
$old = $null
$nl = "`n"
$enc = $utf8
if (Test-Path -LiteralPath $agents) {
  # Keep the file's own style: CRLF line endings and a UTF-8 BOM stay as they were.
  $bytes = [System.IO.File]::ReadAllBytes($agents)
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object System.Text.UTF8Encoding $true }
  $old = [System.IO.File]::ReadAllText($agents)
  if ($old.Contains("`r`n")) { $nl = "`r`n" }
  $lines = [System.IO.File]::ReadAllLines($agents)
  $out = New-Object System.Collections.Generic.List[string]
  $skip = $false
  foreach ($l in $lines) {
    if ($l -ceq $begin) { $skip = $true; continue }
    if ($l -ceq $end) { $skip = $false; continue }
    if (-not $skip) { $out.Add($l) }
  }
  $kept = ($out -join $nl).TrimEnd()
  if ($kept) { $kept += "$nl$nl" }
}
$rules = [System.IO.File]::ReadAllText((Join-Path $here 'AGENTS.md')).Replace("`r`n", "`n").TrimEnd().Replace("`n", $nl)
$new = "$kept$begin$nl$rules$nl$end$nl"
if ($old -ceq $new) {
  Write-Host '  = already up to date'
} else {
  if ($null -ne $old) {
    Copy-Item -LiteralPath $agents "$agents.bak-101-percent-of-astra-6.3-$stamp"
    Write-Host "  backed up your AGENTS.md -> $agents.bak-101-percent-of-astra-6.3-$stamp"
  }
  [System.IO.File]::WriteAllText($agents, $new, $enc)
  Write-Host '  rules block written (your own lines are kept)'
}

if (Test-Path -LiteralPath (Join-Path $codexHome 'AGENTS.override.md')) {
  Write-Host ''
  Write-Host "Note: $(Join-Path $codexHome 'AGENTS.override.md') exists. Codex reads it instead of AGENTS.md,"
  Write-Host 'so the rules block above is not used until you move your rules out of it.'
}

Write-Host ''
Write-Host 'Done. Start Codex with:  codex -p astra'
Write-Host 'First step:  $astra-tune-instructions'
