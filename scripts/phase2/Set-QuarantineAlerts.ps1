#Requires -Version 7
<#
.SYNOPSIS
  Makes sure user@contoso.com HEARS about everything that gets quarantined or flagged (sign in as the admin account).
    1. Quarantine notifications (digest) every 4 hours to the recipient - for spam, bulk, phish, spoof, impersonation
    2. The job-scam mail-flow rule emails a short incident report to you every time it catches something
    3. Microsoft's security alert policies notify JGilles (by default they go to the admin, which has no mailbox)
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param([string]$Admin = 'admin@contoso.onmicrosoft.com', [string]$Notify = 'user@contoso.com')
$ErrorActionPreference = 'Continue'
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false

Write-Host "`n1) Quarantine notifications" -ForegroundColor Cyan
Get-QuarantinePolicy -QuarantinePolicyType GlobalQuarantinePolicy | Set-QuarantinePolicy -EndUserSpamNotificationFrequency 04:00:00
# "Limited access + notifications" (preview, block sender, delete, REQUEST release only) for phish - this tenant has no built-in LimitedAccessWithNotification
$lim = 'LimitedAccessWithNotification'
if (-not (Get-QuarantinePolicy -Identity $lim -ErrorAction SilentlyContinue)) {
    New-QuarantinePolicy -Name $lim -EndUserQuarantinePermissionsValue 27 -ESNEnabled $true | Out-Null
    Write-Host "   + quarantine policy $lim" -ForegroundColor Green
}
# full access + notification for spam/bulk/spoof; limited access (request release) + notification for phish
Set-HostedContentFilterPolicy -Identity Default `
    -SpamQuarantineTag DefaultFullAccessWithNotificationPolicy -HighConfidenceSpamQuarantineTag DefaultFullAccessWithNotificationPolicy `
    -BulkQuarantineTag DefaultFullAccessWithNotificationPolicy -PhishQuarantineTag LimitedAccessWithNotification `
    -HighConfidencePhishQuarantineTag LimitedAccessWithNotification
$ap = Get-AntiPhishPolicy | Where-Object IsDefault | Select-Object -First 1
Set-AntiPhishPolicy -Identity $ap.Identity -SpoofQuarantineTag DefaultFullAccessWithNotificationPolicy `
    -TargetedUserQuarantineTag LimitedAccessWithNotification -TargetedDomainQuarantineTag LimitedAccessWithNotification `
    -MailboxIntelligenceQuarantineTag LimitedAccessWithNotification
Get-HostedContentFilterPolicy Default | Format-List SpamQuarantineTag, HighConfidenceSpamQuarantineTag, BulkQuarantineTag, PhishQuarantineTag, HighConfidencePhishQuarantineTag
Get-QuarantinePolicy -QuarantinePolicyType GlobalQuarantinePolicy | Format-List EndUserSpamNotificationFrequency

Write-Host "2) Job-scam rule -> incident report to $Notify" -ForegroundColor Cyan
$rule = 'Block job-offer scams from free email'
if (Get-TransportRule -Identity $rule -ErrorAction SilentlyContinue) {
    Set-TransportRule -Identity $rule -GenerateIncidentReport $Notify -IncidentReportContent Sender, Recipients, Subject, RuleDetections
    Get-TransportRule -Identity $rule | Format-List Name, State, GenerateIncidentReport, IncidentReportContent
} else { Write-Host "   Rule not found - run Block-JobScams.ps1 first, then rerun this." -ForegroundColor Yellow }

Write-Host "`n2b) Alerts folder + server-side rules (same on phone, Outlook, web)" -ForegroundColor Cyan
$root = "$($Notify):\Alerts"
$subs = 'Quarantine', 'Scam Reports', 'Security Alerts', 'System Reports'
$have = (Get-MailboxFolderStatistics -Identity $Notify -FolderScope All).FolderPath
if ('/Alerts' -notin $have) { New-MailboxFolder -Parent "$($Notify):\" -Name 'Alerts' | Out-Null; Write-Host '   + folder Alerts' -ForegroundColor Green }
foreach ($s in $subs) {
    if ("/Alerts/$s" -notin $have) { New-MailboxFolder -Parent $root -Name $s | Out-Null; Write-Host "   + folder Alerts\$s" -ForegroundColor Green }
}
Get-InboxRule -Mailbox $Notify | Where-Object Name -like 'Alerts:*' | Remove-InboxRule -Confirm:$false
$alertRules = @(
    @{ Name = 'Alerts: Quarantine digests';  From = @('quarantine@messaging.microsoft.com');              Folder = 'Quarantine' }
    @{ Name = 'Alerts: Scam rule reports';   Subj = @('Incident Report');                                  Folder = 'Scam Reports' }
    @{ Name = 'Alerts: Security alerts';     From = @('MSSecurity-noreply@microsoft.com', 'o365mc@microsoft.com', 'securityalerts@microsoft.com'); Folder = 'Security Alerts' }
    @{ Name = 'Alerts: Migration & system';  Subj = @('Migration batch', 'status report');                Folder = 'System Reports' }
)
$p = 0
foreach ($r in $alertRules) {
    # priority 1..4 = these run BEFORE the "Auto:" sorting rules, and stop further rules
    $a = @{ Mailbox = $Notify; Name = $r.Name; Priority = ++$p; MoveToFolder = "$root\$($r.Folder)"; StopProcessingRules = $true; Confirm = $false }
    if ($r.From) { $a.FromAddressContainsWords = $r.From } else { $a.SubjectContainsWords = $r.Subj }
    try { New-InboxRule @a | Out-Null; Write-Host "   rule: $($r.Name) -> Alerts\$($r.Folder)" -ForegroundColor Green }
    catch { Write-Host "   ! $($r.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
}
Disconnect-ExchangeOnline -Confirm:$false

Write-Host "3) Security alert policies -> $Notify (Security & Compliance - same admin sign-in)" -ForegroundColor Cyan
Connect-IPPSSession -UserPrincipalName $Admin -ShowBanner:$false
$n = 0
foreach ($a in Get-ProtectionAlert | Where-Object { -not $_.Disabled -and $_.Severity -in 'High', 'Medium', 'Low' -and $_.Category -in 'ThreatManagement', 'Others', 'AccessGovernance', 'MailFlow' }) {
    try { Set-ProtectionAlert -Identity $a.Name -NotifyUser @($Notify) -NotificationEnabled $true -ErrorAction Stop | Out-Null; $n++ }
    catch { Write-Host "   - skipped '$($a.Name)': $($_.Exception.Message)" -ForegroundColor DarkGray }
}
Write-Host "   $n alert policies now email $Notify" -ForegroundColor Green
Get-ProtectionAlert | Where-Object { $_.NotifyUser -contains $Notify } | Sort-Object Severity | Format-Table Name, Severity -AutoSize
Disconnect-ExchangeOnline -Confirm:$false
Write-Host "Done. Quarantine digests every 4h, scam-rule reports per catch, and security alerts all go to $Notify." -ForegroundColor Green
