# BRT™ WinOptimizer — Windows 11 Pro acceptance validation

Validation date: 2026-12-15 (Europe/Minsk).
Product: BRT™ WinOptimizer, release candidate 1.0.1.
Source baseline commit: 06210ecf54ca52ae12a39ee41166aa078537d87e1a34c9f0b98dc686f50ad694 (main, before this validation work).

This report records work performed inside the disposable VM win11 only. Host-side changes were limited to a separate working copy of the project, test artifacts and the VM checkpoint/restore operations. No other virtual machine, VPN, network device, activation state or host service was changed.

## 1. Result summary

- Windows 11 Pro 26H2, build 10.0.26300.10253, ru-RU, Windows PowerShell 5.1.26100.10248, was prepared and kept fully updated without Preview updates or channel changes.
- A cold checkpoint was created before component testing and verified by restoring it: the disk overlay, UEFI NVRAM and emulated TPM state were restored, while the host did not create a multi-gigabyte copy.
- All 162 original profile entries were audited against the installed build. The released profile now contains 158 entries: 5 identifiers corrected, 9 retired/unconfirmed entries removed and 5 confirmed modern entries added. Every entry keeps the default action KEEP.
- The rollback journal now uses write-ahead prepared and result records with per-Apply sessions, selective session restore, incomplete-operation reconciliation and compatibility with the old single-record format.
- Confirmed defects were fixed in the component profile, registry and task handlers, analysis semantics and the WPF GUI. The GUI was driven successfully through Analyze, Apply and Restore in an interactive elevated user session.
- Validation found one remaining servicing limitation: capability restoration failed when Restore was run from a non-interactive SSH administrator session and required Windows Update. The same capability was successfully reinstalled by a SYSTEM task; the application's Restore also reinstalled it successfully from an elevated interactive desktop session (Restored: 1, Errors: 0, final state Installed).
- An additional Appx/absent run on a reverted checkpoint passed 28 of 28 checks: missing resources were skipped without journal entries, an Appx removal was journaled with prepared and result records, and Restore reported the removed package as non-restorable. The test removed Microsoft.MicrosoftSolitaireCollection from the VM.
- Final VM restore: not performed after the final Appx test; the VM was left in its test state with Microsoft.MicrosoftSolitaireCollection removed.

Release 1.0.1 is recommended for publication with the limitations recorded below. In the validated scope, 24 core CLI checks, 28 Appx/absent checks and 27 GUI acceptance checks passed; the full CLI run passed 29 of 30 checks, with the only failure being capability Restore from a non-interactive SSH administrator session. Capability Restore succeeded from an elevated interactive desktop session and from a SYSTEM task. The validation VM was not reverted after the final Appx test and remains in a test state with Solitaire removed.

## 2. Environment

| Item | Value |
| --- | --- |
| Host | Debian GNU/Linux forky/sid, kernel 7.3.8+deb14-amd64, KDE Plasma |
| Hypervisor | QEMU 11.1.4, libvirt 12.10.0, KVM |
| Host storage | btrfs, 291 GiB free at the last check while the VM was running |
| VM | win11, QEMU/KVM, UEFI OVMF secure boot, emulated TPM 2.0 |
| VM resources | 6144 MiB RAM, 4 vCPUs requested, 64 GiB QCOW2 disk on SATA with discard=unmap |
| Guest OS | Microsoft Windows 11 Pro 26H2, version 10.0.26300, build 26300, UBR 10253, 64-bit, ru-RU |
| Guest PowerShell | Windows PowerShell 5.1.26100.10248 |
| Guest disk | NTFS, 62.82 GiB, about 36.27 GiB free after preparation |
| SSH | OpenSSH to kvm@192.168.122.101 with the already configured key; no key material is reproduced here |

Windows reports 2 logical processors even though libvirt defines 4 vCPUs as four single-core sockets. Windows 11 Pro supports two physical sockets, so the guest sees two sockets. The hardware configuration was not changed because the task explicitly prohibits it. Tooling and tests ran with the guest's reported configuration.

## 3. Windows preparation

The baseline captured before preparation showed Windows 11 Pro 26H2 build 26300.10251, ru-RU, Windows PowerShell 5.1.26100.10248, CompactOS already reported as Compact, about 39.1 GB free, .NET Framework release 533509 (4.8.09221), and Defender platform 4.18.25080.5.

Actions and observed results:

| Action | Result |
| --- | --- |
| compact.exe /CompactOS:always | Exit code 0; 38,115 files in 35,404 directories were processed; state remained Compact. |
| Windows Update through Microsoft.Update.Session in a temporary SYSTEM Task Scheduler task | Stable updates installed. Final build 26300.10253 (KB5143899). Installed hotfix list included KB5135000, KB5143899, KB5135565, KB5137299, KB5121794 and KB5130475. No Preview update and no servicing-channel change. |
| .NET Framework security update | KB5137299 installed; .NET Framework release 534296, version 4.8.10008. |
| Microsoft Defender update | Platform 4.18.26110.10, engine 1.1.26110.10, signatures 1.467.10.0; real-time protection and tamper protection source remained present. |
| Store app updates | Built-in apps were updated through the Store source; representative versions are in the host-side preparation log (Store 22611.1401.10.0, Terminal 1.25.3131.0, Camera 2026.2610.4.0, Photos 2608.1401.21.0, Calculator 11.2607.0.0, Notepad 11.2609.11.0, Paint 11.2609.441.0). |
| DISM /Online /Cleanup-Image /StartComponentCleanup | Exit code 0; no ResetBase was used; no pending CBS or Windows Update reboot after completion. |
| Optimize-Volume -DriveLetter C -ReTrim | Completed successfully; final free space about 36.27 GiB. |
| Temporary servicing tasks | Removed after completion; no BRT-named scheduled tasks remained. |
| Pending work check | CBS RebootPending False, Windows Update RebootRequired False, PackagesPending False, PendingFileRename False, online update search found no applicable updates. |

