$ErrorActionPreference = 'Stop'
$directoryKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Classes\Directory\shell', $true)
if ($null -ne $directoryKey) {
    try {
        if ($directoryKey.GetValue('') -eq 'OpenCommander') {
            $backup = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\OpenCommander')
            try {
                $savedName = 'PreviousDirectoryVerb'
                if ($null -ne $backup -and $backup.GetValueNames() -contains $savedName) {
                    $raw = [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
                    $directoryKey.SetValue('', $backup.GetValue($savedName, $null, $raw), $backup.GetValueKind($savedName))
                } else {
                    $directoryKey.DeleteValue('', $false)
                }
            } finally {
                if ($null -ne $backup) { $backup.Dispose() }
            }
        }
    } finally {
        $directoryKey.Dispose()
    }
}
foreach ($kind in @('Directory', 'Drive')) {
    $key = "HKCU:\Software\Classes\$kind\shell\OpenCommander"
    if (Test-Path -LiteralPath "$key\command") { Remove-Item -LiteralPath "$key\command" }
    if (Test-Path -LiteralPath $key) { Remove-Item -LiteralPath $key }
}
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'OpenCommander.lnk'
if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut }
Write-Output 'Shell integration removed. Application files, settings, credentials and recovery data retained.'
