# trigger-whfb

> Part of **[Autopilot V2: from box to desk](https://github.com/AdytaNL/autopilot-v2)**, a chain of five small parts that takes a new Windows laptop from the box to the desk.

**Start Windows Hello for Business at a fixed moment: after the restart that ends the Autopilot
overlay, full screen, and once the user has a Primary Refresh Token (PRT), or after at most 60
seconds without one.**

Left to itself, Windows asks for a Windows Hello PIN right after a sign-in, even when the laptop is
still in the middle of its setup. I switch that off for the device with an Intune policy and ask the
question myself. TriggerWHfB waits until the overlay has finished and the laptop has restarted, then
waits for one more thing: the user's sign-in token. Only then does it open the Windows Hello setup,
full screen. Until Windows Hello is set up for that user, it comes back at every sign-in.

TriggerWHfB is a separate component of [AutopilotOverlay](https://github.com/AdytaNL/autopilot-overlay):
a full-screen status screen that runs during the first sign-in after Windows Autopilot device
preparation and ends with one restart. The two do not talk to each other. TriggerWHfB only reads
the overlay's state file (`state.json`).

## The full chain

This repository is one part of a zero-touch setup for Windows Autopilot device preparation. Each part
works on its own. Used together, this is what runs in each phase:

| Phase | What runs | How it reaches the device | What it calls |
|---|---|---|---|
| **1. OOBE** (device preparation, before the desktop) | `Register-CorporateIdentifier.ps1` ([autopilot-corporate-identifier-registration](https://github.com/AdytaNL/autopilot-corporate-identifier-registration)) | Platform script, **selected** in the device preparation policy | Azure Function: adds the device as a corporate identifier |
| | `Set-ComputerName.ps1` ([intune-naming-authority](https://github.com/AdytaNL/intune-naming-authority)) | Platform script, **selected** | Azure Function: claims a unique computer name. The new name takes effect at the restart in phase 3 |
| | `Invoke-SetStaging.ps1` ([intune-staging-category](https://github.com/AdytaNL/intune-staging-category)) | Platform script, **selected** | Automation runbook webhook, `Set`: the device gets the category `Staging` |
| | AutopilotOverlay ([autopilot-overlay](https://github.com/AdytaNL/autopilot-overlay)) and the apps that must be there before the first sign-in, for example Microsoft 365 Apps | Win32 apps, **selected** | |
| **2. First sign-in** | AutopilotOverlay: a full-screen status screen that waits until every check in `overlay.ini` is green | Already installed in phase 1 | |
| | The apps the overlay waits for, for example a browser and TriggerWHfB ([trigger-whfb](https://github.com/AdytaNL/trigger-whfb)) | Assigned to the device group, **not selected**, and **without** the `Staging` filter | |
| **3. All checks green** | AutopilotOverlay | | Runbook webhook `Clear` (`[StagingWebhook]`): the category `Staging` is removed. Then one restart |
| | Apps that can wait | Assigned with the `Staging` filter in Exclude mode | Arrive at the next check-in after `Clear` |
| **4. After the restart** | TriggerWHfB starts the Windows Hello for Business setup as soon as the user has a PRT. The overlay has removed itself | | |

Only the apps and scripts that are selected in the device preparation policy run during OOBE. Other
apps and scripts assigned to the device group install after the deployment
([Microsoft Learn](https://learn.microsoft.com/autopilot/device-preparation/overview#enrollment-time-grouping)).
An app the overlay waits for must not get the `Staging` filter: it would only arrive after `Clear`,
and `Clear` is only sent once that app is there.

Set the parts up in this order: registration, naming authority, staging category, TriggerWHfB, and
the overlay last, because its `overlay.ini` needs the `Staging` webhook URL and the marker of
TriggerWHfB.

Step by step for the whole chain, including the groups, the assignments and the device preparation
policy: [FULL-CHAIN-SETUP.md](https://github.com/AdytaNL/autopilot-overlay/blob/main/docs/FULL-CHAIN-SETUP.md).

## How it works

```
Intune Win32 app (SYSTEM)
  Install-TriggerWHfB.ps1
    copies TriggerWHfB.ps1 + TriggerWHfB.vbs to C:\ProgramData\TriggerWHfB
      (inheritance off; SYSTEM and Administrators full control, Users read and execute)
    creates HKLM\...\Active Setup\Installed Components\{TriggerWHfB}
      (StubPath: wscript TriggerWHfB.vbs, Version derived from the script version, e.g. 1,1)
    sets the marker HKLM\SOFTWARE\TriggerWHfB  Version = "1.1", Installed = 1
        |
        v
Every sign-in where Active Setup runs the entry (user context)
  TriggerWHfB.vbs starts the TriggerWHfB.ps1 next to it with a hidden window
        |
        v
TriggerWHfB.ps1
  1. dsregcmd /status shows NgcSet : YES?                  -> done (HKCU key stays)
  2. overlay not finished (no completedUtc / recoveredUtc
     in state.json, no completed.flag)?                    -> remove own HKCU key (*), stop
  3. no handler for ms-cxh-full on this Windows build?     -> log it, remove own HKCU key (*), stop
  4. wait for AzureAdPrt : YES (checks every 10 s, waits at most 60 s; then continues anyway)
  5. remove own HKCU key (*), so the next sign-in checks NgcSet again
  6. Start-Process 'ms-cxh-full://nthaad'                  -> Windows Hello setup, full screen

  (*) first waits until the HKCU key exists (at most 60 s), then removes it
```

**The HKCU key.** Active Setup compares the entry in HKLM with the same entry under
`HKCU\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}`. By removing its HKCU key,
the script makes sure it runs again at the next sign-in. It keeps the key only when Windows Hello is
already set up (step 1), so from then on it no longer starts for that user. A new version of the app
raises the Active Setup `Version`, so it runs once more for every user.

Explorer writes that HKCU key only after `TriggerWHfB.vbs` has finished. The launcher does not wait
for the script, so the script can reach the point where it removes the key before the key exists.
If it removed nothing then, Explorer would write the key afterwards and the script would not run
again for that user. So the script first waits until the key exists, checking every second for at
most 60 seconds (`$ActiveSetupWaitSeconds` at the top of the script), and then removes it. If the
key does not appear in that time, the script logs it and leaves it.

The script removes the key before it starts the Windows Hello setup, because `Start-Process` can
return only when the setup is closed. A sign-out or restart while the setup is open therefore does
not stop it from running again at the next sign-in. The log has a line just before the setup starts
(`Starting Windows Hello provisioning`) and one when `Start-Process` returns.

**The first sign-in.** If TriggerWHfB is already installed when the user first signs in, Active
Setup runs it during that sign-in. The overlay is still running, so the script steps aside: it logs
`Overlay not finished yet (NotFinished)`, removes its HKCU key so it gets another turn, and stops.
The Windows Hello setup starts at the next sign-in after the overlay's restart.

![The Windows screen "Use Windows Hello with your account"](docs/images/hello-use-windows-hello.png)

*The first sign-in after the restart: the Windows Hello setup opens full screen.*

**Waiting for the PRT.** This is the heart of the component. At sign-in, Windows fetches a Primary
Refresh Token from Entra ID: the proof that this user is signed in on this device. Think of a new
colleague collecting their pass from reception on day one. Without the pass, nothing can be
registered in their name, and that is what the Windows Hello setup does: it registers a new key for
the user in Entra ID. Started before the token is there, the setup can fail.

So the script starts the Windows Hello setup only after the user has a Primary Refresh Token, or
after the maximum wait. It reads `dsregcmd /status`, which in user context reports
`AzureAdPrt : YES` when a PRT is present for the signed-in user, and `NgcSet : YES` when a Windows
Hello key is set for that user
([Microsoft Learn: dsregcmd](https://learn.microsoft.com/entra/identity/devices/troubleshoot-device-dsregcmd)).
It checks every 10 seconds; after 60 seconds it checks one last time and then starts the setup
anyway. `$PrtMaxWait` and `$PrtInterval` at the top of the script set these values.

![The Windows screen "Set up a PIN" with empty fields](docs/images/hello-set-up-pin.png)

*With the PRT in place, the user goes straight on to set the PIN.*

**Finished by the watchdog.** When the overlay's watchdog finished the deployment instead of the
overlay itself (`recoveredUtc` in `state.json`), the script does the same as after a normal finish.

**In my test setup.** The log is `TriggerWHfB.log`; the times below are in UTC, and the second pair
of brackets holds the signed-in user:

```
2026-12-13 16:22:14 [INFO] [PersonaFiction] Overlay not finished yet (NotFinished) - removing HKCU key, trying again later
2026-12-13 16:22:14 [INFO] [PersonaFiction] HKCU Active Setup entry removed (waited 0 seconds for it) - the next sign-in runs this script again
2026-12-13 17:17:54 [INFO] [PersonaFiction] Flow: NormalCompletion
2026-12-13 17:17:54 [INFO] [PersonaFiction] PRT available after 0 seconds
```

The top two lines are the first sign-in, with the overlay still running. The script saw that the
deployment was not finished and stepped aside: it removed its own Active Setup key (already there,
so no waiting), so that it comes back at the next sign-in. The bottom two lines are that next
sign-in, after the restart: the completion was in `state.json`, and the pass was already waiting at
reception, with the PRT there after 0 seconds. Straight after that, the Windows Hello setup took
over the screen.

Mind the time on the line that records the start of Windows Hello: it was written later than the
Windows Hello screen appeared. That time is not the moment the setup started.

## Repository layout

```
TriggerWHfB.ps1             the trigger (user context, started by Active Setup)
TriggerWHfB.vbs             launcher: runs the TriggerWHfB.ps1 next to it with a hidden window
Install-TriggerWHfB.ps1     Win32 app install (SYSTEM)
Uninstall-TriggerWHfB.ps1   Win32 app uninstall (SYSTEM)
tests\                      tests on copies with patched paths and mocks; run tests\Run-AllTests.ps1
                            in Windows PowerShell 5.1 and in PowerShell 7
```

## Requirements

- Microsoft Entra joined Windows devices, managed by Intune.
- [AutopilotOverlay](https://github.com/AdytaNL/autopilot-overlay), or another process that writes `C:\ProgramData\AutopilotOverlay\state.json`
  with `completedUtc` (or `recoveredUtc`) when the deployment is finished, or creates
  `C:\ProgramData\AutopilotOverlay\completed.flag`. Without one of them, TriggerWHfB never starts the
  Windows Hello setup.
- An Intune custom (OMA-URI) policy for the devices that turns off Windows Hello post-logon
  provisioning, so Windows does not start the setup on its own:
  - OMA-URI: `./Device/Vendor/MSFT/PassportForWork/<your-tenant-id>/Policies/DisablePostLogonProvisioning`
  - Data type: Boolean, value `true`
  - Device scope only. Supported on Windows 10 2004 build 19041.4239 and later, Windows 11 21H2 with
    KB5036894 and later, and Windows 11 22H2 with KB5035942 (build 22621.3374) and later
    ([Microsoft Learn: PassportForWork CSP](https://learn.microsoft.com/windows/client-management/mdm/passportforwork-csp)).
- A policy that turns Windows Hello for Business on for the users (for example an Account Protection
  policy). TriggerWHfB does not check for it.
- VBScript (`wscript.exe`) and Windows PowerShell 5.1 on the device.

## Install

1. Copy the four files `TriggerWHfB.ps1`, `TriggerWHfB.vbs`, `Install-TriggerWHfB.ps1` and
   `Uninstall-TriggerWHfB.ps1` (not the `tests` folder) to a separate source folder. Download
   `IntuneWinAppUtil.exe` from the
   [Microsoft Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool)
   repository and package that folder:
   `.\IntuneWinAppUtil.exe -c <source folder> -s Install-TriggerWHfB.ps1 -o <output folder> -q`
   (`-c` source folder, `-s` setup file in that folder, `-o` output folder, `-q` quiet mode). The
   result is `Install-TriggerWHfB.intunewin` in the output folder.
   In the Intune admin center, go to **Apps** > **All Apps** > **Create**, select the platform
   **Windows** and **Windows app (Win32)**, and upload the `.intunewin` file
   ([Microsoft Learn](https://learn.microsoft.com/intune/app-management/deployment/add-win32)). Set:
   - Install command: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install-TriggerWHfB.ps1`
   - Uninstall command: `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Uninstall-TriggerWHfB.ps1`
   - Install behavior: System
   - Operating system architecture: x64 and/or arm64, the architectures of your devices.
   - Minimum operating system: Windows 11 22H2. Autopilot device preparation needs Windows 11 22H2
     or 23H2 with KB5035942 or later, or Windows 11 24H2 or later
     ([Microsoft Learn: device preparation requirements](https://learn.microsoft.com/autopilot/device-preparation/requirements)).
   - Detection rule: registry, key path `HKEY_LOCAL_MACHINE\SOFTWARE\TriggerWHfB`, value name
     `Version`, detection method String comparison, operator Equals, value `1.1`.
     Associated with a 32-bit app on 64-bit clients: No
   - Return codes: keep the defaults. The install and uninstall scripts exit with 0 on success and
     1 on failure, and restart themselves in 64-bit PowerShell when Intune starts them in 32-bit.
2. Assign the app as **Required** to the device group of your device preparation policy. It can also be installed
   later: the Windows Hello setup then starts at the next sign-in, as long as `state.json` is there.
3. Assign the `DisablePostLogonProvisioning` policy to the same devices.

No device group or device preparation policy yet? Create the device group as described in
[FULL-CHAIN-SETUP.md](https://github.com/AdytaNL/autopilot-overlay/blob/main/docs/FULL-CHAIN-SETUP.md#1-groups)
step 1 and the policy as in [step 12](https://github.com/AdytaNL/autopilot-overlay/blob/main/docs/FULL-CHAIN-SETUP.md#12-device-preparation-policy)
there, then do items 2 and 3 above.

If the overlay should wait for TriggerWHfB, add this check to its `overlay.ini`:

```ini
TriggerWHfB=registry:HKLM\SOFTWARE\TriggerWHfB\Installed|1
```

Logs: `%LOCALAPPDATA%\Microsoft\IntuneManagementExtension\Logs\TriggerWHfB.log` for the trigger, and
`%ProgramData%\Microsoft\IntuneManagementExtension\Logs\Install-TriggerWHfB.log` and
`Uninstall-TriggerWHfB.log` for the install and uninstall.

The uninstall removes the install marker last. If it cannot remove the Active Setup entry or the
install folder, it keeps the marker and exits with 1, so Intune does not report the app as removed
while files are left.

To use another folder than `C:\ProgramData\TriggerWHfB`, change `$InstallDir` in
`Install-TriggerWHfB.ps1` and `Uninstall-TriggerWHfB.ps1` together.

## Limitations

- `ms-cxh-full://nthaad` is the URI the script uses to open the Windows Hello setup. I have not found
  it in Microsoft's documentation, so a Windows update can change how it behaves. Check after each
  Windows feature update that the setup still opens.
- The script reads `dsregcmd /status` output by its field names (`AzureAdPrt`, `NgcSet`).
- After 60 seconds without a PRT the setup starts anyway and can then fail. The user gets the setup
  again at the next sign-in, because `NgcSet` is not yet `YES`.
- If the user cancels the setup, or signs out while it is open, it comes back at every sign-in until
  Windows Hello is set up.
- The setup screen also appears for users who have no Windows Hello for Business policy.
- An execution policy of AllSigned set through Group Policy or Intune does not work: it overrides
  `-ExecutionPolicy Bypass`, and the scripts are not signed.
- Microsoft has deprecated VBScript; in future Windows releases it will be a feature on demand before
  it is removed ([Microsoft Learn: deprecated features](https://learn.microsoft.com/windows/whats-new/deprecated-features)).
  The launcher needs `wscript.exe`.

## License

MIT. See [LICENSE](LICENSE).
