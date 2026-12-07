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
