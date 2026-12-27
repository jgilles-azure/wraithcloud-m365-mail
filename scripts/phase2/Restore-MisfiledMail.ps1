#Requires -Version 7
<# Moves the account notices listed in MailInventory\restore.csv back out of Deleted Items into "Finance & Bills".
   Finds each message by its Internet Message-ID. Run AFTER Invoke-MailCleanup has finished. #>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param([string]$User = 'user@contoso.com', [string]$Dir = "$env:USERPROFILE\Desktop\MailInventory")
$ErrorActionPreference = 'Stop'
$list = Import-Csv "$Dir\restore.csv"
Import-Module Microsoft.Graph.Authentication
Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
Write-Host 'Sign in as JGilles (user@contoso.onmicrosoft.com):' -ForegroundColor Cyan
Connect-MgGraph -Scopes 'Mail.ReadWrite' -UseDeviceCode -ContextScope Process -NoWelcome
if ((Get-MgContext).Account -notlike 'user@*') { Write-Host 'Needs JGilles - stopping.' -ForegroundColor Red; return }
$G = 'https://graph.microsoft.com/v1.0'
$fin = (Invoke-MgGraphRequest GET "$G/users/$User/mailFolders?`$filter=displayName eq 'Finance %26 Bills'").value[0].id
if (-not $fin) { Write-Host "Finance & Bills folder not found - run the cleanup first." -ForegroundColor Red; return }
$ok = 0
foreach ($m in $list) {
    $id = $m.MsgId.Replace("'", "''")
    $hit = (Invoke-MgGraphRequest GET ("$G/users/$User/mailFolders/deleteditems/messages?`$select=id&`$filter=" + [uri]::EscapeDataString("internetMessageId eq '$id'"))).value
    foreach ($h in $hit) { Invoke-MgGraphRequest POST "$G/users/$User/messages/$($h.id)/move" -Body (@{ destinationId = $fin } | ConvertTo-Json) | Out-Null; $ok++ }
    Write-Host ("  {0} {1}" -f ($(if ($hit) { '+' } else { '?' })), $m.Subject)
}
Disconnect-MgGraph | Out-Null
Write-Host "`nRestored $ok message(s) to Finance & Bills." -ForegroundColor Green
