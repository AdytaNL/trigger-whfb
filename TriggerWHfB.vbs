Set objFso = CreateObject("Scripting.FileSystemObject")
strScript = objFso.BuildPath(objFso.GetParentFolderName(WScript.ScriptFullName), "TriggerWHfB.ps1")
Set objShell = CreateObject("WScript.Shell")
objShell.Run "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File """ & strScript & """", 0, False
