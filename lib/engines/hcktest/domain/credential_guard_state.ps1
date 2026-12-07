if ($env:COMPUTERNAME -ine $clientName) { throw 'Unexpected client hostname' }
$computer = Get-CimInstance Win32_ComputerSystem
$deviceGuard = Get-CimInstance -Namespace 'root\Microsoft\Windows\DeviceGuard' -ClassName Win32_DeviceGuard

function Get-LsaCfgFlags($path) {
    $item = Get-ItemProperty -Path $path -Name 'LsaCfgFlags' -ErrorAction SilentlyContinue
    if ($null -eq $item) { return $null }
    return [int]$item.LsaCfgFlags
}

@{
    name = $computer.Name
    member = [bool]$computer.PartOfDomain
    lsa_cfg = Get-LsaCfgFlags 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
    policy_cfg = Get-LsaCfgFlags 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeviceGuard'
    services_configured = @($deviceGuard.SecurityServicesConfigured | ForEach-Object { [int]$_ })
    services_running = @($deviceGuard.SecurityServicesRunning | ForEach-Object { [int]$_ })
} | ConvertTo-Json -Compress