One WUA_SystemInfo COM query in the final-state script returned 0x80070005 in that execution context. The Microsoft.Update.Session online search, component-servicing state and pending-reboot flags were all checked separately and showed no pending updates. No Preview updates were installed.

## 4. Checkpoint and restore verification

A cold libvirt snapshot was taken while the VM was shut down:

- Snapshot name: checkpoint-20261215-pre-validation, state shutoff, created 2026-12-15 18:00:32 Europe/Minsk.
- The virtual disk uses a libvirt external snapshot qcow2 overlay. The original base image was frozen; no multi-gigabyte copy was made.
- Because the base image was frozen, the host wrote only a new overlay file after the snapshot. The active disk chain after restore was verified through the QEMU monitor.
- UEFI NVRAM was copied to host-side backup: win11_VARS.fd, SHA-256 207283583fd396d282fa2fae24903b1dfa551d29522701743c034cbc4a647bbf.
- Emulated TPM state was copied to host-side backup: tpm2-00.permall, SHA-256 f68613a8dfa6e4394de09e92692a612ed222a9769b2c1862b709d4b3896156c4.
- The libvirt storage-pool helper definitions used for reading and uploading the small NVRAM/TPM files are host-side validation state, not VM changes.

Restore verification was performed twice. A marker file was created inside Windows, the VM was shut down, the external snapshot was reverted, NVRAM and TPM were restored from the backup, and the VM was started. Both marker files were absent afterwards, SSH returned, TPM was ready and Secure Boot was confirmed. The TPM/UEFI state was therefore restored consistently with the frozen disk. The same checkpoint was used as the clean baseline for component testing. It was not restored again after the final Appx test; the VM was left in its test state with Microsoft.MicrosoftSolitaireCollection removed.

## 5. Component audit

### Method

The audit combined the profile, module handlers and original component descriptions with independent reads from the installed Windows build:

- Get-AppxPackage -AllUsers and Get-AppxProvisionedPackage -Online for installed and provisioned packages;
- service registry Start/DelayedAutoStart values plus Get-Service status;
- Get-ScheduledTask and task state for every configured task path;
- direct registry reads for every configured HKEY path and value, including kind and value, using the console user's loaded hive for HKCU;
- Get-WindowsOptionalFeature -Online and Get-WindowsCapability -Online for DISM resources;
- documentation checks for current Microsoft package names and WindowsAI policies where the build alone could not distinguish a retired name from a configuration difference.

The original profile had 162 entries. Names absent from this specific build were not automatically treated as obsolete: packages available from the Store, optional features present on other editions, and region or hardware-dependent components were kept with notes. Retired, unconfirmed or clearly incorrect entries were removed or corrected.

### Audit counts

| Classification | Count |
| --- | --- |
| Original profile entries audited | 162 |
| Current released profile entries | 158 |
| Identifiers or payloads corrected | 5 |
| Entries removed as retired, unconfirmed or placeholder | 9 |
| New confirmed entries added | 5 |
| Current entries not present on build 26300.10253 | 12 |
| Current entries marked Low confidence | 10 |
| Manual or None entries (unmanaged by design) | 28 |
| Entries whose identity was retained but metadata was corrected | 29 |

The current entries by handler are: Appx 32, Registry 30, Service 24, OptionalFeature 21, Manual 15, None 13, ScheduledTask 11, Capability 10 and Script 2.

### Profile changes

### Removed or replaced original entries

| Original ID | Outcome |
| --- | --- |
| Microsoft.XboxApp | Removed: Xbox Console Companion is retired and absent on supported Windows 11 builds; Xbox app remains. |
| NFC | Removed: AllowNFC under NetCache is not a documented Windows 11 policy and no NFC service was present for verification. |
| Microsoft.Windows.Copilot | Identifier corrected; now Microsoft.Copilot |
| Microsoft.ZuneVideo | Identifier corrected; now Microsoft.ZuneMusic |
| HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore\...\PublishUserActivities | Identifier corrected; now HKCU\Software\Policies\Microsoft\Windows\System\PublishUserActivities |
| \Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser | Removed |
| Windows Recall (Future Component) | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall API | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall Snapshots | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall Index | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall OCR | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall AI Models | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| Recall NPU Components | Removed: placeholder Manual entry with generic instruction; replaced by verified Recall feature/policy/task components. |
| MicrosoftTeams | Identifier corrected; now MSTeams |

### New entries

| New ID | Handler | Reason |
| --- | --- | --- |
| Microsoft.Copilot | Appx | Verified during audit |
| Microsoft.ZuneMusic | Appx | Verified during audit |
| HKCU\Software\Policies\Microsoft\Windows\System\PublishUserActivities | Registry | Verified during audit |
| \Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser Exp | ScheduledTask | Verified during audit |
| MSTeams | Appx | Verified during audit |
| WSAIFabricSvc | Service | Windows AI Fabric Service present and running on the validated build; provides AI component services. |
| Recall | OptionalFeature | Recall optional feature present in DISM inventory. |
| \Microsoft\Windows\WindowsAI\Recall\PolicyConfiguration | ScheduledTask | Recall policy configuration scheduled task present and ready. |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\AllowRecallEnablement | Registry | Documented WindowsAI policy (Recall availability); supported on Windows 11 24H2 with KB5055627 and later. |
| Printing-Foundation-InternetPrinting-Client | OptionalFeature | Current IPP client optional feature; enabled by default on the validated build. |

