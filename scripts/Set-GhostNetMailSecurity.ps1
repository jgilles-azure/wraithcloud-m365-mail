#Requires -Version 7
<#
Set-GhostNetMailSecurity.ps1 - Exchange Online / Defender for Office 365 baseline for the GhostNet tenant.
Idempotent. -Mode Status (default) only reads; -Mode Apply makes the changes.

Applies:
  1. Anti-phishing (Defender): spoof + mailbox intelligence, impersonation protection for your own mailbox,
     first-contact and unusual-character tips, phish threshold 2 (Standard)
  2. Anti-spam: high-confidence spam/phish -> quarantine, spam/bulk -> Junk folder, bulk threshold 6
  3. Anti-malware: common-attachment file filter on, zero-hour purge on
  4. Safe Links + Safe Attachments (Defender for Office 365) for all mailboxes
  5. External sender tag in Outlook ("External" banner)
  6. Legacy SMTP AUTH off org-wide; POP/IMAP off on your mailboxes (nothing here needs them)
  7. Outbound auto-forwarding to outside addresses blocked (stops a hacked mailbox leaking mail)
  8. Unified audit log + mailbox auditing on
DKIM/DMARC are added later with the custom domain.
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param([ValidateSet('Status','Apply')] [string]$Mode = 'Status',
      [string]$Admin = 'admin@contoso.onmicrosoft.com',
      [string]$Me    = 'user@contoso.onmicrosoft.com')
$ErrorActionPreference = 'Continue'
Import-Module ExchangeOnlineManagement
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false
$apply = $Mode -eq 'Apply'
$dom = (Get-AcceptedDomain | Where-Object Default).DomainName
function Step($n) { Write-Host "`n== $n" -ForegroundColor Yellow }

# New tenants are "dehydrated" - policy edits are blocked until customization is enabled (one-time, can take a while)
if ((Get-OrganizationConfig).IsDehydrated) {
    if ($apply) {
        Write-Host 'Enabling organization customization (one-time)...' -ForegroundColor Cyan
        try { Enable-OrganizationCustomization -ErrorAction Stop } catch { Write-Host $_.Exception.Message -ForegroundColor DarkYellow }
        Write-Host 'Done. Microsoft can take 15-60 minutes to finish this. If step 1 fails with the same error, rerun -Mode Apply later.' -ForegroundColor Yellow
    } else { Write-Host 'Tenant is dehydrated - Apply will run Enable-OrganizationCustomization first.' -ForegroundColor DarkYellow }
}

Step '1. Anti-phishing'
$ap = Get-AntiPhishPolicy | Where-Object IsDefault
if ($apply) {
    $meUser = Get-EXOMailbox $Me
    Set-AntiPhishPolicy -Identity $ap.Identity -Enabled $true -EnableSpoofIntelligence $true `
        -EnableMailboxIntelligence $true -EnableMailboxIntelligenceProtection $true -MailboxIntelligenceProtectionAction MoveToJmf `
        -EnableTargetedUserProtection $true -TargetedUsersToProtect "$($meUser.DisplayName);$Me" -TargetedUserProtectionAction Quarantine `
        -EnableOrganizationDomainsProtection $true -TargetedDomainProtectionAction Quarantine `
        -EnableFirstContactSafetyTips $true -EnableSimilarUsersSafetyTips $true -EnableSimilarDomainsSafetyTips $true `
        -EnableUnusualCharactersSafetyTips $true -EnableUnauthenticatedSender $true -EnableViaTag $true `
        -PhishThresholdLevel 2 -AuthenticationFailAction MoveToJmf
    # Trust ARC seals from Yahoo/Google so mail FORWARDED from Yahoo/Gmail isn't junked as spoofed
    Set-ArcConfig -Identity Default -ArcTrustedSealers @('yahoo.com', 'google.com')
}
Get-ArcConfig | Format-List ArcTrustedSealers
Get-AntiPhishPolicy $ap.Identity | Format-List EnableSpoofIntelligence, EnableMailboxIntelligenceProtection, EnableTargetedUserProtection, EnableFirstContactSafetyTips, PhishThresholdLevel

