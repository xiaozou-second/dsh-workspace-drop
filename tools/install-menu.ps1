#Requires -Version 5.1
<#
.SYNOPSIS
    Installs or refreshes the per-user "Open in DSH" Windows Explorer verb and
    the VBScript intake helper used by the workspace-drop DSH plugin.

.DESCRIPTION
    Windows PowerShell 5.1 compatible. HKCU only, no administrator rights, no
    HKLM writes, no scheduled tasks.

    Writes:
      <HelperDir>\open-in-dsh.vbs     rendered from open-in-dsh.vbs.tpl (UTF-16LE + BOM)
      <HelperDir>\helper.json         marker describing this install (UTF-8, no BOM)
      HKCU:\Software\Classes\Directory\shell\<KeyName>              (folder verb)
      HKCU:\Software\Classes\Directory\Background\shell\<KeyName>   (with -Background)

    If a previous helper.json exists it is read first, and verb keys recorded
    there that are no longer wanted (different KeyName, or the background verb
    was turned off) are deleted before the new keys are written. Installing the
    same arguments twice is idempotent.

    Stdout: exactly one JSON line, always:
      {"installed":true,"helper":"...","queue":"...","keys":["..."]}
      {"installed":false,"error":"..."}                        (exit code 1)

.PARAMETER HelperDir
    Absolute directory that receives open-in-dsh.vbs and helper.json.

.PARAMETER QueueDir
    Absolute queue directory that the helper writes *.path files into. It is
    created (recursively) even before the first click, so the Host can watch it.

.PARAMETER AppExe
    Absolute executable launched when a folder is opened. An empty string
    installs the verb without launching anything.

.PARAMETER Label
    Explorer verb text. Defaults to "Open in DSH".

.PARAMETER KeyName
    Verb key name below ...\Directory\shell and ...\Directory\Background\shell.

.PARAMETER Background
    Also add the folder-background verb, using %V in the command line.

.PARAMETER NoLaunch
    Force an empty @@APP_EXE@@ (test mode): the helper enqueues but never launches.

.PARAMETER TemplatePath
    Path to open-in-dsh.vbs.tpl. Defaults to the copy next to this script.

.EXAMPLE
    powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File install-menu.ps1 `
      -HelperDir "C:\Users\x\.dsh\workspace-intake\bin" `
      -QueueDir "C:\Users\x\.dsh\workspace-intake\queue" `
      -AppExe "C:\Program Files\DeepSeek Harness\DSH.exe" -Label "Open in DSH"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$HelperDir,
    [Parameter(Mandatory = $true)][string]$QueueDir,
    [string]$AppExe = '',
    [string]$Label = 'Open in DSH',
    [string]$KeyName = 'DSH.OpenInDsh',
    [switch]$Background,
    [switch]$NoLaunch,
    [string]$TemplatePath = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'

# PowerShell 5.1 writes redirected stdout with this encoding. The Host decodes
# stdout as UTF-8 (node:child_process concatenates Buffer chunks to a utf8
# string), so non-ASCII helper/queue/label values survive the round trip.
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # A console-less host can reject the setter; Write-JsonLine below is
    # encoding-independent anyway.
}

# Print exactly one JSON line to stdout as UTF-8 bytes, bypassing the console
# code page entirely so the Node Host always receives valid UTF-8.
function Write-JsonLine {
    param([string]$Json)
    $line = $Json + "`n"
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($line)
        $stdout = [Console]::OpenStandardOutput()
        $stdout.Write($bytes, 0, $bytes.Length)
        $stdout.Flush()
    } catch {
        [Console]::Out.WriteLine($Json)
    }
}

# One value of a rendered VBScript double-quoted string literal.
function ConvertTo-VbsStringValue {
    param([string]$Value)
    return $Value.Replace('"', '""')
}

function Read-HelperMarker {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $offset = 0
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $offset = 3
        }
        $text = [Text.Encoding]::UTF8.GetString($bytes, $offset, $bytes.Length - $offset)
        return (ConvertFrom-Json $text)
    } catch {
        return $null
    }
}