### Metadata-only changes to retained entries

| ID | Fields changed |
| --- | --- |
| GamingServices | note |
| DirectX Runtime | note |
| Microsoft.XboxGamingOverlay | note |
| Microsoft.GamingApp | note |
| Dev Drive | confidence |
| DevDrv | confidence |
| Microsoft-Windows-Holographic | note |
| FaxServicesClientPackage | note |
| MicrosoftWindowsPowerShellV2Root | note |
| Internet-Explorer-Optional-amd64 | note |
| Fax | note |
| Print.IPP~~~~0.0.1.0 | note |
| WbioSrvc | note |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\DisableAIDataAnalysis | confidence, name, note, side_effects |
| Edge WebView2 Dependencies | note |
| Microsoft.HEIFImageExtension | note |
| Microsoft.HEVCVideoExtension | note |
| Microsoft.AV1VideoExtension | note |
| Microsoft.VP9VideoExtensions | note |
| Microsoft.MPEG2VideoExtension | note |
| SNMP | note |
| Windows Update | note |
| BITS | note |
| RPC | note |
| Plug and Play | note |
| COM / DCOM | note |
| Cryptographic Services | note |
| Windows Installer | note |
| WebView2 Runtime | note |

### Absent on this build

The following current entries were not present on build 26300.10253 and are retained conditionally with notes where applicable:

- Appx: Microsoft.Copilot, Microsoft.WindowsMaps, Microsoft.WindowsDiagnosticDataViewer.
- Services: GamingServices, CrossDeviceService, Fax.
- Optional features: Microsoft-Windows-Holographic, FaxServicesClientPackage, MicrosoftWindowsPowerShellV2Root, Internet-Explorer-Optional-amd64, SNMP.
- Capability: Print.IPP (current builds expose IPP printing as the Printing-Foundation-InternetPrinting-Client optional feature, which was added).

### Remaining low-confidence entries

The profile still marks 10 entries as Low confidence. They are either manual/unmanaged, hardware-dependent or not present on this build:

- CrossDeviceService (service absent on the build);
- Java Runtime (OpenJDK, optional), ms-settings:findmydevice, Universal Print, Mopria, Windows Studio Effects (manual informational entries);
- HKCU\Software\Microsoft\Speech_OneCore\Preferences (voice typing preference; state was not changed);
- Internet-Explorer-Optional-amd64 (legacy feature, absent on the build);
- Print.Fax.Scan capability (not installed on the build);
- HKCU\Software\Microsoft\Windows\CurrentVersion\Lighting (Dynamic Lighting preference; hardware-dependent).

None of these is selected or changed by the shipped profile: all entries keep action KEEP.

### KEEP semantics and reference drift

Analyze still compares KEEP entries that have an explicit reference value (service startup type and registry value). Package, optional feature, capability and scheduled task presence is no longer treated as a required state for KEEP, because WinOptimizer has no supported action to install, enable or recreate those resources. The change removes false requirements such as expecting Telnet Client to be enabled when the action is KEEP.

On the clean checkpoint, the default KEEP profile produced:

Analyze reported 158 components: 86 compliant, 44 with drift, 28 skipped, 0 missing data and 0 errors. The drift entries were reference-target differences for existing services and registry values or conditional absent items; no resource requirement was introduced by the KEEP semantics.

The remaining differences are reference targets (for example recommended service startup types and registry policy values), not missing resources. This behaviour is documented in README.md and docs/PRODUCT.md.

## 6. Confirmed defects and fixes

### 6.1 Rollback journal was written after mutation

The previous Apply path wrote rollback data after a setter returned. An interruption between the system write and the journal write could leave an unrecorded mutation, and the journal had no run or operation identity.

Implemented in WinOptimizer.psm1 and scripts/Apply.ps1:

- A prepared record is appended and flushed before each journaled mutation.
- A result record with the same operation_id is appended after the setter returns as applied or failed, with the measured or planned after state and any error.
- Every Apply run gets a session id; operations are journal units. Appx removal, multi-value registry components and multi-path task components are journaled per operation.
- Registry, service, optional feature, capability, scheduled task and Appx mutations are journaled. Script execution is documented as non-journaled.
- Prepared records use FileStream with an explicit flush. A prepared-write failure prevents the mutation; a result-write failure leaves the prepared record for inspection.
- Apply warns when the existing journal contains incomplete, failed or invalid records.
- Apply and Restore exit with code 1 when errors remain; Analyze exits with code 1 when component errors remain.

Implemented in scripts/Restore.ps1 and the module:

- Restore parses journal lines into logical operations, groups by operation_id and replays newest first.
- Restore -ListSessions lists sessions and their operation counts.
- Restore -Session <id> restores only one Apply session; the default remains full-journal replay.
- Old single-record journal lines remain readable as the synthetic legacy session.
- Prepared records without results, and failed results, are reconciled against the current state before an inverse action.
- An operation whose resource is already at the before state is skipped.
- Restore checks the current value kind for registry entries and uses module setters instead of relying only on exit codes.

Limits explicitly retained: Windows does not offer a transaction across registry, services, tasks, DISM and Appx providers. Apply is not transactional, restore is not guaranteed after external edits or concurrent changes, Appx removal has no automatic inverse, scripts have no rollback, service restore covers startup type only, and optional feature or capability restoration may need installation media, Windows Update or a restart.

### 6.2 Registry handling

Set-RegistryState now compares both value kind and value and rewrites a value when the existing kind differs. The old code could skip a requested CONFIGURE/DISABLE when an equal value existed with a different kind. DISM state caches are refreshed after mutations so result records do not use stale inventory.

### 6.3 Analyze KEEP semantics

