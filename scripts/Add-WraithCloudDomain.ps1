#Requires -Version 7
<#
Add-GhostTenantDomain.ps1 - puts WraithCloud.net (or -Domain) on the GhostNet Microsoft 365 tenant and makes
JGilles@WraithCloud.net your address. DNS is written straight into Cloudflare through its API.

Run the steps in order (each is safe to rerun):
  -Step Add      add the domain to Microsoft 365 and create the verification TXT record in Cloudflare
  -Step Verify   verify ownership (DNS can take 5-30 min after Add)
  -Step Mail     MX, SPF, autodiscover, DMARC, DKIM CNAMEs in Cloudflare; new addresses on all 3 mailboxes
  -Step DKIM     turn DKIM signing on (run ~15-60 min after Mail)
  -Step Status   show domain, DNS and address state

Cloudflare API token (you create it, script asks for it, never saved):
  dash.cloudflare.com -> My Profile -> API Tokens -> Create Token -> template "Edit zone DNS"
  -> Zone Resources: Include / Specific zone / wraithcloud.net -> Create. Copy it; don't paste it in chat.
#>
param(
    [Parameter(Mandatory)][ValidateSet('Add','Verify','Mail','DKIM','Status')] [string]$Step,
    [string]$Domain = 'wraithcloud.net',
    [string]$Admin  = 'admin@contoso.onmicrosoft.com'
)
$ErrorActionPreference = 'Stop'
$Mailboxes = [ordered]@{ 'user@contoso.onmicrosoft.com' = 'JGilles'; 'career@contoso.onmicrosoft.com' = 'career'; 'accounts@contoso.onmicrosoft.com' = 'accounts' }

foreach ($m in 'Microsoft.Graph.Identity.DirectoryManagement','ExchangeOnlineManagement') {
    if (-not (Get-Module -ListAvailable $m)) { Install-Module $m -Scope CurrentUser -Force -AllowClobber }
}

# ---------- Cloudflare helpers ----------
$script:cf = $null
function Connect-CF {
    if ($script:cf) { return }
    for ($try = 1; $try -le 3; $try++) {
        $tok = Read-Host -AsSecureString 'Cloudflare API token (right-click to paste, then Enter)'
        $plain = ([Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($tok)) -replace '\s','').Trim('"',"'")
        if ($plain.Length -lt 30) { Write-Host "That was $($plain.Length) characters - the token is ~40. Paste again (right-click)." -ForegroundColor Yellow; continue }
        $h = @{ Authorization = "Bearer $plain"; 'Content-Type' = 'application/json' }
        try {
            $v = Invoke-RestMethod 'https://api.cloudflare.com/client/v4/user/tokens/verify' -Headers $h
            if ($v.result.status -eq 'active') { Write-Host "Token OK (active, $($plain.Length) chars)." -ForegroundColor Green; break }
        } catch { Write-Host "Cloudflare rejected that token - paste again." -ForegroundColor Yellow }
        $h = $null
    }
    if (-not $h) { throw 'No valid Cloudflare token - recreate it (Edit zone DNS, wraithcloud.net) and rerun.' }
    $z = Invoke-RestMethod "https://api.cloudflare.com/client/v4/zones?name=$Domain" -Headers $h
    if (-not $z.result) { throw "Cloudflare zone $Domain not found for this token." }
    $script:cf = @{ H = $h; Zone = $z.result[0].id }
    Write-Host "Cloudflare zone $Domain connected." -ForegroundColor Green
}
function Set-CFRecord([string]$Type, [string]$Name, [string]$Content, [int]$Priority = 0, [switch]$ReplaceSameName) {
    Connect-CF
    $fqdn = if ($Name -eq '@') { $Domain } else { "$Name.$Domain" }
    $base = "https://api.cloudflare.com/client/v4/zones/$($cf.Zone)/dns_records"
    $existing = (Invoke-RestMethod "$($base)?type=$Type&name=$fqdn" -Headers $cf.H).result
    if ($existing | Where-Object { $_.content.Trim('"') -eq $Content }) { Write-Host "  = $Type $fqdn already set"; return }
    if ($ReplaceSameName) { foreach ($r in $existing) { Invoke-RestMethod "$base/$($r.id)" -Method Delete -Headers $cf.H | Out-Null } }
    $body = @{ type = $Type; name = $fqdn; content = $Content; ttl = 3600; proxied = $false }
    if ($Type -eq 'MX') { $body.priority = $Priority }
    Invoke-RestMethod $base -Method Post -Headers $cf.H -Body ($body | ConvertTo-Json) | Out-Null
    Write-Host "  + $Type $fqdn -> $Content" -ForegroundColor Green
}

Connect-MgGraph -Scopes 'Domain.ReadWrite.All' -NoWelcome
$d = Get-MgDomain -DomainId $Domain -ErrorAction SilentlyContinue

