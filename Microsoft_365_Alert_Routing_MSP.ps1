# Microsoft 365 Alert Routing — MSP Deployment Worksheet

**Owner:** ACME
**Purpose:** Standardized architecture for routing Microsoft 365, Azure, Entra, Intune, Defender, and Purview alert notifications from a client tenant to ACME for monitoring and response.
**Audience:** ACME systems engineers deploying or auditing this configuration.

---

## 1. Architecture Overview

Two groups in the client tenant, one group at ACME, one mail contact, one transport rule. Alerts converge at ACME from two paths:

| Group | Type | Location | Purpose |
|---|---|---|---|
| **MSP Admin Alerts (Role-Based)** | Role-assignable M365 group | Client tenant | Receives alerts routed by Entra role membership |
| **MSP Alerts** | Mail-enabled security group | Client tenant | Receives alerts where the recipient is manually configured per service |
| **[CLIENT] Alerts** | Mail-enabled security group | ACME tenant | Aggregation point — delivers to ACME engineers |
| **ACME Alerts** | Mail contact | Client tenant | Points to [CLIENT] Alerts at ACME; member of MSP Alerts |
| **Redirect MSP Admin Alerts to ACME** | Transport rule | Client tenant | BCCs role-routed alerts to ACME (workaround for role-assignable group external member restriction) |

**Flow:**

```
Microsoft service → MSP Admin Alerts (Role-Based) → [transport rule BCC] ↘
                                                                            [CLIENT] Alerts @ ACME → engineers
Microsoft service → MSP Alerts → [DG expansion to ACME Alerts contact] ↗
```

---

## 2. Variables

Replace throughout deployment. This worksheet uses Contoso Bank as the example.

| Placeholder | Example | Description |
|---|---|---|
| `[CLIENT]` | Contoso Bank | Client display name |
| `[CLIENT_SHORT]` | contosobank | Lowercase, no spaces — used in addresses |
| `[CLIENT_DOMAIN]` | contosobank.com | Client primary email domain |

---

## 3. Prerequisites

Verify before starting. The default accepted domain check is the most commonly missed and the hardest to fix after the fact.

- [ ] Custom domain (`contosobank.com`) added and verified in client tenant
- [ ] Custom domain set as **default accepted domain** in Exchange Online (see check below)
- [ ] Privileged Role Administrator or Global Administrator access to client tenant
- [ ] Exchange Administrator access to ACME tenant
- [ ] PowerShell modules installed:
  - `Microsoft.Graph`
  - `ExchangeOnlineManagement`

**Verify the default accepted domain in the client tenant:**

```powershell
Connect-ExchangeOnline -Organization contosobank.com
Get-AcceptedDomain | Where-Object {$_.Default -eq $true}
```

If `.onmicrosoft.com` is still the default, change it before creating any groups:

```powershell
Set-AcceptedDomain -Identity "contosobank.com" -MakeDefault $true
```

> ⚠ **Critical:** The role-assignable group's primary SMTP is stamped at creation from the default domain. If the default is still `.onmicrosoft.com` when you create the group, the SMTP cannot be changed afterward — you'll have to delete and recreate.

---

## 4. Deployment Order

Order matters. Each step depends on objects created in earlier steps.

### Step 1 — ACME tenant: Create receiving group

| Property | Value |
|---|---|
| Object type | Mail-enabled security group |
| Display name | Contoso Bank Alerts |
| Alias | contosobank-alerts |
| Primary SMTP | contosobank-alerts@acme.com |
| External senders allowed | Yes |

**Description:**
> Receives all Microsoft 365, Azure, Entra, Intune, Defender, and Purview alert notifications for Contoso Bank. Members are ACME engineers assigned to this client. Used as the external recipient on the client's MSP Alerts and MSP Admin Alerts groups.

```powershell
Connect-ExchangeOnline -Organization acme.com

New-DistributionGroup -Name "Contoso Bank Alerts" `
  -DisplayName "Contoso Bank Alerts" `
  -Alias "contosobank-alerts" `
  -PrimarySmtpAddress "contosobank-alerts@acme.com" `
  -Type Security

Set-DistributionGroup -Identity "Contoso Bank Alerts" `
  -RequireSenderAuthenticationEnabled $false `
  -Description "Receives all Microsoft 365, Azure, Entra, Intune, Defender, and Purview alert notifications for Contoso Bank. Members are ACME engineers assigned to this client. Used as the external recipient on the client's MSP Alerts and MSP Admin Alerts groups."

# Add engineer members
Add-DistributionGroupMember -Identity "Contoso Bank Alerts" -Member "engineer1@acme.com"
Add-DistributionGroupMember -Identity "Contoso Bank Alerts" -Member "engineer2@acme.com"
```

