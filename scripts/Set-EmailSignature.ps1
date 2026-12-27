#Requires -Version 7
# Set-EmailSignature.ps1 - sets the Outlook signature for user@contoso.com (new + reply/forward).
# If Outlook "roaming signatures" ignore it, the script prints the manual steps.

# Copyright (c) 2026 Jeff Jean Gilles. MIT License. https://github.com/jgilles-azure/wraithcloud-m365-mail

param([string]$Admin = 'admin@contoso.onmicrosoft.com', [string]$Mailbox = 'user@contoso.com')
Import-Module ExchangeOnlineManagement
Connect-ExchangeOnline -UserPrincipalName $Admin -ShowBanner:$false

$html = @'
<div style="font-family:Segoe UI,Arial,sans-serif;font-size:10pt;color:#1f2937;line-height:1.4">
  <div style="font-size:11pt;font-weight:600;color:#111827">Your Name</div>
  <div style="color:#4b5563">Cloud &amp; Systems Engineer &nbsp;|&nbsp; Wraith Cloud</div>
  <div style="margin-top:4px">
    <a href="mailto:user@contoso.com" style="color:#2563eb;text-decoration:none">user@contoso.com</a>
    &nbsp;|&nbsp; 555-0100
  </div>
  <div style="margin-top:2px">
    <a href="https://github.com/jgilles-azure" style="color:#2563eb;text-decoration:none">github.com/jgilles-azure</a>
  </div>
  <div style="margin-top:6px;font-size:8pt;color:#9ca3af">Microsoft 365 &middot; Azure &middot; Entra ID &middot; Network Security</div>
</div>
'@
$text = "Your Name`nCloud & Systems Engineer | Wraith Cloud`nuser@contoso.com | 555-0100`ngithub.com/jgilles-azure"

# Roaming signatures make Outlook ignore server-side signatures; postpone them so this one applies.
try { Set-OrganizationConfig -PostponeRoamingSignaturesUntilLater $true -ErrorAction Stop; Write-Host 'Roaming signatures postponed (server signature will apply).' -ForegroundColor Green }
catch { Write-Host "Couldn't change roaming signatures yet ($($_.Exception.Message)). If the signature doesn't show, add it by hand (steps below)." -ForegroundColor Yellow }

Set-MailboxMessageConfiguration -Identity $Mailbox -SignatureHtml $html -SignatureText $text `
    -AutoAddSignature $true -AutoAddSignatureOnReply $true -UseDefaultSignatureOnMobile $true
Write-Host "Signature set on $Mailbox (new mail + replies + mobile)." -ForegroundColor Green
Get-MailboxMessageConfiguration -Identity $Mailbox | Format-List AutoAddSignature, AutoAddSignatureOnReply
Disconnect-ExchangeOnline -Confirm:$false

Write-Host @'

If it doesn't appear in Outlook within ~30 min:
  outlook.office.com -> Settings (gear) -> Account -> Signatures -> + New signature
  Name it "Wraith Cloud", paste the text above, set it as default for New messages AND Replies/forwards -> Save.
'@
