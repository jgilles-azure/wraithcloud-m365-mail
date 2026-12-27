#Requires -Version 7
<#
.SYNOPSIS
  Stops fake job-interview / "remote assistant" scams (sign in as the admin account).
    1. Blocks the exact scam senders already seen in the mailbox (Tenant Block List)
    2. Mail-flow rule: mail FROM a free email service (gmail, outlook, yahoo, ...) that uses
       classic job-scam wording  ->  QUARANTINE (held for admin review, never reaches the inbox)
  Real recruiters use company domains or applicant systems (Workday, Greenhouse, ...), so they aren't affected.
  Review anything caught at https://security.microsoft.com/quarantine
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param([string]$Admin = 'admin@contoso.onmicrosoft.com')
$ErrorActionPreference = 'Stop'
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false

Write-Host "`n1) Known scam senders -> Tenant Block List" -ForegroundColor Cyan
$senders = 'scammer1@gmail.example', 'scammer2@outlook.example'   # replace with the senders you actually saw
$have = @((Get-TenantAllowBlockListItems -ListType Sender -Block).Value)
$new = @($senders | Where-Object { $_ -notin $have })
if ($new) { New-TenantAllowBlockListItems -ListType Sender -Block -Entries $new -NoExpiration -Notes 'Fake job-interview scam' | Out-Null }
Write-Host "   blocked: $($new.Count) new, $($senders.Count - $new.Count) already listed" -ForegroundColor Green

Write-Host "`n2) Mail-flow rule: job-scam wording from free email -> quarantine" -ForegroundColor Cyan
$name = 'Block job-offer scams from free email'
$free = 'gmail.com', 'googlemail.com', 'outlook.com', 'hotmail.com', 'live.com', 'msn.com', 'yahoo.com', 'ymail.com',
        'aol.com', 'icloud.com', 'protonmail.com', 'proton.me', 'zohomail.com', 'gmx.com', 'mail.com', 'yandex.com'
$words = 'dear applicant', 'online interview', 'interview invitation', 'interview schedule', 'virtual interview',
         'next step invitation', 'remote assistant', 'with reference to your application', 'interview via telegram',
         'interview on telegram', 'teams interview session', 'whatsapp interview', 'data entry position', 'personal assistant position',
         'we are pleased to invite you to an online interview', 'purchase equipment', 'check for your equipment'
$rule = @{ SenderDomainIs = $free; SubjectOrBodyContainsWords = $words; Quarantine = $true
           SetAuditSeverity = 'Medium'; Priority = 0; Mode = 'Enforce'
           Comments = 'Fake recruiter/interview scams seen in the wild. Real recruiters use company domains or ATS systems.' }
if (Get-TransportRule -Identity $name -ErrorAction SilentlyContinue) { Set-TransportRule -Identity $name @rule; Write-Host '   updated' -ForegroundColor Green }
else { New-TransportRule -Name $name @rule | Out-Null; Write-Host '   created' -ForegroundColor Green }
Get-TransportRule -Identity $name | Format-List Name, State, Mode, Priority

Disconnect-ExchangeOnline -Confirm:$false
Write-Host 'Done. Caught messages wait in quarantine (security.microsoft.com/quarantine) - nothing reaches the inbox.' -ForegroundColor Green
