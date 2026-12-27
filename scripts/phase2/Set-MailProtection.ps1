#Requires -Version 7
<#
.SYNOPSIS
  Keeps the JGilles mailbox clean going forward. Lists come from MailInventory\blocklists.json.
    -Part Admin  (sign in as the admin account)
        1. Tenant Block List  : the ~130 scam/spam domains found in your mail -> rejected for the whole tenant
        2. Junk list (JGilles): retail promo senders with nothing worth keeping -> Junk Email (auto-purged after 30 days)
    -Part Rules  (sign in as the admin account)
        3. Folder "Job Alerts" + inbox rules that auto-file new mail:
             Finance & Bills | Career | Job Alerts | Receipts & Orders | Home Lab & Tech
  Safe to rerun: existing entries/rules are skipped or replaced.
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param(
    [Parameter(Mandatory)][ValidateSet('Admin', 'Rules')] [string] $Part,
    [string] $Admin = 'admin@contoso.onmicrosoft.com',
    [string] $User  = 'user@contoso.com',
    [string] $Dir   = "$env:USERPROFILE\Desktop\MailInventory"
)
$ErrorActionPreference = 'Stop'
$L = Get-Content "$Dir\blocklists.json" -Raw | ConvertFrom-Json

if ($Part -eq 'Admin') {
    Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false

    Write-Host "`n1) Tenant Block List - $($L.spam.Count) scam domains" -ForegroundColor Cyan
    $have = @((Get-TenantAllowBlockListItems -ListType Sender -Block -ErrorAction SilentlyContinue).Value)
    $new  = @($L.spam | Where-Object { $_ -notin $have })
    for ($i = 0; $i -lt $new.Count; $i += 20) {
        $chunk = $new[$i..([math]::Min($i + 19, $new.Count - 1))]
        try { New-TenantAllowBlockListItems -ListType Sender -Block -Entries $chunk -NoExpiration -Notes 'Spam/scam seen in JGilles mailbox Dec 2026' | Out-Null
              Write-Host "   + $($chunk.Count) blocked" -ForegroundColor Green }
        catch { Write-Host "   ! $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    Write-Host "   ($($have.Count) were already on the list)"

    Write-Host "`n2) Junk list for $User - $($L.promo.Count) promo senders" -ForegroundColor Cyan
    Set-MailboxJunkEmailConfiguration -Identity $User -Enabled $true -BlockedSendersAndDomains @{ Add = @($L.promo) } -ErrorAction Stop
    $n = (Get-MailboxJunkEmailConfiguration -Identity $User).BlockedSendersAndDomains.Count
    Write-Host "   Junk list now has $n entries. Promo mail lands in Junk Email and is purged after 30 days." -ForegroundColor Green

    Disconnect-ExchangeOnline -Confirm:$false
    Write-Host "`nNext:  .\Set-MailProtection.ps1 -Part Rules   (sign in as the admin account again)" -ForegroundColor Cyan
    return
}

# ---------------- Rules ----------------
# Step B (as admin, Exchange Online): inbox rules on the JGilles mailbox
Write-Host "Sign in as $Admin" -ForegroundColor Cyan
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false
Get-InboxRule -Mailbox $User | Where-Object Name -like 'Auto:*' | Remove-InboxRule -Confirm:$false
$have = (Get-MailboxFolderStatistics -Identity $User -FolderScope All).Name
foreach ($n in 'Finance & Bills', 'Career', 'Job Alerts', 'Receipts & Orders', 'Home Lab & Tech') {
    if ($n -in $have) { continue }
    try { New-MailboxFolder -Parent "$($User):\" -Name $n | Out-Null; Write-Host "  + folder $n" -ForegroundColor Green }
    catch { Write-Host "  ! couldn't create '$n' ($($_.Exception.Message))" -ForegroundColor Yellow }
}
$fin  = 'yourbank.com', 'yourcard.com', 'paypal.com', 'venmo.com', 'irs.gov'   # your banks/cards/billers
$ats  = 'applytojob.com', 'workablemail.com', 'careerplug.com', 'myworkday.com', 'adp.com', 'applicantemails.com', 'greenhouse-mail.io', 'bamboohr.com', 'ashbyhq.com', 'smartrecruiters.com', 'brassring.com', 'brightmove.com', 'icims.com', 'jobvite.com', 'obrajobs.com', 'jobscore.com', 'breezy-mail.com', 'teamtailor-mail.com', 'recruiterflowmail.com', 'apploi.co'
$jobs = @($L.jobs) + 'ziprecruiter.com', 'linkedin.com', 'indeed.com', 'dice.com'
$lab  = 'ui.com', 'squarespace.com', 'cloudflare.com', 'github.com', 'truenas.com', 'proxmox.com'
$rcpt = 'receipt', 'order confirmation', 'your order', 'has shipped', 'out for delivery', 'was delivered', 'purchase confirmation', 'trip with uber', 'booking confirmation'
$p = 0
$defs = @(
    @{ Name = 'Auto: Finance & Bills';            From = $fin;  Folder = 'Finance & Bills' }
    @{ Name = 'Auto: Career (applicant systems)'; From = $ats;  Folder = 'Career' }
    @{ Name = 'Auto: Career (application mail)';  Subj = @('your application', 'thank you for applying', 'thanks for applying'); Folder = 'Career' }
    @{ Name = 'Auto: Job Alerts';                 From = $jobs; Folder = 'Job Alerts' }
    @{ Name = 'Auto: Home Lab & Tech';            From = $lab;  Folder = 'Home Lab & Tech' }
    @{ Name = 'Auto: Receipts & Orders';          Subj = $rcpt; Folder = 'Receipts & Orders' }
)
foreach ($d in $defs) {
    $a = @{ Mailbox = $User; Name = $d.Name; Priority = ++$p; MoveToFolder = "$($User):\$($d.Folder)"; StopProcessingRules = $true; Confirm = $false }
    if ($d.From) { $a.FromAddressContainsWords = $d.From } else { $a.SubjectContainsWords = $d.Subj }
    try { New-InboxRule @a | Out-Null; Write-Host "  rule: $($d.Name) -> $($d.Folder)" -ForegroundColor Green }
    catch { Write-Host "  ! $($d.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
}
Disconnect-ExchangeOnline -Confirm:$false
Write-Host "`nRules are live for new mail. People, security codes and anything unmatched still land in your Inbox." -ForegroundColor Green
