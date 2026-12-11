# Lab 37 solutions

**Spoilers.** Try each ticket first. The point is the investigation, not the answer.

---

## Scenario 1 — Computers can't read the GPO's SYSVOL folder

**Cause:** **Authenticated Users** was removed from the permissions on Corp Server Baseline's SYSVOL folder. APP01 reads SYSVOL as its computer account, which is covered by Authenticated Users. Now it gets Access Denied, Group Policy processing fails, and APP01 keeps the old banner.

**Evidence:**

- `gpupdate /force` on APP01 reports that computer policy couldn't be updated.
- The System log has Group Policy **event 1058** naming the GPO's `gpt.ini` path, with error code **5** (Access is denied).
- In GPMC, selecting the GPO warns: *"The permissions for this GPO in the SYSVOL folder are inconsistent with those in Active Directory."*

**Fix:** Click **OK** on that GPMC warning. It rewrites the SYSVOL permissions from the GPO's AD permissions. Or restore Authenticated Users with Read & Execute on the folder.

**Rule:** A GPO's permissions exist twice, in AD and on the SYSVOL folder, and they must agree. Never edit SYSVOL permissions by hand.

---

## Scenario 2 — gpt.ini is missing

**Cause:** Someone deleted `gpt.ini` from the GPO's SYSVOL folder. Clients read `gpt.ini` first to check the GPO's version. Without it, processing fails.

**Evidence:** Event 1058 on APP01 with error code **2** or **3** (file or path not found), naming the missing `gpt.ini`. In SYSVOL, the GPO's folder has `Machine` and `User` but no `gpt.ini`.

**Fix:** Recreate `gpt.ini` in `C:\Windows\SYSVOL\domain\Policies\{GUID}` with the same version number as the AD half:

```powershell
$id = (Get-GPO 'Corp Server Baseline').Id
$version = (Get-ADObject "CN={$id},CN=Policies,CN=System,DC=corp,DC=example,DC=test" -Properties versionNumber).versionNumber
Set-Content "C:\Windows\SYSVOL\domain\Policies\{$id}\gpt.ini" "[General]`r`nVersion=$version" -Encoding ASCII
```

In a real domain you could also restore the GPO from a backup with `Restore-GPO`.

**Rule:** The AD half and the SYSVOL half each hold a version number. Clients use them to decide whether anything changed, so they must match.
