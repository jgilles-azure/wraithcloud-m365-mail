#Requires -Version 7
<#
.SYNOPSIS
  READ-ONLY inventory of the JGilles mailbox (plus the Career/Accounts shared mailboxes) for cleanup planning.
  Writes Desktop\MailInventory\inventory.csv and folders.csv. It changes NOTHING in the mailbox.

  Sign in as YOUR mailbox account (the user), not the admin account.
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param(
    [string]   $User   = 'user@contoso.com',
    [string[]] $Shared = @('career@wraithcloud.net', 'accounts@wraithcloud.net'),
    [string]   $Out    = "$env:USERPROFILE\Desktop\MailInventory"
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $Out -Force | Out-Null

Import-Module Microsoft.Graph.Authentication
Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
Write-Host "Sign in as JGilles: open the link below in the browser where you're signed in to Outlook (or use an InPrivate window)." -ForegroundColor Cyan
Connect-MgGraph -Scopes 'Mail.Read', 'Mail.Read.Shared' -UseDeviceCode -ContextScope Process -NoWelcome
$acct = (Get-MgContext).Account
Write-Host "Signed in as $acct" -ForegroundColor Cyan
if ($acct -notlike 'user@*') {
    Write-Host 'That is not your mailbox account. Run the script again and pick JGilles in the sign-in window.' -ForegroundColor Yellow
    Disconnect-MgGraph | Out-Null; return
}

$G = 'https://graph.microsoft.com/v1.0'
function Get-All([string]$Uri) {
    while ($Uri) {
        $r = Invoke-MgGraphRequest -Method GET -Uri $Uri -OutputType PSObject
        $r.value
        $Uri = $r.'@odata.nextLink'
    }
}

function Get-FolderTree([string]$Mbx) {
    $q = [System.Collections.Generic.Queue[object]]::new()
    foreach ($f in Get-All "$G/users/$Mbx/mailFolders?`$top=100") { $q.Enqueue(@($f, $f.displayName)) }
    while ($q.Count) {
        $f, $path = $q.Dequeue()
        [pscustomobject]@{ Mailbox = $Mbx; Path = $path; Total = $f.totalItemCount; Unread = $f.unreadItemCount; Id = $f.id }
        if ($f.childFolderCount -gt 0) {
            foreach ($c in Get-All "$G/users/$Mbx/mailFolders/$($f.id)/childFolders?`$top=100") { $q.Enqueue(@($c, "$path/$($c.displayName)")) }
        }
    }
}

$sel = 'id,subject,from,toRecipients,receivedDateTime,isRead,hasAttachments,internetMessageId,importance,flag,bodyPreview,inferenceClassification'
$exp = [uri]::EscapeDataString("singleValueExtendedProperties(`$filter=id eq 'Integer 0x0E08')")   # message size

$folders = [System.Collections.Generic.List[object]]::new()
$rows    = [System.Collections.Generic.List[object]]::new()

foreach ($mbx in @($User) + $Shared) {
    try { $tree = @(Get-FolderTree $mbx) }
    catch { Write-Host "  Can't open $mbx ($($_.Exception.Message)) - skipping." -ForegroundColor Yellow; continue }
    Write-Host "`n$mbx - $($tree.Count) folders" -ForegroundColor Cyan
    foreach ($fd in $tree) {
        $folders.Add($fd)
        if ($fd.Total -eq 0) { continue }
        Write-Host ("  {0,-60} {1,6}" -f $fd.Path, $fd.Total)
        $uri = "$G/users/$mbx/mailFolders/$($fd.Id)/messages?`$top=250&`$select=$sel&`$expand=$exp"
        foreach ($m in Get-All $uri) {
            $from = if ($m.from) { $m.from.emailAddress } else { $null }
            $size = ($m.singleValueExtendedProperties | Select-Object -First 1).value
            $prev = ($m.bodyPreview -replace '\s+', ' ').Trim()
            if ($prev.Length -gt 160) { $prev = $prev.Substring(0, 160) }
            $rows.Add([pscustomobject]@{
                Mailbox  = $mbx
                Folder   = $fd.Path
                Received = $m.receivedDateTime
                FromAddr = $from.address
                FromName = $from.name
                To       = ($m.toRecipients.emailAddress.address -join ';')
                Subject  = $m.subject
                IsRead   = $m.isRead
                Attach   = $m.hasAttachments
                Flagged  = $m.flag.flagStatus
                Focus    = $m.inferenceClassification
                SizeKB   = if ($size) { [math]::Round([double]$size / 1KB, 1) } else { $null }
                Preview  = $prev
                MsgId    = $m.internetMessageId
                Id       = $m.id
            })
        }
    }
}

$folders | Select-Object Mailbox, Path, Total, Unread | Export-Csv "$Out\folders.csv" -NoTypeInformation -Encoding utf8
$rows    | Export-Csv "$Out\inventory.csv" -NoTypeInformation -Encoding utf8
Disconnect-MgGraph | Out-Null

Write-Host "`nDone. $($rows.Count) messages in $($folders.Count) folders, $([math]::Round(($rows | Measure-Object SizeKB -Sum).Sum / 1KB, 1)) MB." -ForegroundColor Green
Write-Host "Files: $Out\inventory.csv and folders.csv (nothing in the mailbox was changed)." -ForegroundColor Green