Analyze no longer reports KEEP entries for Appx, OptionalFeature, Capability and ScheduledTask as drift merely because the resource is absent. Those handlers have no supported action to create the resource, so a KEEP requirement was not actionable. Service and registry KEEP entries with explicit reference data remain comparable.

### 6.4 Component profile corrections

- Microsoft.Windows.Copilot corrected to Microsoft.Copilot.
- MicrosoftTeams corrected to MSTeams (new Teams app).
- Microsoft.ZuneVideo corrected to Microsoft.ZuneMusic (Media Player package).
- The Microsoft Compatibility Appraiser task entry was corrected to the task name present on the build, Microsoft Compatibility Appraiser Exp.
- The Activity History identifier was corrected to the policy path actually in its payload.
- Xbox Console Companion and the unconfirmed NFC policy were removed.
- Seven Recall placeholder entries were replaced by verified Recall components: the Recall optional feature, the Recall policy configuration task, the AllowRecallEnablement registry policy and the existing DisableAIDataAnalysis entry.
- Windows AI Fabric Service and the Printing-Foundation-InternetPrinting-Client optional feature were added.
- Codec, Xbox overlay, biometric, fax, telemetry, printing and Windows Update/BITS/core component notes were corrected. Availability limitations for features absent from this build were added.

### 6.5 GUI defects

The previous GUI ran workers synchronously and could not show a child exit code reliably:

- Analyze, Apply and Restore now run in a child PowerShell process using a System.Diagnostics.Process object with asynchronous output capture and a DispatcherTimer poll. The window remains responsive and the buttons are disabled while the worker runs.
- Child output is UTF-8 and both streams are captured in memory; temporary worker files are no longer used.
- The status line shows elapsed running time and child exit codes are displayed on failure. The old Start-Process redirect pattern dropped ExitCode, which produced messages such as "Finished with errors (exit code )."; the new process object reports it correctly.
- Closing the window with a running worker asks for confirmation and kills the child process.
- The Apply confirmation lists the selected count and warns explicitly when selected actions have no automatic or only partial rollback.

## 7. Real Windows CLI validation

The isolated harness tests/Check.ps1 passed on Windows PowerShell 5.1 for the 158-entry profile. It exercised journal parsing and writing, session selection, legacy records, incomplete operations, failed mutations and unwritable journals in temporary copies without touching real system components.

The real-system harness tests/WindowsValidation.ps1 ran from Windows PowerShell 5.1 against the prepared VM. Each scenario used a fresh temporary project copy and verified real state with independent registry, service, task, DISM, Appx and file checks. Results:

- Core scenarios with -SkipOptionalFeature -SkipCapability: 24 passed, 0 failed.
- Full scenarios including OptionalFeature and Capability: 29 passed, 1 failed.
- The one failure was Capability: Restore reinstalls the capability. Removal succeeded and left the capability in UninstallPending; after a real Windows restart the state became NotPresent with no pending flags, but Restore from the SSH administrator session failed with DISM exit code 5 (0x80070005, Access denied).
- The same OCR capability was then successfully reinstalled by a temporary SYSTEM scheduled task through Add-WindowsCapability: RestartNeeded False and final state Installed. This proves the capability can be restored from Windows Update, but does not prove the application's Restore path in the same servicing context.
- In an elevated interactive desktop session, the application's Restore was run against the capability journal entry. It completed with exit code 0, reported Restored: 1 and Errors: 0, and the capability finished in state Installed; the DISM operation completed successfully. This confirms the Restore path works in the interactive servicing context as well as through the independent SYSTEM task.

A further Appx/absent validation pass on a reverted checkpoint passed 28 of 28 checks. Missing resources are skipped without journal entries. Appx removal writes prepared and result records, while Restore reports the removed package as non-restorable and leaves it absent because Appx packages are not recreated from the journal; provisioning is left unchanged.

Covered CLI checks:

| Area | Result |
| --- | --- |
| Default KEEP Analyze / Apply -WhatIf / Apply | PASS: no system change and no journal entry from Apply |
| Registry CONFIGURE round trip | PASS: value created, prepared/result written, idempotent, Analyze compliant, Restore -WhatIf inert, Restore removed the value |
| Service DISABLE round trip | PASS: startup type 3 to 4, idempotent, Restore -WhatIf inert, Restore returned 3 |
| ScheduledTask DISABLE round trip | PASS: both task paths disabled, idempotent, Restore re-enabled both |
| OptionalFeature DISABLE round trip | PASS: feature Enabled to Disabled, idempotent, Restore returned Enabled |
| Capability REMOVE | PASS for removal and idempotence; state became UninstallPending, then NotPresent after restart |
| Capability Restore from SSH admin | FAIL: DISM 0x80070005; SYSTEM task succeeded independently |
| Script handler | PASS: marker file created, no journal entry (by design) |
| Prepared-only recovery (mutation happened / did not happen) | PASS: current value removed when present; skipped when already at before state |
| Legacy single-record journal | PASS: listed as legacy and restored |
| Unwritable journal | PASS: Apply returned 1 and the target value was not created |
| Session isolation and selective Restore | PASS: two sessions; Restore -Session second preserved first; Restore -Session first completed rollback |
| Non-elevated CLI | PASS: Analyze was rejected by #Requires -RunAsAdministrator, exit 1, report file unchanged |
| Reboot behavior | PASS: pending capability removal completed after restart; no pending CBS/WU flags remained |

Pending capability removal completed after a Windows restart: the capability moved from UninstallPending to NotPresent. After the later servicing checks, CBS RebootPending, Windows Update RebootRequired, PackagesPending and PendingFileRename were all False. The SYSTEM task restored the capability with RestartNeeded False; the interactive Restore completed in state Installed.

