#Requires -Version 5.1
<#
.SYNOPSIS
    Self-test for the workspace-drop Windows Explorer tooling:
    tools/install-menu.ps1, tools/remove-menu.ps1 and tools/open-in-dsh.vbs.tpl.

.DESCRIPTION
    Run with Windows PowerShell 5.1:
        powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-menu.ps1

    The test is self-contained and disposable:
    - all files live under a new directory in $env:TEMP;
    - the helper and queue directories intentionally contain spaces and Chinese
      characters, and the queued folder name is Chinese with a space;
    - the HKCU verb key is a disposable "DSH.WorkspaceDropSelfTest" name;
    - installs are done with -NoLaunch so the helper never starts an app;
    - every registry key, helper file and temp directory created by the test is
      removed in a finally block (also when a check fails);
    - the test never touches the real DSH.OpenInDsh key or the real DSH profile.

    It prints PASS/FAIL lines plus a summary and exits non-zero when any check
    fails.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # Only affects how PASS/FAIL text renders in the console; checks do not care.
}

# ---------------------------------------------------------------------------
# Result bookkeeping
# ---------------------------------------------------------------------------
$script:passCount = 0
$script:failCount = 0
$script:failNotes = New-Object System.Collections.Generic.List[string]

function Check {
    param(
        [bool]$Condition,
        [string]$CheckName,
        [string]$Detail = ''
    )
    if ($Condition) {
        $script:passCount = $script:passCount + 1
        Write-Host ('PASS  ' + $CheckName)
    } else {
        $script:failCount = $script:failCount + 1
        $note = $CheckName
        if (-not [string]::IsNullOrEmpty($Detail)) {
            $note = $note + ' :: ' + $Detail
        }
        $script:failNotes.Add($note)
        Write-Host ('FAIL  ' + $note)
    }
}

# ---------------------------------------------------------------------------
# Child process helpers. Windows PowerShell 5.1 has no ProcessStartInfo
# ArgumentList API, so the CreateProcess command line is quoted manually here.
# The test only passes paths, labels and switches (no embedded quotes, no
# trailing backslashes), which keeps this tiny quoting helper sufficient.
# ---------------------------------------------------------------------------
function ConvertTo-QuotedArgument {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return '""' }
    if ($Value -notmatch '\s') { return $Value }
    return '"' + $Value + '"'
}

function Join-CommandLine {
    param([string[]]$Arguments)
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($argument in $Arguments) {
        $parts.Add((ConvertTo-QuotedArgument -Value $argument))
    }
    return ($parts -join ' ')
}

function Get-WindowsPowerShellPath {
    $candidate = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    return 'powershell.exe'
}

function Invoke-PowerShellScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ScriptArguments = @()
    )
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + $ScriptArguments
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = (Get-WindowsPowerShellPath)
    $startInfo.Arguments = (Join-CommandLine -Arguments $arguments)
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = $utf8
    $startInfo.StandardErrorEncoding = $utf8
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    $exitCode = $process.ExitCode
    $process.Dispose()
    return [pscustomobject]@{ ExitCode = $exitCode; Stdout = $stdout; Stderr = $stderr }
}

function ConvertFrom-ReportText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $lines = @($Text -split "\r?\n" | Where-Object { $_.Trim() -ne '' })
    for ($index = $lines.Count - 1; $index -ge 0; $index = $index - 1) {
        try {
            return ($lines[$index].Trim() | ConvertFrom-Json)
        } catch {
            # Not JSON; keep looking (the Host scans lines the same way).
        }
    }
    return $null
}

# wscript.exe is a GUI-subsystem executable, so PowerShell's & operator does not
# wait for it. Always use CreateProcess + WaitForExit in the test.
function Invoke-WscriptHelper {
    param(
        [Parameter(Mandatory = $true)][string]$VbsPath,
        [string[]]$ScriptArguments = @()
    )
    $wscriptLocal = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $argumentLine = '//B "' + $VbsPath + '"'
    foreach ($argument in $ScriptArguments) {
        if ([string]::IsNullOrEmpty($argument)) {
            $argumentLine = $argumentLine + ' ""'
        } else {
            $argumentLine = $argumentLine + ' "' + $argument + '"'
        }
    }
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $wscriptLocal
    $startInfo.Arguments = $argumentLine
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    [void]$process.Start()
    $exited = $process.WaitForExit(30000)
    if (-not $exited) {
        try { $process.Kill() } catch { }
    }
    $exitCode = -1
    if ($exited) { $exitCode = $process.ExitCode }
    $process.Dispose()
    return [pscustomobject]@{ TimedOut = (-not $exited); ExitCode = $exitCode }
}

