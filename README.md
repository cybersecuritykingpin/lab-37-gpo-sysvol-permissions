# Lab 37 — Troubleshoot a GPO's SYSVOL files

A GPO looks perfect in Group Policy Management, and a server still won't apply the latest change. The problem is in the half of the GPO most admins never look at: its files in SYSVOL.

You deploy a small Active Directory environment in your own Azure subscription: a domain controller, **DC01**, and a member server, **APP01**. A script breaks something in one of 2 ways. Each break comes with a ticket. You investigate with the same tools admins use at work, fix the cause, and run a verifier that reports `PASS` or `FAIL`.

## What you'll learn

Every GPO is stored in two places, and clients need both:

| Half | Where | Contains |
|---|---|---|
| Group Policy Container (GPC) | Active Directory: `CN={GUID},CN=Policies,CN=System,DC=...` | Name, links, status, permissions, version number |
| Group Policy Template (GPT) | SYSVOL: `\\corp.example.test\SYSVOL\corp.example.test\Policies\{GUID}` | The settings files, and `gpt.ini` with its own version number |

A client reads the GPC from AD, then opens `gpt.ini` and the settings files from SYSVOL. If it can't read them, Group Policy processing fails, the System log records **event 1058**, and the computer keeps its old settings.

You'll learn to read Group Policy errors, map a GPO's GUID to its SYSVOL folder, and repair permissions and `gpt.ini`.

Microsoft's references: [Event 1058 troubleshooting](https://learn.microsoft.com/troubleshoot/windows-server/group-policy/applying-group-policy-troubleshooting-guidance) · [SYSVOL permissions inconsistent with AD](https://learn.microsoft.com/troubleshoot/windows-server/group-policy/permissions-this-gpo-inconsistent).

## The environment

```text
corp.example.test
└── Corp
    └── Servers         ← APP01. "Corp Server Baseline" is linked here.
```

**Corp Server Baseline** sets the "Corp Server Notice" logon banner. In each scenario, the security team has just changed the banner text to *"Authorized administrators only. Sessions are recorded and reviewed weekly."* When everything works, APP01 shows the new text.

## 1. Deploy the lab

You need:

- An Azure subscription where you can create a resource group, two Windows VMs, networking, and VM Run Commands
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.7 or later and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- A Remote Desktop client
- Your current public IPv4 address (search "what is my IP")

Run these commands locally from the repository root:

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with `/32` on the end, for example `203.0.113.42/32`. Review the plan and approve it.

Terraform creates both VMs, promotes DC01 to a new forest, joins APP01 to the domain, and builds the GPO. Each VM restarts once on its own. **The whole apply takes about 30–45 minutes.** Azure charges apply while the lab exists.

When it finishes, get your connection details:

```sh
terraform output -raw dc_rdp_address
terraform output -raw app01_rdp_address
terraform output -raw domain_admin_password
```

Run the password command in a private terminal. Terraform state holds the generated passwords, so keep state, plans, and passwords private until teardown is complete.

## 2. Connect

Use Remote Desktop to connect to both servers as `CORP\Administrator` with the domain admin password:

- **DC01** is where you run the lab script and make most changes.
- **APP01** is the server where users hit the problem.

The banner text on APP01 shows whether the latest version of the GPO applied. Sign out and reconnect to see it.

## 3. Work a ticket

On DC01, open **Windows PowerShell as Administrator** and start a scenario:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
```

The script breaks the environment and prints the ticket. Then:

1. Reproduce the symptom.
2. Collect evidence (see the tools below).
3. Find the cause and fix it.
4. Check your fix:

   ```powershell
   C:\Lab\Invoke-Lab.ps1 -Action Verify
   ```

Verify checks the GPO's SYSVOL permissions and `gpt.ini` version against AD, then refreshes policy on APP01 and checks for the new banner text. Group Policy Management can repair some problems with one click, so also write down the cause in your own words. A fix that works only by breaking something else fails.

Work through scenarios 1 to 2. Each `Break` starts from a clean, healthy state.

| Scenario | Ticket |
|---|---|
| 1 | A banner change never reaches APP01, and gpupdate reports an error |
| 2 | Group Policy fails on APP01 after a SYSVOL "cleanup" |

Stuck? The answers and explanations are in [SOLUTIONS.md](SOLUTIONS.md). Try each ticket on your own first.

### Tools to use

On **APP01**:

| Where | What to look for |
|---|---|
| `gpupdate /force` | The error message it prints |
| Event Viewer › Windows Logs › **System**, source **GroupPolicy** | Event 1058 and its error code: **5** means access denied, **2** or **3** mean a missing file or path |
| `dir \\corp.example.test\SYSVOL\corp.example.test\Policies\{GUID}` | Whether APP01 can see the GPO's files |

On **DC01**:

- In **Group Policy Management**, select the GPO. Its **Details** tab shows the **Unique ID** (the GUID) and the AD and SYSVOL version numbers. Watch for warnings when you select the GPO.
- The SYSVOL folder is `C:\Windows\SYSVOL\domain\Policies\{GUID}`. Check it with `icacls` or the folder's **Security** tab.
- The AD half's version is the `versionNumber` attribute: `Get-ADObject 'CN={GUID},CN=Policies,CN=System,DC=corp,DC=example,DC=test' -Properties versionNumber`.

### Start over

If you get lost or break something else, restore the healthy state:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Reset
```

## 4. Tear down

From your local repository, record the resource group name, then destroy everything. Enter the same values you used to deploy.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should print `false`. After teardown, delete local state backups, saved plans, and any copies of the passwords.

## Troubleshooting the lab itself

- **Apply fails at a Run Command step** (`initialize-forest`, `join-domain`, or `initialize-lab`). Read that step's output in the Azure portal: open the VM, then **Operations → Run command**. From the command line: `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab37-dc --name initialize-lab --expand instanceView`. Steps on APP01 use `--vm-name lab37-app01`. Run `terraform apply` again to retry; finished steps are skipped.
- **RDP times out.** Make sure both VMs are running and that your public IP still matches the `/32` you entered. If it changed, run `terraform apply` with the new address.
- **You can't log on to APP01 with a domain account.** Log on as `.\labbootstrap` with `terraform output -raw bootstrap_password`, then check that APP01 can reach DC01.
- **Verify says it can't reach APP01.** Wait for APP01 to finish any restart and try again.
- **Terraform reports a VM size restriction.** Pick a size or region your subscription allows: `-var 'vm_size=YOUR_SIZE'`, `-var 'member_vm_size=YOUR_SIZE'`, or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

## Safety notes

- Inbound RDP is allowed only from the single IP address you enter. Everything else from the internet is denied. No scenario changes the network rules or Remote Desktop.
- Each VM reaches the internet outbound through its own public IP (for Windows Update and activation). Nothing from the internet can start a connection to the VMs except RDP from your IP.
- All names, accounts, passwords, and the `corp.example.test` domain are fictional. Test account passwords the lab prints are for this lab only.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
