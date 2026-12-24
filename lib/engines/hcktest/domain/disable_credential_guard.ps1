if ($env:COMPUTERNAME -ine $clientName) { throw 'Unexpected client hostname' }
if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    throw 'Credential Guard must be configured before domain join'
}

$lsaPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
$policyPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard'
foreach ($path in @($lsaPath, $policyPath)) {
    $current = Get-ItemProperty -Path $path -Name 'LsaCfgFlags' -ErrorAction SilentlyContinue
    if ($null -ne $current -and [int]$current.LsaCfgFlags -ne 0) {
        throw "Credential Guard is already explicitly enabled at $path"
    }
}

if (-not (Test-Path -LiteralPath $policyPath)) {
    New-Item -Path $policyPath | Out-Null
}
foreach ($path in @($lsaPath, $policyPath)) {
    New-ItemProperty -Path $path -Name 'LsaCfgFlags' -Value 0 -PropertyType DWord -Force | Out-Null
}
@{ configured = $true } | ConvertTo-Json -Compress