function Remove-VerbKey {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
}

# Create or refresh one Explorer verb key. The default value is the verb label
# and the "command" subkey default value is the command line Explorer runs.
# Icon and MultiSelectModel are written as REG_SZ (Explorer reads both as
# strings). An empty Icon removes a stale icon value.
function Set-VerbKey {
    param(
        [string]$Path,
        [string]$VerbLabel,
        [string]$CommandLine,
        [string]$IconValue = '',
        [switch]$SingleSelect
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    Set-Item -LiteralPath $Path -Value $VerbLabel
    $commandPath = $Path + '\command'
    if (-not (Test-Path -LiteralPath $commandPath)) {
        New-Item -Path $commandPath -Force | Out-Null
    }
    Set-Item -LiteralPath $commandPath -Value $CommandLine
    if ([string]::IsNullOrEmpty($IconValue)) {
        Remove-ItemProperty -LiteralPath $Path -Name 'Icon' -ErrorAction SilentlyContinue
    } else {
        New-ItemProperty -LiteralPath $Path -Name 'Icon' -Value $IconValue -PropertyType String -Force | Out-Null
    }
    if ($SingleSelect) {
        New-ItemProperty -LiteralPath $Path -Name 'MultiSelectModel' -Value 'Single' -PropertyType String -Force | Out-Null
    }
}

try {
    if ([string]::IsNullOrEmpty($HelperDir)) { throw 'HelperDir must not be empty' }
    if ([string]::IsNullOrEmpty($QueueDir)) { throw 'QueueDir must not be empty' }
    $keyNameValue = $KeyName.Trim()
    if ([string]::IsNullOrEmpty($keyNameValue)) { throw 'KeyName must not be empty' }
    if ($keyNameValue.Contains('\') -or $keyNameValue.Contains('/')) {
        throw ('KeyName must be a single registry key name: ' + $keyNameValue)
    }
    # With [CmdletBinding()] PowerShell 5.1 does not expose $PSScriptRoot inside
    # param() default expressions, so the template default is resolved here.
    if ([string]::IsNullOrEmpty($TemplatePath)) {
        $TemplatePath = Join-Path $PSScriptRoot 'open-in-dsh.vbs.tpl'
    }
    if (-not (Test-Path -LiteralPath $TemplatePath -PathType Leaf)) {
        throw ('template not found: ' + $TemplatePath)
    }

    $helperDirFull = [IO.Path]::GetFullPath($HelperDir)
    $queueDirFull = [IO.Path]::GetFullPath($QueueDir)
    $templateFull = [IO.Path]::GetFullPath($TemplatePath)

    # -NoLaunch installs an enqueue-only helper (test mode) and keeps the marker
    # honest: the recorded appExe is what the rendered helper would launch.
    $effectiveAppExe = ''
    if (-not $NoLaunch -and $AppExe -ne '') { $effectiveAppExe = $AppExe }
    $isBackground = [bool]$Background

    New-Item -ItemType Directory -Path $helperDirFull -Force | Out-Null
    New-Item -ItemType Directory -Path $queueDirFull -Force | Out-Null
    if (-not (Test-Path -LiteralPath $helperDirFull -PathType Container)) {
        throw ('could not create helper directory: ' + $helperDirFull)
    }
    if (-not (Test-Path -LiteralPath $queueDirFull -PathType Container)) {
        throw ('could not create queue directory: ' + $queueDirFull)
    }

    $markerPath = Join-Path $helperDirFull 'helper.json'
    $previous = Read-HelperMarker -Path $markerPath
    $previousKey = ''
    $previousBackground = $false
    if ($null -ne $previous) {
        $keyProperty = $previous.PSObject.Properties['keyName']
        if ($null -ne $keyProperty -and $null -ne $keyProperty.Value) {
            $previousKey = ([string]$keyProperty.Value).Trim()
        }
        $backgroundProperty = $previous.PSObject.Properties['background']
        if ($null -ne $backgroundProperty) {
            $previousBackground = [bool]$backgroundProperty.Value
        }
    }

    # Remove verb keys recorded by a previous install that this install does not
    # want: a different KeyName, or a background verb that was turned off.
    if (-not [string]::IsNullOrEmpty($previousKey)) {
        if ($previousKey -ne $keyNameValue) {
            Remove-VerbKey ('HKCU:\Software\Classes\Directory\shell\' + $previousKey)
            Remove-VerbKey ('HKCU:\Software\Classes\Directory\Background\shell\' + $previousKey)
        } elseif ($previousBackground -and -not $isBackground) {
            Remove-VerbKey ('HKCU:\Software\Classes\Directory\Background\shell\' + $keyNameValue)
        }
    }

    # Render the helper from the template. The token values are plain absolute
    # paths; only VBScript double-quote doubling is needed.
    $templateText = [IO.File]::ReadAllText($templateFull, (New-Object System.Text.UTF8Encoding($false)))
    if ($templateText.IndexOf('@@QUEUE_DIR@@') -lt 0) {
        throw 'template is missing the @@QUEUE_DIR@@ token'
    }
    if ($templateText.IndexOf('@@APP_EXE@@') -lt 0) {
        throw 'template is missing the @@APP_EXE@@ token'
    }
    $rendered = $templateText.Replace('@@QUEUE_DIR@@', (ConvertTo-VbsStringValue -Value $queueDirFull))
    $rendered = $rendered.Replace('@@APP_EXE@@', (ConvertTo-VbsStringValue -Value $effectiveAppExe))

    $helperPath = Join-Path $helperDirFull 'open-in-dsh.vbs'
    $tempHelperPath = Join-Path $helperDirFull 'open-in-dsh.vbs.tmp'
    $utf16 = New-Object System.Text.UnicodeEncoding($false, $true)
    [IO.File]::WriteAllText($tempHelperPath, $rendered, $utf16)
    if (Test-Path -LiteralPath $helperPath -PathType Leaf) {
        Remove-Item -LiteralPath $helperPath -Force -ErrorAction SilentlyContinue
    }
    [IO.File]::Move($tempHelperPath, $helperPath)

    $iconValue = ''
    if ($effectiveAppExe -ne '') {
        $iconValue = '"' + $effectiveAppExe + '",0'
    }
    $helperCommand = 'wscript.exe //B "' + $helperPath + '" "%1"'
    $folderKey = 'HKCU:\Software\Classes\Directory\shell\' + $keyNameValue
    Set-VerbKey -Path $folderKey -VerbLabel $Label -CommandLine $helperCommand -IconValue $iconValue -SingleSelect
    $createdKeys = @($folderKey)

    if ($isBackground) {
        $backgroundKey = 'HKCU:\Software\Classes\Directory\Background\shell\' + $keyNameValue
        $backgroundCommand = 'wscript.exe //B "' + $helperPath + '" "%V"'
        Set-VerbKey -Path $backgroundKey -VerbLabel $Label -CommandLine $backgroundCommand -IconValue $iconValue
        $createdKeys += $backgroundKey
    }

    # The marker is the only record of which KeyName/background scope belongs to
    # this install; remove-menu.ps1 reads it back.
    $markerObject = [ordered]@{
        version    = 1
        appExe     = $effectiveAppExe
        queueDir   = $queueDirFull
        keyName    = $keyNameValue
        label      = $Label
        background = $isBackground
    }
    $markerJson = $markerObject | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($markerPath, $markerJson, (New-Object System.Text.UTF8Encoding($false)))

    $resultObject = [ordered]@{
        installed = $true
        helper    = $helperPath
        queue     = $queueDirFull
        keys      = @($createdKeys)
    }
    Write-JsonLine (($resultObject | ConvertTo-Json -Compress))
    exit 0
} catch {
    $message = $_.Exception.Message
    if ([string]::IsNullOrEmpty($message)) { $message = 'unknown error' }
    $errorObject = [ordered]@{
        installed = $false
        error     = $message
    }
    Write-JsonLine (($errorObject | ConvertTo-Json -Compress))
    exit 1
}