# ---------------------------------------------------------------------------
# Registry helpers (Get-ItemProperty per the plugin contract)
# ---------------------------------------------------------------------------
function Get-RegistryDefaultValue {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $item = Get-ItemProperty -LiteralPath $Path -ErrorAction Stop
    return $item.'(default)'
}

function Get-RegistryStringValue {
    param([string]$Path, [string]$ValueName)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $item = Get-ItemProperty -LiteralPath $Path -Name $ValueName -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    return $item.$ValueName
}

# ---------------------------------------------------------------------------
# Disposable test fixture. Chinese strings are built from code points so this
# file stays pure ASCII and is safe to read under any ANSI code page.
# ---------------------------------------------------------------------------
$chineseHelper = (-join @([char]0x8F85, [char]0x52A9)) + ' helper'      # fu zhu helper
$chineseQueue = (-join @([char]0x961F, [char]0x5217)) + ' queue'        # dui lie queue
$chineseFolderName = -join @([char]0x6D4B, [char]0x8BD5, [char]0x20, [char]0x5DE5, [char]0x4F5C, [char]0x533A)  # ce shi gong zuo qu
$chineseLabel = (-join @([char]0x5728, [char]0x20)) + 'DSH ' + (-join @([char]0x4E2D, [char]0x6253, [char]0x5F00))  # zai DSH zhong da kai
$chineseExeName = (-join @([char]0x5E94, [char]0x7528)) + ' app.exe'     # ying yong app.exe

$toolsDir = $PSScriptRoot
$installScript = Join-Path $toolsDir 'install-menu.ps1'
$removeScript = Join-Path $toolsDir 'remove-menu.ps1'
$templatePath = Join-Path $toolsDir 'open-in-dsh.vbs.tpl'
$wscriptPath = Join-Path $env:SystemRoot 'System32\wscript.exe'

$keyName = 'DSH.WorkspaceDropSelfTest'
$altKeyName = 'DSH.WorkspaceDropSelfTestAlt'
$regDirectory = 'HKCU:\Software\Classes\Directory\shell\' + $keyName
$regBackground = 'HKCU:\Software\Classes\Directory\Background\shell\' + $keyName
$regAltDirectory = 'HKCU:\Software\Classes\Directory\shell\' + $altKeyName
$regAltBackground = 'HKCU:\Software\Classes\Directory\Background\shell\' + $altKeyName

$testRoot = Join-Path $env:TEMP ('dsh-workspace-drop-selftest-' + [Guid]::NewGuid().ToString('N'))
$helperDir = Join-Path $testRoot $chineseHelper
$queueDir = Join-Path $testRoot $chineseQueue
$folder = Join-Path $testRoot $chineseFolderName
$fakeExe = Join-Path $testRoot $chineseExeName
$helperPath = Join-Path $helperDir 'open-in-dsh.vbs'
$markerPath = Join-Path $helperDir 'helper.json'
$folderCommand = 'wscript.exe //B "' + $helperPath + '" "%1"'
$backgroundCommand = 'wscript.exe //B "' + $helperPath + '" "%V"'