## 8. GUI acceptance

The WPF GUI was run in the interactive console session of the kvm user through an elevated Task Scheduler task (/IT /RL HIGHEST). The test driver tests/GuiAcceptance.ps1 launched the real interface, drove it with UI Automation and captured screenshots. It did not use synthetic WPF objects.

Results: 27 passed, 0 failed.

- Direct STA launch opened the real WPF window; the release profile loaded 158 components.
- Search for "Recall" reduced the visible DataGrid to 4 matching rows.
- Analyze via the GUI ran asynchronously: the status showed Running Analyze with elapsed seconds, buttons were disabled while running, the worker exited, and the UI returned to Ready with the audit summary in the Command output box.
- Start-GUI.bat launched the GUI from a path containing spaces; the disposable profile loaded with 4 components.
- The preselected CONFIGURE row and its warning were displayed.
- Clicking Apply Selected opened the confirmation dialog with the rollback warning; confirming it ran Apply asynchronously, created the HKCU test value and wrote two journal records.
- Clicking Restore Full Log ran Restore asynchronously, removed the test value and left the journal in place.
- The General preset selected exactly one eligible row in the disposable profile; Clear All and the preset buttons worked through the UI.
- No worker process remained after the completed operations.

Screenshots were captured outside the repository (host-side artifact directory): 01-main-loaded.png, 02-main-filter.png, 04-main-analyze-running.png, 05-main-analyze-complete.png, 06-test-loaded.png, 07-test-apply-dialog.png, 08-test-apply-complete.png, 09-test-restore-complete.png and 10-test-preset.png. Visual review confirmed the English UI, the loaded component list, the Recall filter, the confirmation warning, the Apply and Restore output and the preset selection.

Not exercised in this validation: non-elevated GUI rejection, UAC cancellation, keyboard-only navigation, high-DPI scaling, multiple monitors, Home/Enterprise editions and non-ru-RU locales. The interface text itself is English; Windows dialog buttons and localized system messages follow the OS language.

## 9. Remaining limitations and risks

- Capability restoration depends on Windows Update or an installation source and on the servicing context. Restore from a non-interactive SSH administrator session returned 0x80070005 because the on-demand capability download was denied in that servicing context; the same restore succeeded from an elevated interactive desktop session and from a SYSTEM task. Run Restore from an elevated interactive desktop session or provide an installation source if this occurs.
- Appx removal does not remove a provisioned package; provisioning is intentionally left alone. Appx removal has no automatic rollback.
- Script components are executed as provided and have no journal or rollback.
- Service restore restores startup type only; running state, delayed start and dependent services are outside the record.
- Optional feature and capability operations can require a restart. The validated build left a capability UninstallPending until restart.
- Registry support in the shipped profile is DWORD-focused. Other registry kinds are handled by the setter but were not part of the release profile audit.
- The journal is append-only and Restore does not consume or mark entries. Replaying a journal can overwrite later edits.
- Concurrent Apply/Restore instances are not protected by a cross-process lock.
- The validation covered one Windows 11 Pro 26H2 build in ru-RU. Home, Enterprise, other builds, other language packs and regions remain to be validated.
- The guest reports 2 logical processors because libvirt presents four single-core sockets and Windows 11 Pro limits sockets. The hardware configuration was not changed.
- The GUI acceptance was automated through UI Automation plus screenshot review in one screen configuration; not all accessibility and DPI combinations were exercised.
- Raw validation journals, screenshots and state captures remain outside the repository; a few contain local SIDs and are not published.

## 10. Release recommendation

Recommended release version: 1.0.1.

Release 1.0.1 is recommended for publication with the documented limitations. Coverage on the validated Windows 11 Pro 26H2 ru-RU build: isolated checks passed; core CLI checks 24 passed, 0 failed; full CLI checks 29 passed, 1 failed; Appx/absent checks 28 passed, 0 failed; GUI acceptance 27 passed, 0 failed. The single CLI failure, capability Restore from a non-interactive SSH administrator session (0x80070005), is a servicing-context limitation; the same capability was restored from an elevated interactive desktop session and by a SYSTEM task. Appx removal has no automatic restore. The test VM was not restored after the final Appx test and remains in a test state with Solitaire removed.

## 11. Reproducibility

Prerequisites: a disposable Windows 11 VM with the SSH setup described above and an external checkpoint that includes disk, UEFI NVRAM and TPM state. Use local commits; no push, tag or public release was made.

- Isolated checks (also runs on Windows PowerShell 5.1): powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Check.ps1
- Windows CLI validation (elevated): powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\WindowsValidation.ps1 -ResultPath C:\BRTLab\WindowsValidation.txt
- Add -IncludeAppx only on a checkpointed disposable VM; it removes a preinstalled package and demonstrates that Restore cannot recreate it.
- GUI validation: create an elevated interactive Task Scheduler task for powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File <project>\tests\GuiAcceptance.ps1 with /IT /RL HIGHEST, run it, then inspect C:\BRTLab\GuiAcceptanceResult.txt and the screenshots.
- Capability and optional feature scenarios may need a Windows restart between Apply and Restore. Capability reinstallation may need Windows Update or installation media and may fail in a non-interactive SSH administrator context.
- Checkpoint restore: shut down win11, run virsh snapshot-revert win11 checkpoint-20261215-pre-validation --force, upload the saved NVRAM and TPM backups, start win11 and verify SSH, TPM and Secure Boot.

No VM images, system dumps, private keys, SIDs or raw validation journals are included in the repository.

## Appendix A. Component audit table

