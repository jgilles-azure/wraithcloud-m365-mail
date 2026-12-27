#Requires -Version 7
<#
.SYNOPSIS
  Applies the cleanup plan (Desktop\MailInventory\plan.csv) to the JGilles mailbox.
    -Mode Preview  (default) : shows what would happen, changes nothing
    -Mode Apply              : creates the folders, files the keepers, moves the rest to Deleted Items

  SAFETY: nothing is permanently deleted. "Delete" = move to Deleted Items, recoverable for 30 days
  (Outlook > Deleted Items, or "Recover items deleted from this folder" after that).
  Every action is logged to Desktop\MailInventory\cleanup-log.csv.
#>

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param(
    [ValidateSet('Preview', 'Apply')] [string] $Mode = 'Preview',
    [string] $User = 'user@contoso.com',
    [string] $Dir  = "$env:USERPROFILE\Desktop\MailInventory"
)
$ErrorActionPreference = 'Stop'
$plan = Import-Csv "$Dir\plan.csv"
Write-Host "Plan: $($plan.Count) actions" -ForegroundColor Cyan
$plan | Group-Object Action, Target | Sort-Object Count -Descending |
    Format-Table @{n = 'Count'; e = { $_.Count } }, @{n = 'Action'; e = { $_.Name } } -AutoSize

if ($Mode -eq 'Preview') {
    Write-Host 'Preview only - nothing changed. Run with  -Mode Apply  to do it.' -ForegroundColor Yellow
    return
}

Import-Module Microsoft.Graph.Authentication
Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
Write-Host "Sign in as JGilles (open the link, enter the code):" -ForegroundColor Cyan
Connect-MgGraph -Scopes 'Mail.ReadWrite' -UseDeviceCode -ContextScope Process -NoWelcome
$acct = (Get-MgContext).Account
if ($acct -notlike 'user@*') { Write-Host "Signed in as $acct - needs JGilles. Stopping." -ForegroundColor Red; Disconnect-MgGraph | Out-Null; return }
Write-Host "Signed in as $acct" -ForegroundColor Green

$G = 'https://graph.microsoft.com/v1.0'
# --- folders: find or create each target at the top level ---
$ids = @{ 'Archive' = (Invoke-MgGraphRequest GET "$G/users/$User/mailFolders/archive").id }
$top = (Invoke-MgGraphRequest GET "$G/users/$User/mailFolders?`$top=200").value
foreach ($name in ($plan | Where-Object Action -eq 'Move' | Select-Object -Expand Target -Unique)) {
    if ($ids[$name]) { continue }
    $f = $top | Where-Object displayName -eq $name | Select-Object -First 1
    if (-not $f) {
        $f = Invoke-MgGraphRequest POST "$G/users/$User/mailFolders" -Body (@{ displayName = $name } | ConvertTo-Json)
        Write-Host "  + folder $name" -ForegroundColor Green
    }
    $ids[$name] = $f.id
}
$ids['__trash'] = 'deleteditems'

# --- move in JSON batches of 20, retrying throttled requests ---
$log = [System.Collections.Generic.List[object]]::new()
$queue = [System.Collections.Generic.Queue[object]]::new()
$plan | ForEach-Object { $queue.Enqueue($_) }
$done = 0; $failed = 0; $total = $plan.Count; $sw = [Diagnostics.Stopwatch]::StartNew()

while ($queue.Count) {
    $chunk = @(); while ($queue.Count -and $chunk.Count -lt 20) { $chunk += $queue.Dequeue() }
    $reqs = for ($i = 0; $i -lt $chunk.Count; $i++) {
        $dest = if ($chunk[$i].Action -eq 'Delete') { 'deleteditems' } else { $ids[$chunk[$i].Target] }
        @{ id = "$i"; method = 'POST'; url = "/users/$User/messages/$($chunk[$i].Id)/move"
           headers = @{ 'Content-Type' = 'application/json' }; body = @{ destinationId = $dest } }
    }
    $resp = Invoke-MgGraphRequest POST "$G/`$batch" -Body (@{ requests = @($reqs) } | ConvertTo-Json -Depth 6)
    $wait = 0
    foreach ($r in $resp.responses) {
        $item = $chunk[[int]$r.id]
        if ($r.status -in 200, 201) { $done++; $log.Add([pscustomobject]@{ Result = 'OK'; Action = $item.Action; Target = $item.Target; Subject = $item.Subject; From = $item.FromAddr }) }
        elseif ($r.status -in 429, 503, 504) { $queue.Enqueue($item); $wait = [math]::Max($wait, [int]($r.headers.'Retry-After' ?? 5)) }
        else { $failed++; $log.Add([pscustomobject]@{ Result = "Fail $($r.status)"; Action = $item.Action; Target = $item.Target; Subject = $item.Subject; From = $item.FromAddr }) }
    }
    if ($wait) { Start-Sleep -Seconds $wait }
    $pct = [math]::Round(100 * ($done + $failed) / $total)
    Write-Progress -Activity 'Cleaning mailbox' -Status "$done done, $failed failed, $($queue.Count) left" -PercentComplete $pct
}
Write-Progress -Activity 'Cleaning mailbox' -Completed
$log | Export-Csv "$Dir\cleanup-log.csv" -Encoding utf8
Disconnect-MgGraph | Out-Null

Write-Host "`nDone in $([math]::Round($sw.Elapsed.TotalMinutes,1)) min: $done OK, $failed failed (404 = already moved/deleted, harmless)." -ForegroundColor Green
Write-Host "Log: $Dir\cleanup-log.csv. Everything removed is in Deleted Items for 30 days." -ForegroundColor Green
