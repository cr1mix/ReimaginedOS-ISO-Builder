param([Parameter(Mandatory)][ValidateSet('Create', 'Open', 'Disable')][string]$Action)
$ErrorActionPreference = 'Stop'
$drive = "$env:SystemDrive\"
try {
    switch ($Action) {
        'Create' {
            Enable-ComputerRestore -Drive $drive
            & vssadmin.exe Resize ShadowStorage /For=$env:SystemDrive /On=$env:SystemDrive /MaxSize=5% | Out-Null
            Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name SystemRestorePointCreationFrequency -Value 0 -Type DWord
            Checkpoint-Computer -Description "ReimaginedOS ToolBox $(Get-Date -Format 'yyyy-MM-dd HH:mm')" -RestorePointType MODIFY_SETTINGS
            $last = Get-ComputerRestorePoint | Sort-Object SequenceNumber | Select-Object -Last 1
            Write-Output "restore point created: $($last.Description)"
        }
        'Open' { Start-Process "$env:windir\System32\rstrui.exe"; Write-Output 'System Restore opened' }
        'Disable' {
            Disable-ComputerRestore -Drive $drive
            & vssadmin.exe Delete Shadows /For=$env:SystemDrive /Quiet | Out-Null
            Write-Output 'System Restore turned off, restore points deleted'
        }
    }
} catch { Write-Output "Restore Point $Action FAILED: $($_.Exception.Message)"; exit 1 }
exit 0