Step '2. Anti-spam'
if ($apply) {
    Set-HostedContentFilterPolicy -Identity Default -BulkThreshold 5 -SpamAction MoveToJmf -BulkSpamAction MoveToJmf `
        -HighConfidenceSpamAction Quarantine -PhishSpamAction Quarantine -HighConfidencePhishAction Quarantine `
        -SpamZapEnabled $true -PhishZapEnabled $true -QuarantineRetentionPeriod 30 -InlineSafetyTipsEnabled $true
}
Get-HostedContentFilterPolicy Default | Format-List BulkThreshold, SpamAction, HighConfidenceSpamAction, PhishSpamAction, HighConfidencePhishAction, PhishZapEnabled

Step '3. Anti-malware'
if ($apply) { Set-MalwareFilterPolicy -Identity Default -EnableFileFilter $true -ZapEnabled $true }
Get-MalwareFilterPolicy Default | Format-List EnableFileFilter, ZapEnabled

Step '4. Safe Links + Safe Attachments'
if ($apply) {
    if (-not (Get-SafeLinksPolicy 'GhostNet Safe Links' -ErrorAction SilentlyContinue)) {
        New-SafeLinksPolicy -Name 'GhostNet Safe Links' -EnableSafeLinksForEmail $true -EnableSafeLinksForTeams $true `
            -EnableSafeLinksForOffice $true -ScanUrls $true -DeliverMessageAfterScan $true -EnableForInternalSenders $true `
            -TrackClicks $true -AllowClickThrough $false | Out-Null
        New-SafeLinksRule -Name 'GhostNet Safe Links' -SafeLinksPolicy 'GhostNet Safe Links' -RecipientDomainIs $dom -Priority 0 | Out-Null
    }
    if (-not (Get-SafeAttachmentPolicy 'GhostNet Safe Attachments' -ErrorAction SilentlyContinue)) {
        New-SafeAttachmentPolicy -Name 'GhostNet Safe Attachments' -Enable $true -Action Block -QuarantineTag AdminOnlyAccessPolicy | Out-Null
        New-SafeAttachmentRule -Name 'GhostNet Safe Attachments' -SafeAttachmentPolicy 'GhostNet Safe Attachments' -RecipientDomainIs $dom -Priority 0 | Out-Null
    }
    # cover EVERY accepted domain (the mailbox's primary address is on wraithcloud.net now)
    $all = @((Get-AcceptedDomain).DomainName)
    Set-SafeLinksRule      -Identity 'GhostNet Safe Links'       -RecipientDomainIs $all
    Set-SafeAttachmentRule -Identity 'GhostNet Safe Attachments' -RecipientDomainIs $all
    Set-AtpPolicyForO365 -EnableATPForSPOTeamsODB $true -EnableSafeDocs $true -AllowSafeDocsOpen $false
}
Get-SafeLinksRule  -ErrorAction SilentlyContinue | Format-Table Name, State, RecipientDomainIs -AutoSize
Get-SafeAttachmentRule -ErrorAction SilentlyContinue | Format-Table Name, State, RecipientDomainIs -AutoSize

Step '5. External sender tag'
if ($apply) { Set-ExternalInOutlook -Enabled $true }
Get-ExternalInOutlook | Format-List Enabled

Step '6. Legacy protocols'
if ($apply) {
    Set-TransportConfig -SmtpClientAuthenticationDisabled $true
    Get-EXOMailbox -ResultSize Unlimited | ForEach-Object { Set-CASMailbox $_.Identity -PopEnabled $false -ImapEnabled $false }
    Set-CASMailboxPlan -Identity (Get-CASMailboxPlan | Select-Object -First 1).Identity -PopEnabled $false -ImapEnabled $false -ErrorAction SilentlyContinue
}
Get-TransportConfig | Format-List SmtpClientAuthenticationDisabled
Get-EXOCasMailbox -ResultSize Unlimited | Format-Table PrimarySmtpAddress, PopEnabled, ImapEnabled -AutoSize

Step '7. Outbound auto-forwarding'
if ($apply) { Set-HostedOutboundSpamFilterPolicy -Identity Default -AutoForwardingMode Off }
Get-HostedOutboundSpamFilterPolicy Default | Format-List AutoForwardingMode

Step '8. Auditing'
if ($apply) {
    Set-AdminAuditLogConfig -UnifiedAuditLogIngestionEnabled $true
    Set-OrganizationConfig -AuditDisabled $false
}
Get-AdminAuditLogConfig | Format-List UnifiedAuditLogIngestionEnabled

Write-Host "`nMode: $Mode $(if (-not $apply) {'(nothing changed - run with -Mode Apply)'})" -ForegroundColor Cyan
Disconnect-ExchangeOnline -Confirm:$false
