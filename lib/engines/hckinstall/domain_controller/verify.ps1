param([string]$Name, [string]$Domain, [string]$IP)

$ErrorActionPreference = 'Stop'
if (Test-Path "$env:ProgramData\HLK-setup-stage.txt") { throw 'DC installation did not finish its last stage' }
$computer = Get-CimInstance Win32_ComputerSystem
if ($computer.Name -ne $Name -or $computer.Domain -ne $Domain -or $computer.DomainRole -ne 5) {
    throw "Expected the first domain controller for $Domain, found $($computer.Name) in $($computer.Domain)"
}

$nic = Get-NetIPAddress -InterfaceAlias MessageDevice -AddressFamily IPv4 -IPAddress $IP
if ($nic.PrefixLength -ne 24 -or $nic.PrefixOrigin -ne 'Manual') { throw "Expected static $IP/24" }
foreach ($service in 'NTDS','DNS','Netlogon','ADWS') {
    if ((Get-Service $service).Status -ne 'Running') { throw "$service is not running" }
}
$null = Get-SmbShare -Name SYSVOL,NETLOGON

$fqdn = "$Name.$Domain"
$addresses = Resolve-DnsName $fqdn -Type A -Server $IP -DnsOnly
if ($IP -notin $addresses.IPAddress) { throw "$fqdn does not resolve to $IP" }
foreach ($locator in "_ldap._tcp.dc._msdcs.$Domain", "_ldap._tcp.gc._msdcs.$Domain") {
    $targets = Resolve-DnsName $locator -Type SRV -Server $IP -DnsOnly |
        Where-Object { $_.Type -eq 'SRV' } | ForEach-Object { $_.NameTarget.TrimEnd('.') }
    if ($fqdn -notin $targets) { throw "Missing DNS locator record $locator for $fqdn" }
}
'DC verified'
