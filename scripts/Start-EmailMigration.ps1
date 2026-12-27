#Requires -Version 7
<#
Start-EmailMigration.ps1 - pulls three outside mailboxes into the GhostNet Microsoft 365 tenant.

  personal-a@yahoo.example  (main personal)      -> JGilles mailbox
  career-b@yahoo.example  (work / resume)      -> "Career" shared mailbox
  bills-c@gmail.example  (bills / business)   -> "Accounts" shared mailbox

Exchange Online IMAP migration copies all existing mail, then keeps re-syncing new mail about every 24 h until the
batch is completed. Nothing is deleted from Yahoo or Gmail.

  -Mode Setup   create mailboxes, endpoints and the three migration batches (asks for each app password)
  -Mode Status  show progress
  -Mode Finish  stop syncing (run after forwarding is turned on at Yahoo/Gmail), then delete the app passwords there

Before Setup: make an APP PASSWORD on each account (a normal password won't work):
  Yahoo: login.yahoo.com -> Account security -> Generate app password  (do this on BOTH Yahoo accounts)
  Gmail: turn on 2-Step Verification, then myaccount.google.com/apppasswords
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param(
    [ValidateSet('Setup','Status','Finish')] [string]$Mode = 'Setup',
    [string]$Admin  = 'admin@contoso.onmicrosoft.com',
    [string]$Main   = 'user@contoso.onmicrosoft.com'
)
$ErrorActionPreference = 'Stop'
if (-not (Get-Module -ListAvailable ExchangeOnlineManagement)) {
    Write-Host 'Installing ExchangeOnlineManagement module...' -ForegroundColor Cyan
    Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
}
Import-Module ExchangeOnlineManagement
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false

$YahooSkip = @('Bulk','Bulk Mail','Trash','Draft','Drafts')
$GmailSkip = @('[Gmail]/All Mail','[Gmail]/Important','[Gmail]/Starred','[Gmail]/Spam','[Gmail]/Trash','[Gmail]/Drafts','[Gmail]/Chats',
               'personal-a@yahoo.example/Bulk','career-b@yahoo.example/Bulk','personal-a@yahoo.example/Trash','career-b@yahoo.example/Trash')
$Sources = @(
    [pscustomobject]@{ Batch='Yahoo-Personal'; From='personal-a@yahoo.example'; To=$Main;                                Server='imap.mail.yahoo.com'; Skip=$YahooSkip },
    [pscustomobject]@{ Batch='Yahoo-Career';   From='career-b@yahoo.example'; To='career@contoso.onmicrosoft.com';   Server='imap.mail.yahoo.com'; Skip=$YahooSkip },
    # Gmail also carries the imported Yahoo mail (label "personal-a@yahoo.example"), so it lands in the main mailbox
    [pscustomobject]@{ Batch='Gmail-Main';     From='bills-c@gmail.example'; To=$Main;                                Server='imap.gmail.com';      Skip=$GmailSkip }
)

if ($Mode -eq 'Setup') {
    # 1. Main mailbox must exist and be licensed
    $mb = Get-EXOMailbox -Identity $Main -ErrorAction SilentlyContinue
    if (-not $mb) { throw "$Main has no mailbox - check JGilles has the Business Premium license (Exchange enabled)." }
    Write-Host "Main mailbox OK: $($mb.PrimarySmtpAddress)" -ForegroundColor Green

    # 2. Shared mailboxes (free, no license) with full access + auto-show in Outlook for JGilles
    foreach ($s in @(@{N='Career';A='career'}, @{N='Accounts';A='accounts'})) {
        $addr = "$($s.A)@contoso.onmicrosoft.com"
        if (-not (Get-EXOMailbox -Identity $addr -ErrorAction SilentlyContinue)) {
            New-Mailbox -Shared -Name $s.N -DisplayName $s.N -Alias $s.A -PrimarySmtpAddress $addr | Out-Null
            Write-Host "Created shared mailbox $addr" -ForegroundColor Green
            Start-Sleep 20
        }
        Add-MailboxPermission -Identity $addr -User $Main -AccessRights FullAccess -AutoMapping $true -ErrorAction SilentlyContinue | Out-Null
        Add-RecipientPermission -Identity $addr -Trustee $Main -AccessRights SendAs -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    }

    # 3. IMAP endpoints
    # (endpoints are created below, only for accounts you give a password for - one connection each, to avoid
    #  Exchange's "last connection attempt happened too recently" throttle)
    function Confirm-Endpoint($srv) {
        $name = "IMAP-$($srv.Split('.')[-2])"
        if (-not (Get-MigrationEndpoint -Identity $name -ErrorAction SilentlyContinue)) {
            New-MigrationEndpoint -IMAP -Name $name -RemoteServer $srv -Port 993 -Security Ssl | Out-Null
            Write-Host "Endpoint $name -> ${srv}:993 created" -ForegroundColor Green
        }
        $name
    }

    # 4. One batch per account. App password is typed by you, held only in memory, never written to disk.
    foreach ($s in $Sources) {
        if (Get-MigrationBatch -Identity $s.Batch -ErrorAction SilentlyContinue) { Write-Host "$($s.Batch) already exists - skipping"; continue }
        $sec = Read-Host -AsSecureString "App password for $($s.From) (press Enter to skip this account)"
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
        if (-not $plain) { Write-Host "Skipped $($s.From)" -ForegroundColor DarkYellow; continue }
        $csv = [Text.Encoding]::UTF8.GetBytes("EmailAddress,UserName,Password`r`n$($s.To),$($s.From),$plain")
        $plain = $null
        try {
            $ep = Confirm-Endpoint $s.Server
            New-MigrationBatch -Name $s.Batch -SourceEndpoint $ep -CSVData $csv `
                -ExcludeFolders $s.Skip -AutoStart -NotificationEmails $Main | Out-Null
            Write-Host "Started $($s.Batch): $($s.From) -> $($s.To)" -ForegroundColor Green
        } catch { Write-Host "FAILED $($s.Batch): $($_.Exception.Message)" -ForegroundColor Red }
        $csv = $null
    }
    Write-Host "`nRunning. Check progress any time with:  -Mode Status" -ForegroundColor Cyan
}

if ($Mode -in 'Setup','Status') {
    Write-Host "`n=== Batches ===" -ForegroundColor Yellow
    Get-MigrationBatch | Format-Table Identity, Status, TotalCount, SyncedCount, FailedCount -AutoSize
    Write-Host "=== Per mailbox ===" -ForegroundColor Yellow
    Get-MigrationUser | Get-MigrationUserStatistics |
        Format-Table Identity, Status, @{n='Batch';e={$_.BatchId}}, SyncedItemCount, SkippedItemCount, @{n='Error';e={$_.ErrorSummary}} -AutoSize -Wrap
}

if ($Mode -eq 'Finish') {
    foreach ($s in $Sources) {
        if (Get-MigrationBatch -Identity $s.Batch -ErrorAction SilentlyContinue) {
            Complete-MigrationBatch -Identity $s.Batch -Confirm:$false
            Write-Host "Completed $($s.Batch)" -ForegroundColor Green
        }
    }
    Write-Host 'Now delete the three app passwords at Yahoo and Gmail - they are no longer needed.' -ForegroundColor Yellow
}
Disconnect-ExchangeOnline -Confirm:$false
