# Wraith Cloud — Consumer Mail → Microsoft 365 Consolidation & Domain Hardening

![PowerShell 7](https://img.shields.io/badge/PowerShell-7-5391FE?logo=powershell&logoColor=white)
![Exchange Online](https://img.shields.io/badge/Exchange%20Online-EXO%20V3-0078D4?logo=microsoftexchange&logoColor=white)
![Microsoft Graph](https://img.shields.io/badge/Microsoft%20Graph-PowerShell-0078D4?logo=microsoft&logoColor=white)
![Defender for Office 365](https://img.shields.io/badge/Defender%20for%20Office%20365-P1-107C10?logo=microsoft&logoColor=white)
![Cloudflare](https://img.shields.io/badge/Cloudflare-DNS%20API-F38020?logo=cloudflare&logoColor=white)

**In one sentence:** I consolidated three consumer mailboxes (2× Yahoo, 1× Gmail) into one Microsoft 365 Business Premium mailbox on a brand-new custom domain, then hardened the domain and tenant (SPF, DKIM, DMARC, DNSSEC, Defender for Office 365). All tenant and DNS work was scripted in PowerShell 7 against Exchange Online, Microsoft Graph and the Cloudflare API.

| | |
|---|---|
| **Tenant** | `GhostNet` lab tenant — Microsoft 365 Business Premium |
| **Domain** | `wraithcloud.net` — Cloudflare Registrar + DNS (DNSSEC on) |
| **Outcome** | One inbox for every account · custom-domain identity · authenticated, signed outbound mail · Defender protection on inbound mail |
| **Time to build** | One evening, including the troubleshooting documented below |

---

## The problem

- Mail was spread across three consumer providers, each used for something different (personal, career/résumé, bills).
- There was no professional address, and no single place to search, sort or automate across them.
- Consumer accounts have no admin-grade controls: no audit log, no phishing policy, no say over who can forward mail where.

## The result

```mermaid
flowchart LR
    YA[Yahoo — personal] -->|Gmail Import<br/>OAuth, history + 30-day sync| G[Gmail]
    YB[Yahoo — career] -->|Gmail Import<br/>OAuth, history + 30-day sync| G
    YA -.->|provider auto-forward<br/>transitional| EOP
    G -->|Exchange Online<br/>IMAP migration batch| MBX
    NEW[Mail to @wraithcloud.net] -->|MX| EOP[Exchange Online Protection<br/>+ Defender for O365]
    EOP --> MBX[(Primary mailbox<br/>you@wraithcloud.net)]
    MBX --- C[(Career@<br/>shared)]
    MBX --- A[(Accounts@<br/>shared)]
```

- **One mailbox.** Each source keeps its own folder and its original `To:` header, so it's always clear which old address something arrived at.
- **Shared mailboxes** (`Career@`, `Accounts@`) need no license and auto-map into Outlook, so mail is split by purpose without a second login.
- **Old addresses stay as aliases**, so nothing bounces during the cutover.

---

## Architecture decisions

| Decision | Why |
|---|---|
| **Gmail as an intermediate hop for Yahoo** | Yahoo refused app passwords on new browser sessions, which blocks a direct IMAP migration. Gmail's import uses Yahoo **OAuth**, so Exchange only needed **one** IMAP credential. |
| **IMAP migration batch, not one-off copy** | The batch re-syncs about every 24 hours until it is finished, so there's no cutover gap. |
| **Shared mailboxes over extra licensed users** | They cost nothing, there's no extra identity to secure, and FullAccess + automapping + Send As covers the use case. |
| **Cloudflare for registrar + DNS** | At-cost renewal, DNSSEC in one click, and a clean REST API for scripting the records. |
| **Least-privilege, short-lived API token** | `Zone.DNS:Edit` on one zone only, with a 7-day expiry. It's checked against `/user/tokens/verify` before use and never written to disk. |
| **Idempotent scripts with `Status` modes** | Safe to rerun after any failure. New-tenant propagation delays made this essential, not optional. |

---

## What's in this repo

```
scripts/
  Start-EmailMigration.ps1     # shared mailboxes, IMAP endpoints + batches  (-Mode Setup | Status | Finish)
  Add-WraithCloudDomain.ps1    # domain add/verify, all mail DNS via Cloudflare API, addresses, DKIM  (-Step Add | Verify | Mail | DKIM | Status)
  Set-GhostNetMailSecurity.ps1 # Defender for O365 + EXO hardening baseline  (-Mode Status | Apply)
  Set-EmailSignature.ps1       # server-side HTML signature (new mail, replies, mobile)
  phase2/
    Export-MailInventory.ps1   # READ-ONLY metadata export of every message (Graph) -> CSV
    Invoke-MailCleanup.ps1     # applies plan.csv: file keepers, move junk to Deleted Items ($batch, -Mode Preview|Apply)
    Restore-MisfiledMail.ps1   # pull specific messages back out of Deleted Items by Message-ID
    Set-MailProtection.ps1     # Tenant Block List + junk list (-Part Admin), auto-sort inbox rules (-Part Rules)
    Block-JobScams.ps1         # mail-flow rule: free-mail + job-scam wording -> quarantine + incident report
    Set-QuarantineAlerts.ps1   # quarantine notification policies + Alerts folder tree + rules
docs/
  RUNBOOK.md                   # order of operations + verification checklist
```

> Addresses in the scripts are placeholders (`*.example`). Admin, mailbox and domain values are parameters.

### 1 · Migration — `Start-EmailMigration.ps1`
- Creates **Career** and **Accounts** shared mailboxes with FullAccess + automapping + Send As.
- Creates one IMAP migration endpoint per provider, **lazily**. That avoids an EXO connection throttle (see Lessons).
- App passwords are read with `Read-Host -AsSecureString`, turned into CSV bytes **in memory**, passed to `New-MigrationBatch -CSVData`, and then nulled.
- Excludes noise folders: Gmail `All Mail`/`Important`/`Starred`/`Spam`/`Trash`, plus the spam and trash folders from the imported accounts.

### 2 · Domain — `Add-WraithCloudDomain.ps1`
| Step | Actions |
|---|---|
| `Add` | `New-MgDomain` → read the verification TXT → create it in Cloudflare |
| `Verify` | `Confirm-MgDomain` |
| `Mail` | MX (taken from `Get-MgDomainServiceConfigurationRecord`), SPF, autodiscover, DMARC, DKIM selector CNAMEs; `Set-Mailbox -WindowsEmailAddress` for each mailbox |
| `DKIM` | `Set-DkimSigningConfig -Enabled $true` |
| `Status` | Live `Resolve-DnsName` against 1.1.1.1, DKIM state, primary addresses |

### 3 · Security baseline — `Set-GhostNetMailSecurity.ps1`
| Area | Configuration |
|---|---|
| Anti-phishing | Impersonation protection for the primary user, mailbox intelligence, first-contact / lookalike-domain / unusual-character tips, phish threshold 2 |
| Forwarded mail | **ARC trusted sealers** for the forwarding providers, so legitimately forwarded mail isn't junked as spoofed |
| Anti-spam | High-confidence spam/phish → quarantine, bulk threshold 6, zero-hour auto purge |
| Safe Links / Safe Attachments | Email + Teams + Office, click-time scanning, no click-through, attachments set to Block |
| Attack surface | SMTP AUTH off org-wide · POP/IMAP off on every mailbox · **outbound auto-forwarding blocked** · External-sender tagging |
| Auditing | Unified audit log on |

### Domain authentication — final state

| Record | Value |
|---|---|
| **MX** | `wraithcloud-net.mail.protection.outlook.com` |
| **SPF** | `v=spf1 include:spf.protection.outlook.com -all` (hard fail) |
| **DKIM** | `selector1` / `selector2` CNAMEs to Microsoft 365, 2048-bit |
| **DMARC** | `v=DMARC1; p=quarantine; adkim=s; aspf=s; rua=mailto:…` (strict alignment) |
| **DNSSEC** | Enabled — DS record published at the registry |
| **Autodiscover** | `autodiscover.outlook.com` |

---

## Lessons learned — real errors, real fixes

| # | Symptom | Root cause | Fix |
|---|---|---|---|
| 1 | Yahoo shows no "App passwords" option | Yahoo only issues app passwords from browsers it already trusts | Brought Yahoo in through Gmail's **OAuth** import instead of direct IMAP |
| 2 | `New-MigrationEndpoint: The last connection attempt happened too recently` | `Test-MigrationServerAvailability` followed immediately by `New-MigrationEndpoint` trips an EXO throttle | Create the endpoint once, lazily, only for sources that actually get a credential |
| 3 | `… isn't currently allowed … run Enable-OrganizationCustomization` on every policy cmdlet | New tenants are **dehydrated** | Run `Enable-OrganizationCustomization`, wait for propagation (hours), rerun the idempotent `-Mode Apply` |
| 4 | `Set-Mailbox: There are multiple primary SMTP addresses` | Adding an uppercase `SMTP:` entry via `-EmailAddresses @{Add=…}` | `Set-Mailbox -WindowsEmailAddress` promotes the new address and keeps the old one as an alias |
| 5 | DKIM: `object 'domain' couldn't be found` after the domain verified | Entra → Exchange replication lag for a new accepted domain | Gate on `Get-AcceptedDomain`, finish the other records, retry DKIM later |
| 6 | Cloudflare `6111 Invalid format for Authorization header` | Empty or whitespace-padded paste into a hidden prompt | Strip whitespace, check length, call `/user/tokens/verify` before use, allow 3 retries |
| 7 | Cloudflare `9007 Content for CNAME record is invalid` | The DKIM selector value was empty because the DKIM config didn't exist yet | Skip the CNAME writes until `Selector1CNAME` is populated |
| 8 | Gmail import error `WRONG_USER` for the second Yahoo account | The browser was still signed in to the first Yahoo account | Ran the second import from an InPrivate window |
| 9 | First test email from the new domain landed in spam | Unsigned mail (DKIM still pending) from a domain only hours old, with a one-word body | DKIM + strict DMARC, real content, recipients mark "Not spam", gradual warm-up |
| 10 | App password visible in a screenshot | Human error during setup | Revoked and reissued it immediately. Secrets only go into hidden prompts, never into chat or screenshots |

---

## How to run it

See **[docs/RUNBOOK.md](docs/RUNBOOK.md)**. The short version:

```powershell
# 1. Mailboxes + migration (one app password per source, typed at a hidden prompt)
.\scripts\Start-EmailMigration.ps1 -Mode Setup
# 2. Domain (needs a Cloudflare token: Edit zone DNS, single zone, short expiry)
.\scripts\Add-WraithCloudDomain.ps1 -Step Add
.\scripts\Add-WraithCloudDomain.ps1 -Step Verify
.\scripts\Add-WraithCloudDomain.ps1 -Step Mail
.\scripts\Add-WraithCloudDomain.ps1 -Step DKIM
# 3. Security baseline
.\scripts\Set-GhostNetMailSecurity.ps1 -Mode Status
.\scripts\Set-GhostNetMailSecurity.ps1 -Mode Apply
```

---

## Phase 2 — mailbox cleanup, scam defense and alerting

After the migration, the mailbox held **8,242 messages (857 MB)** from 2023 onward. Most of it was noise.

| Step | Result |
|---|---|
| **Read-only inventory** (`Export-MailInventory.ps1`, Graph) | Metadata for every message → CSV. Nothing changed. |
| **Analysis** (offline, pandas) | 4,032 unique messages. **4,210 were duplicate copies** from Gmail multi-labels. Sorted into Finance, Career, Receipts, Accounts & Security, Home Lab and Personal, plus Promo, Spam/Scam, Job-alert blasts and Expired codes. |
| **Cleanup** (`Invoke-MailCleanup.ps1`, Graph `$batch` with throttling retry) | **7,713 actions in 6.8 minutes, 0 failures.** Everything removed went to Deleted Items, so it stays recoverable for 30 days. ~740 real emails (~66 MB) were kept and filed. |
| **Safety net** (`Restore-MisfiledMail.ps1`) | A post-run review found 26 bank and card notices sent from marketing-style subdomains. They were restored by Internet Message-ID. |
| **Block lists** (`Set-MailProtection.ps1 -Part Admin`) | **132 throwaway scam domains** on the Tenant Allow/Block List. 67 retail promo senders go to Junk, which purges after 30 days. |
| **Auto-sort** (`Set-MailProtection.ps1 -Part Rules`) | 6 server-side inbox rules: Finance, Career x2, Job Alerts, Home Lab, Receipts. People and security codes stay in the Inbox. |
| **Job-scam defense** (`Block-JobScams.ps1`) | A mail-flow rule: **free-mail sender + scam wording** ("dear applicant", "online interview", "remote assistant", "purchase equipment"…) → **Quarantine**, plus an incident report. Real recruiters use company domains or applicant-tracking systems, so they aren't affected. |
| **Alerting** (`Set-QuarantineAlerts.ps1`) | Quarantine notification policies (full access for spam, request-release-only for phish), and an **Alerts** folder tree (Quarantine / Scam Reports / Security Alerts / System Reports) filled by server-side rules that work on every device. |
| **Deliverability check** | mail-tester.com **9/10 → 10/10** once DKIM was on: SPF, DKIM (2048-bit, aligned) and DMARC all pass. |

### Phase 2 lessons learned

| # | Symptom | Root cause | Fix |
|---|---|---|---|
| 11 | Graph device-code sign-in silently reused the **admin** account | Cached token from an earlier session | `-UseDeviceCode -ContextScope Process` plus a guard that stops unless the right account is signed in |
| 12 | `DeviceCodeCredential authentication failed: Object reference not set…` | Asking for a scope the user can't consent to (`MailboxSettings.ReadWrite`) | Folders and rules were created admin-side instead: `New-MailboxFolder -Parent "user:\"` + `New-InboxRule -Mailbox` |
| 13 | Safe Links / Safe Attachments silently skipped mail to the new domain | The rules were scoped to `RecipientDomainIs <onmicrosoft>`, written before the domain cut-over | Rescoped to `(Get-AcceptedDomain).DomainName` |
| 14 | `Set-ArcConfig: Trusted domain is … invalid` | Passed one comma-joined string instead of an array | `-ArcTrustedSealers @('yahoo.com','google.com')` |
| 15 | Restoring by Message-ID brought back 71 items instead of 26 | Deleted Items also held the duplicate copies of the same message | Dedupe again by Message-ID inside the target folder |
| 16 | "Promo" bucket caught real account notices | Banks send transactional mail from `mail.` / `email.` marketing subdomains | A protected-keyword pass (payment, statement, fraud alert, autopay…) checked *before* any delete category |
| 17 | `A quarantine tag "NotificationEnabledPolicy" is not present` | Newer tenants don't ship that built-in policy | Created a custom `LimitedAccessWithNotification` (`-EndUserQuarantinePermissionsValue 27 -ESNEnabled $true`) |
| 18 | Security alerts went nowhere | Built-in alert policies notify tenant admins, and the admin account has **no mailbox**. `Set-ProtectionAlert` can't edit built-in alerts. | Added the admin's address as an **alias on the daily mailbox**, so admin, alert and billing mail all arrive and get filed |
| 19 | Global quarantine notification frequency can't be set from PowerShell | The global settings object doesn't exist on a new tenant until it's saved once in the portal | One-time save in `security.microsoft.com/quarantinePolicies` → Global settings |

## What's next
- Move DMARC to `p=reject` once the aggregate reports show clean, aligned traffic.
- Add MTA-STS + TLS-RPT.
- Retire the consumer addresses as accounts move to the new domain.

## Related
- [`ghostnet-m365-baseline`](https://github.com/jgilles-azure/ghostnet-m365-baseline) — zero-trust Conditional Access, Intune and Defender baseline for the same tenant.

## Skills demonstrated
Exchange Online PowerShell · Microsoft Graph PowerShell (`$batch`, throttling) · Mail-flow (transport) rules · Quarantine policies · Tenant Allow/Block List · Data analysis (pandas) · Defender for Office 365 · SPF / DKIM / DMARC / ARC · DNSSEC · Cloudflare REST API · IMAP migration · Shared-mailbox design · Least-privilege secrets handling · Idempotent automation · Root-cause troubleshooting

---

© 2026 [Jeff Jean Gilles](https://github.com/jgilles-azure) · [LinkedIn](https://www.linkedin.com/in/jeff-jean-gilles-965297183) · [MIT License](LICENSE): you may reuse this, but keep my copyright notice.

Independent project, not affiliated with or endorsed by Microsoft or any other company named here. Product names belong to their owners.
