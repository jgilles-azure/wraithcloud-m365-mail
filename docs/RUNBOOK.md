# Runbook — consumer mail → Microsoft 365 on a custom domain

Run everything from **PowerShell 7 in a normal (non-admin) window**. Each script is idempotent: rerun it after any failure.

## 0. Prerequisites
| Item | Notes |
|---|---|
| Microsoft 365 tenant | Business Premium (Exchange Online + Defender for Office 365 P1). The primary user must be licensed |
| Admin account | A separate, unlicensed admin with MFA. Don't do daily work as admin |
| Modules | `ExchangeOnlineManagement`, `Microsoft.Graph.Identity.DirectoryManagement` (the scripts install them if missing) |
| Domain | Registered at Cloudflare (Registrar + DNS) |
| Cloudflare API token | Template **Edit zone DNS**, *Specific zone* = your domain, **short expiry**. Copy it into a password manager |
| Source credentials | An app password per IMAP source. For providers that won't issue one, bring them in through Gmail's OAuth import first |

## 1. Migration
```powershell
.\scripts\Start-EmailMigration.ps1 -Mode Setup     # press Enter to skip a source
.\scripts\Start-EmailMigration.ps1 -Mode Status    # repeat until 'Synced'
```
- First validation takes minutes. A large mailbox can take hours to sync.
- If you see `last connection attempt happened too recently`, wait 5 minutes and rerun.

## 2. Domain
```powershell
.\scripts\Add-WraithCloudDomain.ps1 -Step Add      # adds domain + verification TXT
.\scripts\Add-WraithCloudDomain.ps1 -Step Verify   # usually 5–15 min after Add
.\scripts\Add-WraithCloudDomain.ps1 -Step Mail     # MX/SPF/autodiscover/DMARC + addresses; DKIM CNAMEs when available
.\scripts\Add-WraithCloudDomain.ps1 -Step DKIM     # after the DKIM CNAMEs exist (new tenants: hours)
.\scripts\Add-WraithCloudDomain.ps1 -Step Status
```
Don't let the registrar's own "email security" or "email routing" wizards add records. A second SPF record breaks SPF.

## 3. Security baseline
```powershell
.\scripts\Set-GhostNetMailSecurity.ps1 -Mode Status
.\scripts\Set-GhostNetMailSecurity.ps1 -Mode Apply   # first run on a new tenant enables org customization; rerun later
```

## 4. Cutover
1. Turn on forwarding at each source provider to the new mailbox, where the provider supports it.
2. `Start-EmailMigration.ps1 -Mode Finish`.
3. Delete the app passwords at each provider.
4. Move accounts (bank, job sites, etc.) to the new address over the following weeks.

## Verification checklist
- [ ] `Resolve-DnsName yourdomain -Type MX` → `*.mail.protection.outlook.com`
- [ ] Exactly **one** SPF TXT record
- [ ] `Get-DkimSigningConfig yourdomain` → `Enabled: True`
- [ ] Send a test to an external Gmail address → *Show original* → `SPF: PASS`, `DKIM: PASS`, `DMARC: PASS`
- [ ] `Get-EXOCasMailbox | ft PrimarySmtpAddress,PopEnabled,ImapEnabled` → all `False`
- [ ] `Get-HostedOutboundSpamFilterPolicy Default` → `AutoForwardingMode: Off`
- [ ] DNSSEC status at the registrar → *Active*

## Phase 2 — cleanup, scam defense, alerting

```powershell
# Inventory (read-only) -> analyze offline -> build plan.csv (Id, Action, Target)
.\scripts\phase2\Export-MailInventory.ps1
.\scripts\phase2\Invoke-MailCleanup.ps1                 # preview
.\scripts\phase2\Invoke-MailCleanup.ps1 -Mode Apply     # deletes = Deleted Items (30-day recovery)
.\scripts\phase2\Restore-MisfiledMail.ps1               # anything that shouldn't have gone
# Protection (admin)
.\scripts\phase2\Set-MailProtection.ps1 -Part Admin     # tenant block list + junk list
.\scripts\phase2\Set-MailProtection.ps1 -Part Rules     # folders + auto-sort rules
.\scripts\phase2\Block-JobScams.ps1
.\scripts\phase2\Set-QuarantineAlerts.ps1
```

Verify:
- [ ] `Get-InboxRule -Mailbox <user>` lists the `Alerts:` rules (priority 1-4) above the `Auto:` rules
- [ ] `Get-TransportRule 'Block job-offer scams from free email'` is Enabled / Enforce with an incident report
- [ ] `Get-HostedContentFilterPolicy Default` quarantine tags end in `...WithNotification...`
- [ ] Portal: Quarantine policies → Global settings → notification frequency saved
- [ ] An admin-only address has a home (alias or mailbox), so built-in alerts aren't lost