---

### Step 2 — Client tenant: Create the mail contact for ACME

| Property | Value |
|---|---|
| Object type | Mail contact |
| Display name | ACME Alerts |
| External email | contosobank-alerts@acme.com |
| Hidden from GAL | Yes |

**Description:**
> External contact representing ACME's alert receiving group. Added as a member of MSP Alerts. Do not modify or remove without coordinating with ACME.

```powershell
Connect-ExchangeOnline -Organization contosobank.com

New-MailContact -Name "ACME Alerts" `
  -DisplayName "ACME Alerts" `
  -ExternalEmailAddress "contosobank-alerts@acme.com"

Set-MailContact -Identity "ACME Alerts" `
  -HiddenFromAddressListsEnabled $true `
  -CustomAttribute1 "ACME-managed external contact for alert routing. Do not modify without coordinating with ACME."
```

---

### Step 3 — Client tenant: Create Group 2 (MSP Alerts, MESG)

Created before Group 1 because it's the simpler object and doesn't have the role-assignable restrictions to trip on.

| Property | Value |
|---|---|
| Object type | Mail-enabled security group |
| Display name | MSP Alerts |
| Alias | msp-alerts |
| Primary SMTP | msp-alerts@contosobank.com |
| Members | ACME Alerts (mail contact) |
| External senders allowed | Yes |

**Description:**
> ACME-managed group that receives Microsoft 365 alert notifications where the recipient is manually configured (Defender, Intune, Entra ID Protection, Purview, Azure Action Groups, Global Administrator alternate email). Forwards to ACME for monitoring and response. Do not modify membership without coordinating with ACME.

```powershell
New-DistributionGroup -Name "MSP Alerts" `
  -DisplayName "MSP Alerts" `
  -Alias "msp-alerts" `
  -PrimarySmtpAddress "msp-alerts@contosobank.com" `
  -Type Security `
  -Members "ACME Alerts"

Set-DistributionGroup -Identity "MSP Alerts" `
  -RequireSenderAuthenticationEnabled $false `
  -Description "ACME-managed group that receives Microsoft 365 alert notifications where the recipient is manually configured (Defender, Intune, Entra ID Protection, Purview, Azure Action Groups, Global Administrator alternate email). Forwards to ACME for monitoring and response. Do not modify membership without coordinating with ACME."
```

---

### Step 4 — Client tenant: Create Group 1 (MSP Admin Alerts, role-assignable M365 group)

Most failure-prone step. Read all warnings before executing.

| Property | Value |
|---|---|
| Object type | Microsoft 365 group |
| `isAssignableToRole` | **true** (must be set at creation, cannot be changed later) |
| Display name | MSP Admin Alerts (Role-Based) |
| Mail nickname | msp-admin-alerts |
| Primary SMTP | msp-admin-alerts@contosobank.com |
| External senders allowed | Yes |
| Members | None (transport rule handles delivery) |

**Description:**
> ACME-managed group that receives Microsoft 365 admin alerts and reports routed by role membership. Holds Security Reader, Service Support Administrator, and Reports Reader. Used for notifications that Microsoft sends based on role rather than a configured recipient — service health, Message Center posts, security portal alerts, and scheduled usage and adoption reports. Membership and role assignments managed by ACME — do not modify.

```powershell
Connect-MgGraph -Scopes "Group.ReadWrite.All","RoleManagement.ReadWrite.Directory"

$params = @{
    displayName = "MSP Admin Alerts (Role-Based)"
    description = "ACME-managed group that receives Microsoft 365 admin alerts and reports routed by role membership. Holds Security Reader, Service Support Administrator, and Reports Reader. Used for notifications that Microsoft sends based on role rather than a configured recipient — service health, Message Center posts, security portal alerts, and scheduled usage and adoption reports. Membership and role assignments managed by ACME — do not modify."
    groupTypes = @("Unified")
    mailEnabled = $true
    mailNickname = "msp-admin-alerts"
    securityEnabled = $true
    isAssignableToRole = $true
}

