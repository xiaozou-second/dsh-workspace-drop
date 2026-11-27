' ===========================================================================
' open-in-dsh.vbs.tpl - DeepSeek Harness (DSH) Explorer intake helper TEMPLATE
'
' Rendered by tools/install-menu.ps1 into:
'     <HelperDir>\open-in-dsh.vbs
' The rendered helper is written as UTF-16LE with BOM so that non-ASCII
' (for example Chinese) helper/queue paths survive regardless of the system
' ANSI code page. Do not save a rendered copy as UTF-8 without BOM: Windows
' Script Host decodes such files with the system ANSI code page.
'
' TEMPLATE TOKENS (exact names, each appears exactly once, always inside a
' double-quoted VBScript string; install-menu.ps1 replaces them verbatim and
' escapes embedded double quotes by doubling them):
'     @@QUEUE_DIR@@   absolute queue directory; one *.path file is written here
'     @@APP_EXE@@     absolute executable to launch when a folder is opened;
'                     an empty string disables launching (used by the tests)
'
' Runtime contract (invoked by Explorer):
'     wscript.exe //B "<HelperDir>\open-in-dsh.vbs" "<folder path>"   (Directory verb)
'     wscript.exe //B "<HelperDir>\open-in-dsh.vbs" "%V"              (-Background verb)
'
' Behavior:
'   - a missing/blank folder argument is ignored silently;
'   - the queue directory is created recursively when missing;
'   - exactly ONE unique file <name>.path is written into the queue directory;
'     its content is exactly the folder path, encoded UTF-16LE with BOM and
'     with no trailing newline (Scripting.FileSystemObject CreateTextFile with
'     unicode=True). A temporary ".tmp" name is written first and then renamed,
'     so the Node Host never observes a partially written *.path file;
'   - when @@APP_EXE@@ is non-empty AND the file exists, it is launched with
'     window style 1 and no wait (WScript.Shell.Run); when it is empty or
'     missing nothing is launched;
'   - no console window, message box or error popup is ever shown; every error
'     is swallowed and the process still exits 0.
' ===========================================================================

Option Explicit
On Error Resume Next

Dim QUEUE_DIR
Dim APP_EXE
QUEUE_DIR = "@@QUEUE_DIR@@"
APP_EXE = "@@APP_EXE@@"

Main
WScript.Quit 0

' Main does all work; Main and the helper below never raise or show UI.
Sub Main()
    Dim folderPath
    If WScript.Arguments.Count < 1 Then Exit Sub
    folderPath = WScript.Arguments(0)
    If Len(Trim(folderPath)) = 0 Then Exit Sub
    If Len(QUEUE_DIR) = 0 Then Exit Sub

    Dim fso
    Set fso = CreateObject("Scripting.FileSystemObject")
    If Err.Number <> 0 Then Exit Sub
    If fso Is Nothing Then Exit Sub

    EnsureFolder fso, QUEUE_DIR
    If Not fso.FolderExists(QUEUE_DIR) Then Exit Sub

    ' Unique name: dsh-<timer>-<folderHash>-<attempt>.path.
    ' timerText separates clicks, folderHash keeps two DIFFERENT folders clicked
    ' in the same millisecond apart (identical temp names can make the Windows
    ' Script Host abort one of two racing processes), and attempt separates
    ' retries inside this process. A second click on the same folder in the
    ' same millisecond may coalesce into one queue file, which the Host would
    ' have deduplicated anyway.
    Dim timerText, saltText, attempt, baseName, targetFile, tempFile, stream, written
    timerText = Replace(Replace(CStr(Timer), ".", ""), ",", "")
    saltText = FolderSalt(folderPath)
    written = False
    For attempt = 1 To 20
        baseName = "dsh-" & timerText & "-" & saltText & "-" & CStr(attempt)
        targetFile = fso.BuildPath(QUEUE_DIR, baseName & ".path")
        tempFile = fso.BuildPath(QUEUE_DIR, "." & baseName & ".tmp")
        If Not fso.FileExists(targetFile) Then
            Set stream = Nothing
            ' overwrite=False: if this exact temp name is already taken, the call
            ' fails cleanly (error 58) and the loop retries with attempt + 1.
            Set stream = fso.CreateTextFile(tempFile, False, True)
            If Err.Number = 0 Then
                If Not (stream Is Nothing) Then
                    stream.Write folderPath
                    stream.Close
                    If Err.Number = 0 Then
                        fso.MoveFile tempFile, targetFile
                        If Err.Number = 0 Then
                            written = True
                            Exit For
                        End If
                    End If
                    Err.Clear
                    fso.DeleteFile tempFile, True
                    Err.Clear
                End If
            Else
                Err.Clear
            End If
        End If
    Next
    If written = False Then Exit Sub

    ' Optional launch. Never wait, never show a console, never fail loudly.
    If Len(APP_EXE) > 0 Then
        If fso.FileExists(APP_EXE) Then
            Dim shell
            Set shell = CreateObject("WScript.Shell")
            If Err.Number = 0 Then
                If Not (shell Is Nothing) Then
                    shell.Run Chr(34) & APP_EXE & Chr(34), 1, False
                End If
            End If
        End If
    End If
End Sub

' FileSystemObject.CreateFolder is not recursive; walk up until an existing
' ancestor is found and then create the chain from the root down.
Sub EnsureFolder(fsoRef, folderPath)
    If Len(folderPath) = 0 Then Exit Sub
    If fsoRef.FolderExists(folderPath) Then Exit Sub
    Dim parentPath
    parentPath = fsoRef.GetParentFolderName(folderPath)
    If Len(parentPath) > 0 Then EnsureFolder fsoRef, parentPath
    fsoRef.CreateFolder folderPath
End Sub

' Small deterministic hash of the folder path (FNV-ish, mod 2^31-1). Two
' helper processes started in the same millisecond still pick different temp
' names for different folders, so their CreateTextFile calls never race.
Function FolderSalt(text)
    Dim index, hashValue, codePoint, scaled
    hashValue = 0
    For index = 1 To Len(text)
        codePoint = AscW(Mid(text, index, 1))
        If codePoint < 0 Then codePoint = codePoint + 65536
        scaled = hashValue * 31 + codePoint
        ' Keep the value in [0, 2^31-1) without VBScript's Long-only Mod operator.
        hashValue = scaled - Int(scaled / 2147483647) * 2147483647
    Next
    FolderSalt = CStr(CLng(hashValue))
End Function