switch ($Step) {
'Add' {
    if (-not $d) { $d = New-MgDomain -BodyParameter @{ id = $Domain }; Write-Host "Added $Domain to the tenant." -ForegroundColor Green }
    $txt = (Get-MgDomainVerificationDnsRecord -DomainId $Domain | Where-Object RecordType -eq 'Txt').AdditionalProperties.text
    Write-Host "Verification TXT: $txt"
    Set-CFRecord TXT '@' $txt
    Write-Host "`nNext: wait ~10 minutes, then run  -Step Verify" -ForegroundColor Cyan
}
'Verify' {
    if ($d.IsVerified) { Write-Host "$Domain is already verified." -ForegroundColor Green; break }
    try { Confirm-MgDomain -DomainId $Domain | Out-Null; Write-Host "$Domain VERIFIED." -ForegroundColor Green
          Write-Host "Next: run  -Step Mail" -ForegroundColor Cyan }
    catch { Write-Host "Not verified yet - DNS still spreading. Try again in 10-15 minutes. ($($_.Exception.Message))" -ForegroundColor Yellow }
}
'Mail' {
    if (-not $d.IsVerified) { throw "Verify the domain first (-Step Verify)." }
    Update-MgDomain -DomainId $Domain -BodyParameter @{ supportedServices = @('Email','OfficeCommunicationsOnline') } -ErrorAction SilentlyContinue
    $svc = Get-MgDomainServiceConfigurationRecord -DomainId $Domain
    $mx  = ($svc | Where-Object RecordType -eq 'Mx' | Select-Object -First 1).AdditionalProperties.mailExchange
    if (-not $mx) { $mx = ($Domain -replace '\.','-') + '.mail.protection.outlook.com' }
    Write-Host "DNS records in Cloudflare:" -ForegroundColor Yellow
    Set-CFRecord MX    '@'            $mx 0 -ReplaceSameName
    Set-CFRecord TXT   '@'            'v=spf1 include:spf.protection.outlook.com -all'
    Set-CFRecord CNAME 'autodiscover' 'autodiscover.outlook.com' -ReplaceSameName
    Set-CFRecord TXT   '_dmarc'       "v=DMARC1; p=quarantine; adkim=s; aspf=s; rua=mailto:JGilles@$Domain" -ReplaceSameName

    Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false
    if (-not (Get-AcceptedDomain -Identity $Domain -ErrorAction SilentlyContinue)) {
        Disconnect-ExchangeOnline -Confirm:$false
        Write-Host "`nDNS is done. Exchange hasn't picked up $Domain yet (normal for 15-30 min after Verify)." -ForegroundColor Yellow
        Write-Host "Rerun  -Step Mail  in a little while to finish DKIM + addresses (DNS records are skipped if already set)." -ForegroundColor Yellow
        return
    }
    try {
        if (-not (Get-DkimSigningConfig -Identity $Domain -ErrorAction SilentlyContinue)) {
            New-DkimSigningConfig -DomainName $Domain -Enabled $false -ErrorAction Stop | Out-Null
        }
        $dk = Get-DkimSigningConfig -Identity $Domain -ErrorAction Stop
        if ($dk.Selector1CNAME) {
            Set-CFRecord CNAME 'selector1._domainkey' $dk.Selector1CNAME -ReplaceSameName
            Set-CFRecord CNAME 'selector2._domainkey' $dk.Selector2CNAME -ReplaceSameName
        } else { Write-Host '  DKIM keys not generated yet - rerun -Step Mail later.' -ForegroundColor Yellow }
    } catch { Write-Host "  DKIM not available yet ($($_.Exception.Message)) - continuing with addresses." -ForegroundColor Yellow }

    Write-Host "`nAddresses:" -ForegroundColor Yellow
    foreach ($mb in $Mailboxes.Keys) {
        $new = "$($Mailboxes[$mb])@$Domain"
        $cur = Get-EXOMailbox -Identity $mb
        if ($cur.PrimarySmtpAddress -ne $new) {
            Set-Mailbox -Identity $mb -WindowsEmailAddress $new   # new primary; old address is kept as an alias
            Write-Host "  $mb -> primary $new (old address still receives)" -ForegroundColor Green
        } else { Write-Host "  = $new already primary" }
    }
    Disconnect-ExchangeOnline -Confirm:$false
    Write-Host "`nNext: in 15-60 minutes run  -Step DKIM" -ForegroundColor Cyan
}
'DKIM' {
    Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false
    try { Set-DkimSigningConfig -Identity $Domain -Enabled $true; Write-Host "DKIM signing ON for $Domain." -ForegroundColor Green }
    catch { Write-Host "DKIM not ready yet (CNAMEs still spreading) - rerun in 30 minutes. ($($_.Exception.Message))" -ForegroundColor Yellow }
    Disconnect-ExchangeOnline -Confirm:$false
}
'Status' {
    Get-MgDomain -DomainId $Domain | Format-List Id, IsVerified, IsDefault, SupportedServices
    foreach ($q in @(@($Domain,'MX'), @($Domain,'TXT'), @("_dmarc.$Domain",'TXT'), @("autodiscover.$Domain",'CNAME'), @("selector1._domainkey.$Domain",'CNAME'))) {
        $r = Resolve-DnsName -Name $q[0] -Type $q[1] -Server 1.1.1.1 -ErrorAction SilentlyContinue
        "{0,-38} {1,-6} {2}" -f $q[0], $q[1], (($r | ForEach-Object { $_.NameExchange; $_.Strings; $_.NameHost } | Where-Object { $_ }) -join ' | ')
    }
    Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false
    Get-DkimSigningConfig -Identity $Domain -ErrorAction SilentlyContinue | Format-List Domain, Enabled, Status
    $Mailboxes.Keys | ForEach-Object { Get-EXOMailbox $_ } | Format-Table DisplayName, PrimarySmtpAddress -AutoSize
    Disconnect-ExchangeOnline -Confirm:$false
}
}