$group1 = New-MgGroup -BodyParameter $params
Write-Host "Group 1 created with ID: $($group1.Id)"

# Allow external senders (try immediately after creation — may need PRA elevation)
Set-UnifiedGroup -Identity "MSP Admin Alerts (Role-Based)" `
  -RequireSenderAuthenticationEnabled $false
```

> ⚠ **If `Set-UnifiedGroup` fails:** the role-assignable group's Exchange properties are locked. Skip this and rely on the transport rule (Step 6) — Microsoft's alert senders are well-known external domains and will deliver to the group regardless, because transport rules process before sender authentication checks.

> ⚠ **Verify the primary SMTP is correct.** If it came back as `msp-admin-alerts@contosobank.onmicrosoft.com`, the default domain was wrong at creation. Delete and restart from Step 4 after fixing the default domain.

---

### Step 5 — Client tenant: Assign Entra roles to Group 1

Configure via PIM for Groups for auditability. Direct active assignments work but bypass PIM logging.

| Role | Purpose |
|---|---|
| Security Reader | Defender / security portal role-routed notifications, alert visibility |
| Service Support Administrator | Service Health, Message Center, support-adjacent alerts |
| Reports Reader | Authorization for scheduled usage and adoption reports |

```powershell
# Get the group object ID
$group = Get-MgGroup -Filter "displayName eq 'MSP Admin Alerts (Role-Based)'"

# Get role definitions
$securityReader = Get-MgRoleManagementDirectoryRoleDefinition -Filter "displayName eq 'Security Reader'"
$serviceSupportAdmin = Get-MgRoleManagementDirectoryRoleDefinition -Filter "displayName eq 'Service Support Administrator'"
$reportsReader = Get-MgRoleManagementDirectoryRoleDefinition -Filter "displayName eq 'Reports Reader'"

# Active assignments (use PIM for Groups in GUI for eligibility-based instead)
$assignments = @($securityReader, $serviceSupportAdmin, $reportsReader)

foreach ($role in $assignments) {
    New-MgRoleManagementDirectoryRoleAssignment -BodyParameter @{
        PrincipalId = $group.Id
        RoleDefinitionId = $role.Id
        DirectoryScopeId = "/"
    }
}
```

**For PIM for Groups (recommended):**
Entra admin center → Identity governance → Privileged Identity Management → Groups → select MSP Admin Alerts → Assignments → Add for each role.

---

### Step 6 — Client tenant: Create the transport rule

Required workaround because role-assignable groups don't accept mail contacts as members.

| Property | Value |
|---|---|
| Rule name | Redirect MSP Admin Alerts to ACME |
| Condition | Sent to: msp-admin-alerts@contosobank.com |
| Action | BCC to: contosobank-alerts@acme.com |
| Mode | Enforce |

**Comment field:**
> ACME-managed. Forwards admin alerts to ACME. Required — do not modify.

```powershell
New-TransportRule -Name "Redirect MSP Admin Alerts to ACME" `
  -SentTo "msp-admin-alerts@contosobank.com" `
  -BlindCopyTo "contosobank-alerts@acme.com" `
  -Mode Enforce `
  -Comments "ACME-managed. Forwards admin alerts to ACME. Required — do not modify."
```

---

### Step 7 — Client tenant: Configure GA alternate email

For each break-glass GA account and any other Tier 0 admin account:

```powershell
Update-MgUser -UserId "breakglass1@contosobank.com" `
  -OtherMails @("msp-alerts@contosobank.com")

Update-MgUser -UserId "breakglass2@contosobank.com" `
  -OtherMails @("msp-alerts@contosobank.com")
```

GUI path: Entra admin center → Users → [account] → Properties → Contact information → Alternate email.

---

## 5. Per-Portal Alert Recipient Configuration

After the groups exist, walk each portal and configure the recipient. Use `msp-alerts@contosobank.com` (Group 2) for every manually-configured recipient. Group 1 (`msp-admin-alerts@`) is populated automatically via role membership — do not add it manually anywhere.

### 5.1 — Entra ID