This table lists every entry in the released profile with its state on build 26300.10253 and the audit result. Manual and None entries are intentionally unmanaged. The original entries that were removed or replaced are listed in the profile delta table in section 5.

| Component ID | Handler | State on build 26300.10253 | Audit finding |
| --- | --- | --- | --- |
| Microsoft.WindowsStore | Appx | Installed 22611.1401.10.0 | no automatic restore |
| GamingServices | Service | Absent | metadata corrected (note); not present on this build |
| XblAuthManager | Service | Manual, Stopped | present; no change |
| Microsoft.Xbox.TCUI | Appx | Installed 1.24.10001.0 | no automatic restore |
| GameInputSvc | Service | Manual, Stopped | present; no change |
| DirectX Runtime | None | unmanaged | metadata corrected (note); manual/unmanaged |
| DirectPlay | OptionalFeature | Disabled | present; no change |
| Visual C++ Redistributables | Manual | unmanaged | manual/unmanaged |
| Microsoft.DotNet.Runtime | Manual | unmanaged | manual/unmanaged |
| Microsoft.XboxGamingOverlay | Appx | Installed 7.326.11042.0 | metadata corrected (note); no automatic restore |
| Microsoft.XboxSpeechToTextOverlay | Appx | Installed 1.123.11001.0 | no automatic restore |
| Microsoft.GamingApp | Appx | Installed 2701.1001.36.0 | metadata corrected (note); no automatic restore |
| Microsoft.YourPhone | Appx | Installed 0.26112.114.0 | no automatic restore |
| bthserv | Service | Manual, Stopped | present; no change |
| PhoneSvc | Service | Manual, Stopped | present; no change |
| OpenSSH.Client~~~~0.0.1.0 | Capability | Installed | present; no change |
| CrossDeviceService | Service | Absent | not present on this build; low confidence |
| CDPSvc | Service | Automatic, Running, delayed | present; no change |
| Microsoft.WindowsCamera | Appx | Installed 2026.2610.4.0 | no automatic restore |
| OpenSSH.Server~~~~0.0.1.0 | Capability | Installed | present; no change |
| SCardSvr | Service | Manual, Stopped | present; no change |
| Containers-DisposableClientVM | OptionalFeature | Disabled | present; no change |
| Microsoft-Hyper-V-All | OptionalFeature | Disabled | present; no change |
| VirtualMachinePlatform | OptionalFeature | Disabled | present; no change |
| HypervisorPlatform | OptionalFeature | Disabled | present; no change |
| Microsoft.WindowsTerminal | Appx | Installed 1.25.3131.0 | no automatic restore |
| PowerShell 7 | Manual | unmanaged | manual/unmanaged |
| NetFx3 | OptionalFeature | DisabledWithPayloadRemoved | present; no change |
| .NET Framework 4.x / Runtime | Manual | unmanaged | manual/unmanaged |
| ssh-agent | Service | Disabled, Stopped | present; no change |
| Microsoft-Windows-Subsystem-Linux | OptionalFeature | Disabled | present; no change |
| Microsoft.Windows.DevHome | Appx | Installed 0.0.0.0 | no automatic restore |
| Dev Drive | None | unmanaged | metadata corrected (confidence); manual/unmanaged |
| DevDrv | None | unmanaged | metadata corrected (confidence); manual/unmanaged |
| Containers | OptionalFeature | Disabled | present; no change |
| Java Runtime (OpenJDK, optional) | Manual | unmanaged | manual/unmanaged; low confidence |
| Language.OCR~~~ru-RU~0.0.1.0 | Capability | Installed | present; no change |
| Language.OCR~~~en-US~0.0.1.0 | Capability | Installed | present; no change |
| Language.OCR~~~ja-JP~0.0.1.0 | Capability | NotPresent | present; no change |
| Language.OCR~~~zh-CN~0.0.1.0 | Capability | NotPresent | present; no change |
| Language.OCR~~~ko-KR~0.0.1.0 | Capability | NotPresent | present; no change |
| Language.OCR~~~<lang>~0.0.1.0 | Manual | unmanaged | manual/unmanaged |
| Language.TextToSpeech~~~<lang>~0.0.1.0 | Manual | unmanaged | manual/unmanaged |
| Language.Handwriting~~~<lang>~0.0.1.0 | Manual | unmanaged | manual/unmanaged |
| HKCU\Software\Microsoft\Speech_OneCore\Preferences | Registry | ModelDownloadAllowed=missing (no key) | low confidence |
| OneDriveSetup.exe /uninstall | Manual | unmanaged | manual/unmanaged |
| Microsoft.Copilot | Appx | Absent | identifier/payload corrected (was Microsoft.Windows.Copilot); no automatic restore; not present on this build |
| Microsoft.Todos | Appx | Installed 0.182.9283.0 | no automatic restore |
| Microsoft.BingNews | Appx | Installed 1.0.2.0 | no automatic restore |
| Microsoft.BingWeather | Appx | Installed 4.54.63045.0 | no automatic restore |
| Microsoft.WindowsMaps | Appx | Absent | no automatic restore; not present on this build |
| Microsoft.OutlookForWindows | Appx | Installed 1.2026.1201.200 | no automatic restore |
| Microsoft.MicrosoftSolitaireCollection | Appx | Installed 4.27.9181.0 | no automatic restore |
| Microsoft-Windows-Holographic | OptionalFeature | Absent | metadata corrected (note); not present on this build |
| XPS.Viewer~~~~0.0.1.0 | Capability | NotPresent | present; no change |
| FaxServicesClientPackage | OptionalFeature | Absent | metadata corrected (note); not present on this build |
| MicrosoftWindowsPowerShellV2Root | OptionalFeature | Absent | metadata corrected (note); not present on this build |
| Internet-Explorer-Optional-amd64 | OptionalFeature | Absent | metadata corrected (note); not present on this build; low confidence |
| Clipchamp.Clipchamp | Appx | Installed 4.7.10220.0 | no automatic restore |
| Microsoft.Paint | Appx | Installed 11.2609.441.0 | no automatic restore |
| Microsoft.ScreenSketch | Appx | Installed 11.2610.26.0 | no automatic restore |
| Microsoft.WindowsCalculator | Appx | Installed 11.2607.0.0 | no automatic restore |
| Microsoft.WindowsNotepad | Appx | Installed 11.2609.11.0 | no automatic restore |
| Microsoft.Windows.Photos | Appx | Installed 2608.1401.21.0 | no automatic restore |
| Microsoft.ZuneMusic | Appx | Installed 11.2610.5.0 | identifier/payload corrected (was Microsoft.ZuneVideo); no automatic restore |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection\AllowTelemetry | Registry | AllowTelemetry=missing | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo\Enabled | Registry | Enabled=DWord:0 | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager | Registry | SubscribedContent-338387Enabled=missing | present; no change |
| HKCU\Software\Policies\Microsoft\Windows\CloudContent\DisableTailoredExperiencesWithDiagnosticData | Registry | DisableTailoredExperiencesWithDiagnosticData=missing | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\CDP\NearShareChannelUserAuthorized | Registry | NearShareChannelUserAuthorized=missing | present; no change |
| ms-settings:findmydevice | Manual | unmanaged | manual/unmanaged; low confidence |
| Microsoft.WindowsDiagnosticDataViewer | Appx | Absent | no automatic restore; not present on this build |
| HKCU\Software\Policies\Microsoft\Windows\System\PublishUserActivities | Registry | PublishUserActivities=missing (no key) | identifier/payload corrected (was HKCU\Software\Microsoft\Windows\CurrentVersion\CloudStore\...\PublishUserActivities) |
| HKCU\Software\Microsoft\Clipboard\EnableClipboardHistory | Registry | EnableClipboardHistory=missing | present; no change |
| Spooler | Service | Automatic, Running | present; no change |
| stisvc | Service | Manual, Stopped | present; no change |
| Fax | Service | Absent | metadata corrected (note); not present on this build |
| Universal Print | Manual | unmanaged | manual/unmanaged; low confidence |
| Mopria | Manual | unmanaged | manual/unmanaged; low confidence |
| Print.IPP~~~~0.0.1.0 | Capability | Absent | metadata corrected (note); not present on this build |
| Print.Fax.Scan~~~~0.0.1.0 | Capability | NotPresent | low confidence |
| WSearch | Service | Automatic, Running, delayed | present; no change |
| DiagTrack | Service | Automatic, Running | present; no change |
| MapsBroker | Service | Automatic, Stopped, delayed | present; no change |
| WerSvc | Service | Manual, Stopped | present; no change |
| RemoteRegistry | Service | Disabled, Stopped | present; no change |
| lfsvc | Service | Manual, Running | present; no change |
| WbioSrvc | Service | Manual, Stopped | metadata corrected (note) |
| \Microsoft\Windows\Customer Experience Improvement Program\Consolidator | ScheduledTask | Consolidator=Ready; UsbCeip=Ready | present; no change |
| \Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser Exp | ScheduledTask | Microsoft Compatibility Appraiser Exp=Ready | identifier/payload corrected (was \Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser) |
| \Microsoft\Windows\Autochk\Proxy | ScheduledTask | Proxy=Ready | present; no change |
| \Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector | ScheduledTask | Microsoft-Windows-DiskDiagnosticDataCollector=Ready | present; no change |
| \Microsoft\Windows\Maps\MapsUpdateTask | ScheduledTask | MapsUpdateTask=Disabled | present; no change |
| \Microsoft\Windows\Feedback\Siuf\DmClient | ScheduledTask | DmClient=Ready; DmClientOnScenarioDownload=Ready | present; no change |
| \Microsoft\Windows\Shell\FamilySafetyMonitor | ScheduledTask | FamilySafetyMonitor=Ready; FamilySafetyRefreshTask=Ready | present; no change |
| \Microsoft\Windows\Windows Defender\Windows Defender Cache Maintenance | ScheduledTask | Windows Defender Cache Maintenance=Ready | present; no change |
| \Microsoft\Windows\Windows Defender\Windows Defender Cleanup | ScheduledTask | Windows Defender Cleanup=Ready | present; no change |
| \Microsoft\Windows\Windows Defender\Windows Defender Scheduled Scan | ScheduledTask | Windows Defender Scheduled Scan=Ready | present; no change |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\DisableAIDataAnalysis | Registry | DisableAIDataAnalysis=missing (no key) | metadata corrected (confidence, name, note, side_effects) |
| MicrosoftWindows.Client.WebExperience | Appx | Installed 526.28801.60.0 | no automatic restore |
| MSTeams | Appx | Installed 26304.1215.5447.8183 | identifier/payload corrected (was MicrosoftTeams); no automatic restore |
| Microsoft.MicrosoftOfficeHub | Appx | Installed 19.2611.52011.0 | no automatic restore |
| HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\Start_IrisRecommendations | Registry | Start_IrisRecommendations=missing | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager\SubscribedContent-338388Enabled | Registry | SubscribedContent-338388Enabled=missing | present; no change |
| HKCU\Software\Policies\Microsoft\Windows\CloudContent\DisableWindowsSpotlightFeatures | Registry | DisableWindowsSpotlightFeatures=missing | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\SearchSettings\IsDynamicSearchBoxEnabled | Registry | IsDynamicSearchBoxEnabled=missing | present; no change |
| HKCU\Software\Policies\Microsoft\Windows\Explorer\DisableSearchBoxSuggestions | Registry | DisableSearchBoxSuggestions=missing (no key) | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\Lighting | Registry | AmbientLightingEnabled=missing (no key) | low confidence |
| Windows Studio Effects | Manual | unmanaged | manual/unmanaged; low confidence |
| DoSvc | Service | Automatic, Running, delayed | present; no change |
| C:\Windows\SoftwareDistribution\DeliveryOptimization | Script | unmanaged | no automatic restore |
| HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager | Registry | ShippedWithReserves=DWord:1 | present; no change |
| HKCU\Software\Microsoft\Windows\CurrentVersion\StorageSense | Registry | 01=DWord:1 | present; no change |
| compact.exe /CompactOS:query | Manual | unmanaged | manual/unmanaged |
| WinSxS Cleanup Policy | Manual | unmanaged | manual/unmanaged |
| HKCU\Software\Policies\Microsoft\Edge\StartupBoostEnabled | Registry | StartupBoostEnabled=missing (no key) | present; no change |
| HKCU\Software\Policies\Microsoft\Edge\BackgroundModeEnabled | Registry | BackgroundModeEnabled=missing (no key) | present; no change |
| edgeupdate | Service | Automatic, Stopped, delayed | present; no change |
| edgeupdatem | Service | Manual, Stopped, delayed | present; no change |
| MicrosoftEdgeElevationService | Service | Manual, Stopped | present; no change |
| Edge WebView2 Dependencies | None | unmanaged | metadata corrected (note); manual/unmanaged |
| HKCU\Software\Policies\Microsoft\Edge\HubsSidebarEnabled | Registry | HubsSidebarEnabled=missing (no key) | present; no change |
| HKCU\Software\Policies\Microsoft\Edge\EdgeShoppingAssistantEnabled | Registry | EdgeShoppingAssistantEnabled=missing (no key) | present; no change |
| HKCU\Software\Policies\Microsoft\Edge\EdgeCopilotEnabled | Registry | EdgeCopilotEnabled=missing (no key) | present; no change |
| HKLM\SYSTEM\CurrentControlSet\Control\CI\Policy\VerifiedAndReputablePolicyState | Registry | VerifiedAndReputablePolicyState=DWord:2 | present; no change |
| HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity | Registry | Enabled=missing (no key) | present; no change |
| HKLM\SYSTEM\CurrentControlSet\Control\DeviceGuard\EnableVirtualizationBasedSecurity | Registry | EnableVirtualizationBasedSecurity=missing | present; no change |
| HKLM\SYSTEM\CurrentControlSet\Control\LSA\LsaCfgFlags | Registry | LsaCfgFlags=missing | present; no change |
| HKLM\SYSTEM\CurrentControlSet\Control\Lsa\RunAsPPL | Registry | RunAsPPL=DWord:2 | present; no change |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\System\EnableSmartScreen | Registry | EnableSmartScreen=missing | present; no change |
| Microsoft.HEIFImageExtension | Appx | Installed 1.2.70.0 | metadata corrected (note); no automatic restore |
| Microsoft.HEVCVideoExtension | Appx | Installed 2.5.55.0 | metadata corrected (note); no automatic restore |
| Microsoft.AV1VideoExtension | Appx | Installed 2.0.35.0 | metadata corrected (note); no automatic restore |
| Microsoft.VP9VideoExtensions | Appx | Installed 1.2.48.0 | metadata corrected (note); no automatic restore |
| Microsoft.MPEG2VideoExtension | Appx | Installed 1.2.32.0 | metadata corrected (note); no automatic restore |
| SMB1Protocol | OptionalFeature | Disabled | present; no change |
| NetbiosOptions (per-adapter, netsh/WMI) | Script | unmanaged | no automatic restore |
| HKLM\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient\EnableMulticast | Registry | EnableMulticast=missing (no key) | present; no change |
| TelnetClient | OptionalFeature | Disabled | present; no change |
| TFTP | OptionalFeature | Disabled | present; no change |
| SNMP | OptionalFeature | Absent | metadata corrected (note); not present on this build |
| MSMQ-Server | OptionalFeature | Disabled | present; no change |
| SimpleTCP | OptionalFeature | Disabled | present; no change |
| IIS-WebServerRole | OptionalFeature | Disabled | present; no change |
| Windows Update | None | unmanaged | metadata corrected (note); manual/unmanaged |
| Microsoft Defender Platform | None | unmanaged | manual/unmanaged |
| BITS | None | unmanaged | metadata corrected (note); manual/unmanaged |
| RPC | None | unmanaged | metadata corrected (note); manual/unmanaged |
| Plug and Play | None | unmanaged | metadata corrected (note); manual/unmanaged |
| COM / DCOM | None | unmanaged | metadata corrected (note); manual/unmanaged |
| Cryptographic Services | None | unmanaged | metadata corrected (note); manual/unmanaged |
| Windows Installer | None | unmanaged | metadata corrected (note); manual/unmanaged |
| WebView2 Runtime | None | unmanaged | metadata corrected (note); manual/unmanaged |
| WSAIFabricSvc | Service | Automatic, Running | added after audit |
| Recall | OptionalFeature | DisabledWithPayloadRemoved | added after audit |
| \Microsoft\Windows\WindowsAI\Recall\PolicyConfiguration | ScheduledTask | PolicyConfiguration=Ready | added after audit |
| HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsAI\AllowRecallEnablement | Registry | AllowRecallEnablement=missing (no key) | added after audit |
| Printing-Foundation-InternetPrinting-Client | OptionalFeature | Enabled | added after audit |
