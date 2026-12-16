$ErrorActionPreference = 'Stop'

function Clear-SetupLogon {
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty $winlogon -Name AutoAdminLogon -Value '0'
    $properties = (Get-Item $winlogon).Property
    foreach ($name in 'DefaultPassword','AutoLogonCount') {
        if ($name -in $properties) { Remove-ItemProperty $winlogon -Name $name }
    }
    $run = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    if ('install' -in (Get-Item $run).Property) { Remove-ItemProperty $run -Name install }
    $cachedAnswer = "$env:windir\Panther\unattend.xml"
    if (Test-Path $cachedAnswer) { Remove-Item $cachedAnswer -Force }
}

$phase = 'setup'
try {
    Start-Transcript -Path "$env:windir\Temp\AutoHCK-DC-install.log" -Append
    . "$PSScriptRoot\auxiliary.ps1"
    if ($env:COMPUTERNAME -ne $DCNAME) { throw "Expected computer name $DCNAME" }

    switch ([string](Get-CurrentStage)) {
        'One' {
            $phase = 'network'
            $adapters = @(Get-NetAdapter | Where-Object { $_.MacAddress -like '*-CC-CC' })
            if ($adapters.Count -ne 1) { throw 'Expected one QEMU control adapter' }
            $adapter = $adapters[0]
            $address = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $DCIP -ErrorAction SilentlyContinue
            if (-not $address) { New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $DCIP -PrefixLength 24 }
            Set-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -ServerAddresses $DCIP
            if ($adapter.Name -ne 'MessageDevice') { Rename-NetAdapter -InputObject $adapter -NewName 'MessageDevice' }
            Enable-PSRemoting -Force -SkipNetworkProfileCheck

            $phase = 'roles'
            $roles = Install-WindowsFeature -Name AD-Domain-Services,DNS -IncludeManagementTools
            if (-not $roles.Success) { throw "Role installation failed: $($roles.ExitCode)" }
            Set-NewStage 'Promote'
            Safe-Restart
            return
        }
        'Promote' {
            $phase = 'promotion'
            $bytes = New-Object byte[] 32
            $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
            try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
            $dsrm = ConvertTo-SecureString ('Aa1!' + [Convert]::ToBase64String($bytes)) -AsPlainText -Force

            Set-NewStage 'Promoting'
            $promotion = Install-ADDSForest -DomainName $DCDOMAIN -DomainNetbiosName $DCDOMAIN.Split('.')[0].ToUpperInvariant() `
                -InstallDNS -SafeModeAdministratorPassword $dsrm -NoRebootOnCompletion -Force
            if ($promotion.Status -ne 'Success') { throw "Forest promotion failed: $($promotion.Message)" }
        }
        'Promoting' {
            # A reboot interrupted the previous invocation. Only finish a confirmed promotion.
            $phase = 'promotion'
            $computer = Get-CimInstance Win32_ComputerSystem
            if ($computer.DomainRole -ne 5 -or $computer.Domain -ne $DCDOMAIN) {
                throw 'Forest promotion was interrupted and the expected DC could not be confirmed'
            }
        }
        default { throw "Unexpected DC install stage: $_" }
    }

    $phase = 'cleanup'
    Clear-SetupLogon
    Remove-Stage
    $phase = 'shutdown'
    Safe-Shutdown
} catch {
    Write-Warning "DC provisioning failed during ${phase}: $_"
    try { Clear-SetupLogon } catch { Write-Warning "Could not clear setup logon: $_" }
    throw
}
