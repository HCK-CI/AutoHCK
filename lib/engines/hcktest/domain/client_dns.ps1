if ($env:COMPUTERNAME -ine $clientName) { throw 'Unexpected client hostname' }
$address = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress $controlIP)
if ($address.Count -ne 1) { throw 'Expected exactly one control interface' }
$index = $address[0].InterfaceIndex
$dns = @((Get-DnsClientServerAddress -InterfaceIndex $index -AddressFamily IPv4).ServerAddresses)
if ($dns.Count -ne 1 -or $dns[0] -ne $dcIP) {
    Set-DnsClientServerAddress -InterfaceIndex $index -ServerAddresses $dcIP
    Clear-DnsClientCache
}
@{ configured = $true } | ConvertTo-Json -Compress