| Setting | Portal Location | Recipient |
|---|---|---|
| Break-glass GA alternate email | Entra → Users → [account] → Properties → Contact info → Alternate email | msp-alerts@contosobank.com |
| ID Protection — Users at risk detected | Entra → Protection → Identity Protection → Users at risk detected alerts | msp-alerts@contosobank.com |
| ID Protection — Weekly digest | Entra → Protection → Identity Protection → Weekly digest | msp-alerts@contosobank.com |
| Privileged access alerts (PIM) | Entra → ID Governance → PIM → Azure AD roles → Settings → per-role notification rules | msp-alerts@contosobank.com |

### 5.2 — Microsoft Defender XDR (security.microsoft.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| Alert notification rules | Settings → Microsoft Defender XDR → Email notifications → Alerts → Add notification rule | msp-alerts@contosobank.com |
| Vulnerability notifications | Settings → Endpoints → General → Email notifications → Vulnerabilities | msp-alerts@contosobank.com |
| Defender for Endpoint alerts | Settings → Endpoints → General → Email notifications → Alerts | msp-alerts@contosobank.com |
| Defender for Office 365 alerts | Settings → Email & collaboration → Alert policies → per-policy recipients | msp-alerts@contosobank.com |
| Defender for Cloud Apps | Settings → Cloud Apps → System → Mail settings → per-policy recipients | msp-alerts@contosobank.com |

### 5.3 — Intune (intune.microsoft.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| Compliance notifications | Devices → Compliance → Notifications → Create notification | msp-alerts@contosobank.com |
| Per-policy compliance actions | Devices → Compliance policies → [policy] → Actions for noncompliance | msp-alerts@contosobank.com |
| Endpoint security alerts | Endpoint security → per-policy where applicable | msp-alerts@contosobank.com |
| App protection policy alerts | Apps → Monitor → App protection status (no native email; use Defender XDR) | (via Defender) |

### 5.4 — Azure (portal.azure.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| Service Health alerts | Service Health → Health alerts → Add service health alert → Action Group → Email | msp-alerts@contosobank.com |
| Resource health alerts | Service Health → Resource health alerts → Action Group → Email | msp-alerts@contosobank.com |
| Cost alerts / budget alerts | Cost Management → Budgets → Create budget → Alert recipients | msp-alerts@contosobank.com |
| Monitor / metric alerts | Monitor → Alerts → Action Groups → Email recipients | msp-alerts@contosobank.com |
| Activity log alerts | Monitor → Alerts → Action Groups → Email recipients | msp-alerts@contosobank.com |

### 5.5 — Microsoft 365 Admin Center (admin.microsoft.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| Message Center preferences | Health → Message Center → Preferences | Already covered by Group 1 (Service Support Admin role) — only configure manually if you also want Group 2 to receive |
| Service Health email | Health → Service Health → Preferences | Already covered by Group 1 — manual config optional |
| Billing notifications | Billing → Billing notifications | msp-alerts@contosobank.com |

### 5.6 — Purview (purview.microsoft.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| DLP policy alerts | Data Loss Prevention → Policies → [policy] → Incident reports | msp-alerts@contosobank.com |
| Alert policies (general) | Audit → Alert policies → [policy] → Recipients | msp-alerts@contosobank.com |
| Communication compliance | Communication Compliance → Policies → [policy] → Reviewers/notifications | msp-alerts@contosobank.com |
| Insider risk alerts | Insider Risk Management → Policies → [policy] → Notifications | msp-alerts@contosobank.com |

### 5.7 — Exchange Online (admin.exchange.microsoft.com)

| Setting | Portal Location | Recipient |
|---|---|---|
| Mail flow alerts | Mail flow → Alerts → New alert | msp-alerts@contosobank.com |
| Quarantine policy notifications | Email & collaboration → Quarantine policies → per-policy recipients | msp-alerts@contosobank.com |

---

## 6. Validation

After completing deployment, verify mail flow works end-to-end.

### 6.1 — Object verification

```powershell
# Client tenant
Get-DistributionGroup "MSP Alerts" | Format-List Name,PrimarySmtpAddress,RequireSenderAuthenticationEnabled,Members
Get-UnifiedGroup "MSP Admin Alerts (Role-Based)" | Format-List Name,PrimarySmtpAddress,IsAssignableToRole
Get-MailContact "ACME Alerts" | Format-List Name,ExternalEmailAddress,HiddenFromAddressListsEnabled
Get-TransportRule "Redirect MSP Admin Alerts to ACME" | Format-List Name,State,SentTo,BlindCopyTo

# Confirm roles on Group 1
$group = Get-MgGroup -Filter "displayName eq 'MSP Admin Alerts (Role-Based)'"
Get-MgRoleManagementDirectoryRoleAssignment -Filter "principalId eq '$($group.Id)'" | Format-List
```