function Get-QueuePathFiles {
    if (-not (Test-Path -LiteralPath $queueDir -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $queueDir -Filter '*.path' -File -ErrorAction SilentlyContinue)
}

Write-Host 'workspace-drop Explorer menu self-test'
Write-Host ('  PowerShell : ' + $PSVersionTable.PSVersion.ToString())
Write-Host ('  test root  : ' + $testRoot)
Write-Host ('  helper dir : ' + $helperDir)
Write-Host ('  queue dir  : ' + $queueDir)
Write-Host ('  folder     : ' + $folder)
Write-Host ''

try {
    # -----------------------------------------------------------------------
    # Fixture and prerequisites
    # -----------------------------------------------------------------------
    New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $folder -Force | Out-Null

    Check (Test-Path -LiteralPath $installScript -PathType Leaf) 'install-menu.ps1 exists'
    Check (Test-Path -LiteralPath $removeScript -PathType Leaf) 'remove-menu.ps1 exists'
    Check (Test-Path -LiteralPath $templatePath -PathType Leaf) 'open-in-dsh.vbs.tpl exists'
    Check (Test-Path -LiteralPath $wscriptPath -PathType Leaf) 'wscript.exe is available (VBScript host)'
    Check (-not (Test-Path -LiteralPath $helperDir)) 'test helper dir does not exist before install'
    Check (-not (Test-Path -LiteralPath $regDirectory)) 'test registry key is clean before install'

    # -----------------------------------------------------------------------
    # Install A: folder + background verb, -NoLaunch, Unicode label, empty exe
    # -----------------------------------------------------------------------
    $installA = Invoke-PowerShellScript -ScriptPath $installScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-QueueDir', $queueDir, '-AppExe', '',
        '-Label', $chineseLabel, '-KeyName', $keyName, '-Background', '-NoLaunch'
    )
    $reportA = ConvertFrom-ReportText -Text $installA.Stdout
    Check ($installA.ExitCode -eq 0) 'install A exits 0' ('exit=' + $installA.ExitCode + ' stderr=' + $installA.Stderr)
    Check ($null -ne $reportA) 'install A prints valid JSON' ('stdout=' + $installA.Stdout + ' stderr=' + $installA.Stderr)
    if ($null -ne $reportA) {
        Check ($reportA.installed -eq $true) 'install A reports installed:true'
        Check ($reportA.helper -eq $helperPath) 'install A reports helper path (Unicode)'
        Check ($reportA.queue -eq $queueDir) 'install A reports queue path (Unicode)'
        Check (@($reportA.keys).Count -eq 2) 'install A reports two verb keys' ('keys=' + (@($reportA.keys) -join ','))
        Check (@($reportA.keys) -contains $regDirectory) 'install A reports the folder verb key'
        Check (@($reportA.keys) -contains $regBackground) 'install A reports the background verb key'
    }
    $stdoutLinesA = @($installA.Stdout -split "\r?\n" | Where-Object { $_.Trim() -ne '' })
    Check ($stdoutLinesA.Count -eq 1) 'install A stdout is exactly one JSON line'

    Check ((Get-RegistryDefaultValue -Path $regDirectory) -ceq $chineseLabel) 'folder verb default value is the Unicode label'
    Check ((Get-RegistryDefaultValue -Path ($regDirectory + '\command')) -ceq $folderCommand) 'folder verb command is wscript.exe //B + helper + "%1"'
    Check ((Get-RegistryStringValue -Path $regDirectory -ValueName 'MultiSelectModel') -eq 'Single') 'folder verb MultiSelectModel is Single'
    Check ($null -eq (Get-RegistryStringValue -Path $regDirectory -ValueName 'Icon')) 'folder verb has no Icon when AppExe is empty'
    Check ((Get-RegistryDefaultValue -Path $regBackground) -ceq $chineseLabel) 'background verb default value is the Unicode label'
    Check ((Get-RegistryDefaultValue -Path ($regBackground + '\command')) -ceq $backgroundCommand) 'background verb command uses "%V"'
    Check (Test-Path -LiteralPath ($regDirectory + '\command')) 'folder verb command subkey exists'
    Check (Test-Path -LiteralPath ($regBackground + '\command')) 'background verb command subkey exists'

    Check (Test-Path -LiteralPath $helperPath -PathType Leaf) 'helper VBS was rendered'
    $helperBytes = [IO.File]::ReadAllBytes($helperPath)
    Check ($helperBytes.Length -gt 2 -and $helperBytes[0] -eq 0xFF -and $helperBytes[1] -eq 0xFE) 'helper VBS is UTF-16LE with BOM'
    $helperText = [IO.File]::ReadAllText($helperPath)
    Check ($helperText.Contains($queueDir)) 'helper VBS embeds the queue dir (Unicode survives rendering)'
    Check (-not $helperText.Contains('@@QUEUE_DIR@@') -and -not $helperText.Contains('@@APP_EXE@@')) 'template tokens are fully replaced'

    Check (Test-Path -LiteralPath $markerPath -PathType Leaf) 'helper.json marker was written'
    $markerA = ConvertFrom-Json ([IO.File]::ReadAllText($markerPath))
    Check ($markerA.version -eq 1) 'marker version is 1'
    Check ($markerA.appExe -eq '') 'marker appExe is empty for -NoLaunch'
    Check ($markerA.queueDir -eq $queueDir) 'marker queueDir round-trips (Unicode)'
    Check ($markerA.keyName -eq $keyName) 'marker keyName is correct'
    Check ($markerA.label -ceq $chineseLabel) 'marker label round-trips (Unicode)'
    Check ($markerA.background -eq $true) 'marker background is true'

    # -----------------------------------------------------------------------
    # Install B: refresh without -Background, with a non-existent fake AppExe
    # (the helper checks FileExists before launching, so nothing can start).
    # -----------------------------------------------------------------------
    $installB = Invoke-PowerShellScript -ScriptPath $installScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-QueueDir', $queueDir,
        '-AppExe', $fakeExe, '-Label', 'Open in DSH', '-KeyName', $keyName
    )
    $reportB = ConvertFrom-ReportText -Text $installB.Stdout
    Check ($installB.ExitCode -eq 0) 'install B exits 0' ('exit=' + $installB.ExitCode + ' stderr=' + $installB.Stderr)
    if ($null -ne $reportB) {
        Check ($reportB.installed -eq $true) 'install B reports installed:true'
        Check (@($reportB.keys).Count -eq 1) 'install B reports only the folder verb key' ('keys=' + (@($reportB.keys) -join ','))
    }
    Check ((Get-RegistryDefaultValue -Path $regDirectory) -ceq 'Open in DSH') 'folder verb label refreshed to Open in DSH'
    $actualIcon = Get-RegistryStringValue -Path $regDirectory -ValueName 'Icon'
    Check ($actualIcon -ceq ('"' + $fakeExe + '",0')) 'folder verb Icon is quoted AppExe + ,0' ('icon=' + $actualIcon)
    Check (-not (Test-Path -LiteralPath $regBackground)) 'stale background verb key was removed on refresh'
    $helperTextB = [IO.File]::ReadAllText($helperPath)
    Check ($helperTextB.Contains($fakeExe)) 'helper VBS embeds the refreshed AppExe (Unicode)'
    $markerB = ConvertFrom-Json ([IO.File]::ReadAllText($markerPath))
    Check ($markerB.appExe -eq $fakeExe) 'marker appExe records the launched exe'
    Check ($markerB.background -eq $false) 'marker background is false after refresh'
    Check (-not (Test-Path -LiteralPath $fakeExe)) 'fake AppExe does not exist (nothing can be launched)'

    # -----------------------------------------------------------------------
    # Install C: -NoLaunch forces an enqueue-only helper again; clear the Icon
    # -----------------------------------------------------------------------
    $installC = Invoke-PowerShellScript -ScriptPath $installScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-QueueDir', $queueDir,
        '-Label', 'Open in DSH', '-KeyName', $keyName, '-NoLaunch'
    )
    $reportC = ConvertFrom-ReportText -Text $installC.Stdout
    Check ($installC.ExitCode -eq 0) 'install C exits 0' ('exit=' + $installC.ExitCode + ' stderr=' + $installC.Stderr)
    if ($null -ne $reportC) { Check ($reportC.installed -eq $true) 'install C reports installed:true' }
    Check ($null -eq (Get-RegistryStringValue -Path $regDirectory -ValueName 'Icon')) 'stale Icon was removed when AppExe became empty'
    Check ((Get-RegistryDefaultValue -Path ($regDirectory + '\command')) -ceq $folderCommand) 'folder verb command is intact after refresh'
    $helperTextC = [IO.File]::ReadAllText($helperPath)
    Check (-not $helperTextC.Contains($fakeExe)) 'helper VBS no longer embeds the old AppExe'
    $markerC = ConvertFrom-Json ([IO.File]::ReadAllText($markerPath))
    Check ($markerC.appExe -eq '') 'marker appExe is empty again for -NoLaunch'

    # Idempotency: an identical install must succeed and change nothing.
    $installC2 = Invoke-PowerShellScript -ScriptPath $installScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-QueueDir', $queueDir,
        '-Label', 'Open in DSH', '-KeyName', $keyName, '-NoLaunch'
    )
    $reportC2 = ConvertFrom-ReportText -Text $installC2.Stdout
    Check ($installC2.ExitCode -eq 0 -and $null -ne $reportC2 -and $reportC2.installed -eq $true) 'repeated install is idempotent'
    Check ((Get-RegistryDefaultValue -Path $regDirectory) -ceq 'Open in DSH') 'label is still correct after the idempotent reinstall'

    # -----------------------------------------------------------------------
    # Enqueue: missing / blank arguments are ignored, one real click queues one
    # UTF-16LE *.path file whose content is exactly the folder path.
    # -----------------------------------------------------------------------
    Check (@(Get-QueuePathFiles).Count -eq 0) 'queue is empty before any helper run'

    $runNoArg = Invoke-WscriptHelper -VbsPath $helperPath -ScriptArguments @()
    Check ($runNoArg.ExitCode -eq 0) 'helper without arguments exits 0'
    Check (@(Get-QueuePathFiles).Count -eq 0) 'helper without arguments writes nothing'

    $runBlankArg = Invoke-WscriptHelper -VbsPath $helperPath -ScriptArguments @('')
    Check ($runBlankArg.ExitCode -eq 0) 'helper with a blank argument exits 0'
    Check (@(Get-QueuePathFiles).Count -eq 0) 'helper with a blank argument writes nothing'

    $runFolder = Invoke-WscriptHelper -VbsPath $helperPath -ScriptArguments @($folder)
    Check ($runFolder.ExitCode -eq 0) 'helper for a folder exits 0'
    $queueFiles = Get-QueuePathFiles
    Check ($queueFiles.Count -eq 1) 'helper wrote exactly one *.path file' ('count=' + $queueFiles.Count + ' exit=' + $runFolder.ExitCode)
    if ($queueFiles.Count -eq 1) {
        $queueFile = $queueFiles[0]
        Check ($queueFile.Extension -eq '.path') 'queue file ends with .path'
        Check ($queueFile.Name -match '^dsh-[0-9]+-[0-9]+-[0-9]+\.path$') 'queue file name is unique and matches dsh-*.path' ('name=' + $queueFile.Name)
        $queueBytes = [IO.File]::ReadAllBytes($queueFile.FullName)
        Check ($queueBytes.Length -ge 2 -and $queueBytes[0] -eq 0xFF -and $queueBytes[1] -eq 0xFE) 'queue file starts with the UTF-16LE BOM (FF FE)'
        $decoded = [Text.Encoding]::Unicode.GetString($queueBytes, 2, $queueBytes.Length - 2)
        Check ($decoded -ceq $folder) 'queue content decodes to exactly the folder path (Unicode)' ('decoded=[' + $decoded + ']')
        $expectedBytes = [Text.Encoding]::Unicode.GetBytes($folder)
        Check ($queueBytes.Length -eq ($expectedBytes.Length + 2)) 'queue file holds exactly BOM + path with no trailing newline'
        $tempLeftovers = @(Get-ChildItem -LiteralPath $queueDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*.tmp' })
        Check ($tempLeftovers.Count -eq 0) 'no temporary .tmp files are left in the queue'
    }

    # -----------------------------------------------------------------------
    # Install D: a different KeyName must remove the previously recorded keys
    # -----------------------------------------------------------------------
    $installD = Invoke-PowerShellScript -ScriptPath $installScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-QueueDir', $queueDir,
        '-Label', 'Open in DSH', '-KeyName', $altKeyName, '-NoLaunch'
    )
    $reportD = ConvertFrom-ReportText -Text $installD.Stdout
    Check ($installD.ExitCode -eq 0) 'install D (new KeyName) exits 0' ('exit=' + $installD.ExitCode + ' stderr=' + $installD.Stderr)
    if ($null -ne $reportD) {
        Check ($reportD.installed -eq $true) 'install D reports installed:true'
        Check (@($reportD.keys).Count -eq 1 -and @($reportD.keys) -contains $regAltDirectory) 'install D reports the alt folder verb key'
    }
    Check (-not (Test-Path -LiteralPath $regDirectory)) 'old KeyName folder verb was removed by the refresh'
    Check (-not (Test-Path -LiteralPath $regBackground)) 'old KeyName background verb was removed by the refresh'
    Check ((Get-RegistryDefaultValue -Path $regAltDirectory) -ceq 'Open in DSH') 'alt KeyName folder verb exists with the label'
    $markerD = ConvertFrom-Json ([IO.File]::ReadAllText($markerPath))
    Check ($markerD.keyName -eq $altKeyName) 'marker records the new KeyName'

    # -----------------------------------------------------------------------
    # Remove: every recorded key, helper files and empty helper dir are gone;
    # queue dir and the queued *.path file survive.
    # -----------------------------------------------------------------------
    $removeA = Invoke-PowerShellScript -ScriptPath $removeScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-KeyName', $altKeyName
    )
    $reportRemove = ConvertFrom-ReportText -Text $removeA.Stdout
    Check ($removeA.ExitCode -eq 0) 'remove exits 0' ('exit=' + $removeA.ExitCode + ' stderr=' + $removeA.Stderr)
    Check ($null -ne $reportRemove) 'remove prints valid JSON' ('stdout=' + $removeA.Stdout)
    if ($null -ne $reportRemove) {
        Check ($reportRemove.removed -eq $true) 'remove reports removed:true'
        Check (@($reportRemove.keys).Count -eq 2) 'remove reports both recorded scopes' ('keys=' + (@($reportRemove.keys) -join ','))
        Check (@($reportRemove.keys) -contains $regAltDirectory) 'remove reports the Directory scope'
        Check (@($reportRemove.keys) -contains $regAltBackground) 'remove reports the Background scope'
    }
    $stdoutLinesRemove = @($removeA.Stdout -split "\r?\n" | Where-Object { $_.Trim() -ne '' })
    Check ($stdoutLinesRemove.Count -eq 1) 'remove stdout is exactly one JSON line'
    Check (-not (Test-Path -LiteralPath $regAltDirectory)) 'alt folder verb key is gone'
    Check (-not (Test-Path -LiteralPath $regAltBackground)) 'alt background verb key is gone'
    Check (-not (Test-Path -LiteralPath $helperPath)) 'helper VBS is gone'
    Check (-not (Test-Path -LiteralPath $markerPath)) 'helper.json is gone'
    Check (-not (Test-Path -LiteralPath $helperDir)) 'empty helper directory is gone'
    Check (Test-Path -LiteralPath $queueDir -PathType Container) 'queue directory is preserved'
    Check (@(Get-QueuePathFiles).Count -eq 1) 'queued .path file is preserved'

    # Idempotent removal: second run still exits 0 and reports success.
    $removeB = Invoke-PowerShellScript -ScriptPath $removeScript -ScriptArguments @(
        '-HelperDir', $helperDir, '-KeyName', $altKeyName
    )
    $reportRemoveB = ConvertFrom-ReportText -Text $removeB.Stdout
    Check ($removeB.ExitCode -eq 0 -and $null -ne $reportRemoveB -and $reportRemoveB.removed -eq $true) 'repeated remove is idempotent'
} catch {
    $script:failCount = $script:failCount + 1
    $message = $_.Exception.Message
    if ([string]::IsNullOrEmpty($message)) { $message = 'unknown error' }
    $script:failNotes.Add('unexpected exception :: ' + $message)
    Write-Host ('FAIL  unexpected exception :: ' + $message)
    Write-Host $_.ScriptStackTrace
} finally {
    # Always leave the machine and the temp directory as clean as possible.
    try {
        if (Test-Path -LiteralPath $removeScript -PathType Leaf) {
            [void](Invoke-PowerShellScript -ScriptPath $removeScript -ScriptArguments @(
                '-HelperDir', $helperDir, '-KeyName', $keyName
            ))
        }
    } catch { }
    $cleanupKeys = @($regDirectory, $regBackground, $regAltDirectory, $regAltBackground)
    foreach ($registryPath in $cleanupKeys) {
        try {
            if (Test-Path -LiteralPath $registryPath) {
                Remove-Item -LiteralPath $registryPath -Recurse -Force -ErrorAction SilentlyContinue
            }
        } catch { }
    }
    try {
        if (Test-Path -LiteralPath $testRoot) {
            Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    foreach ($registryPath in $cleanupKeys) {
        Check (-not (Test-Path -LiteralPath $registryPath)) ('cleanup: ' + $registryPath + ' is gone')
    }
    Check (-not (Test-Path -LiteralPath $testRoot)) 'cleanup: temp test root is gone'
}

Write-Host ''
Write-Host ('Self-test result: ' + $script:passCount + ' passed, ' + $script:failCount + ' failed')
if ($script:failCount -gt 0) {
    foreach ($note in $script:failNotes) {
        Write-Host ('  FAILED: ' + $note)
    }
    exit 1
}
Write-Host 'RESULT: PASS'
exit 0