### 6.2 — Mail flow test

Send a test message from an external mailbox (personal Outlook, the ACME tenant, anywhere outside `contosobank.com`) to each address:

- `msp-alerts@contosobank.com` → should arrive at `contosobank-alerts@acme.com` via DG expansion to the ACME Alerts contact
- `msp-admin-alerts@contosobank.com` → should arrive at `contosobank-alerts@acme.com` via the transport rule BCC

### 6.3 — Message trace

If a test fails, run a message trace immediately:
EAC → Mail flow → Message trace → search by recipient. The trace shows exactly which policy intercepted the message.

Common failure points:
- External sender authentication still enabled on the group
- Default accepted domain not set (group SMTP is `.onmicrosoft.com`)
- Custom outbound transport rule at the client blocking external delivery
- Mail contact not added as a member of MSP Alerts

---

## 7. Onboarding Checklist (Condensed)

For deploying this to a new client tenant. Print or copy into the client's onboarding ticket.

- [ ] Verify custom domain added and verified
- [ ] Set custom domain as default accepted domain
- [ ] **ACME tenant:** create `[CLIENT] Alerts` mail-enabled security group, add engineer members
- [ ] **Client tenant:** create `ACME Alerts` mail contact (hidden from GAL)
- [ ] **Client tenant:** create `MSP Alerts` mail-enabled security group with `ACME Alerts` as member, external senders allowed
- [ ] **Client tenant:** create `MSP Admin Alerts (Role-Based)` M365 group with `isAssignableToRole=true` (via Graph)
- [ ] Verify primary SMTP on Group 1 is custom domain, not `.onmicrosoft.com`
- [ ] Assign Security Reader, Service Support Administrator, Reports Reader to Group 1 (PIM for Groups preferred)
- [ ] Create transport rule BCCing `msp-admin-alerts@` to ACME
- [ ] Set break-glass GA alternate emails to `msp-alerts@`
- [ ] Walk each portal in Section 5 and configure recipients
- [ ] Mail flow test from external sender to both addresses
- [ ] Document in client runbook and ACME change log

---

## 8. Offboarding Procedure

When a client engagement ends:

1. Remove `ACME Alerts` mail contact from `MSP Alerts` group membership in the client tenant (single point cuts off all manually-configured alerts).
2. Disable or delete the transport rule in the client tenant (cuts off role-routed alerts).
3. Optionally delete `MSP Alerts`, `MSP Admin Alerts (Role-Based)`, and `ACME Alerts` from the client tenant, or leave for the incoming MSP/internal team to claim and rename.
4. ACME tenant: remove the `[CLIENT] Alerts` group or repoint it to an archive mailbox for any in-flight alerts.
5. Reset the alternate email on break-glass accounts to a client-controlled address.

---

## 9. Known Gotchas

Document these in onboarding training to save future engineers the troubleshooting time.

1. **Default accepted domain must be the custom domain before creating Group 1.** Cannot fix after the fact — requires delete and recreate.
2. **`isAssignableToRole` is creation-time only.** Forgetting to set it means deleting and recreating the group.
3. **Role-assignable M365 groups have restricted Exchange property modification.** You may not be able to add aliases, change primary SMTP, or change `RequireSenderAuthenticationEnabled` after creation. Set everything at creation via Graph.
4. **Role-assignable groups don't accept mail contacts as members.** The transport rule is the supported workaround.
5. **PRA or GA required to modify role-assignable groups.** Exchange Admin and Groups Admin silently fail.
6. **Microsoft alert senders are external to the client tenant.** Both groups need `RequireSenderAuthenticationEnabled = $false` to receive them.
7. **Transport rules and DG expansion are not "auto-forwarding."** No need to modify outbound anti-spam policies.
8. **Group 1 SMTP cannot have additional aliases practically added.** Use only the primary SMTP; do not configure any service to send to aliases on this group.

---

## 10. Change Log

| Date | Engineer | Change |
|---|---|---|
| [YYYY-MM-DD] | [name] | Initial deployment for [CLIENT] |
| | | |
