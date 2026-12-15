# BRT™ WinOptimizer

BRT™ WinOptimizer compares Windows 11 settings with a local JSON profile. A native WPF window and three Windows PowerShell scripts share the same module. You can inspect differences, apply selected changes and attempt to restore recorded values.

Unlike a one-pass debloat script, the tool separates the component list from the code that changes Windows. You can review the saved profile and run an audit before applying it. Embedded PowerShell scripts are an exception to this declarative model.

**Release status** — Validated on Windows 11 Pro 26H2 (build 26300.10253, 64-bit, ru-RU) with Windows PowerShell 5.1. The validation scope, remaining limitations and component audit are recorded in [docs/WINDOWS-VALIDATION.md](docs/WINDOWS-VALIDATION.md). Use a disposable VM for evaluation. Back up the machine and the profile independently before making changes. The journal cannot replace a backup.

## Requirements

- A [serviced Windows 11 Home or Pro release](https://learn.microsoft.com/en-us/lifecycle/products/windows-11-home-and-pro). No specific build is certified. Policies, packages and available features vary by edition and installation.
- Elevated 64-bit Windows PowerShell 5.1 (`powershell.exe`) for every entry point, including analysis. The GUI uses WPF in an STA session. The backend uses Windows modules, CIM/WMI and DISM. PowerShell 7 on Linux is useful for isolated tests only.
- An active local console user for HKCU operations. Use a trusted, writable local folder with restricted access. Run one instance at a time.

## Start with an audit

Extract the complete project. Review `components.json` and the scripts before elevation. The release profile sets all entries to `KEEP`. The identical `components.example.json` is a reference copy. Replacing the active profile with it resets selections only.

### GUI

Launch `Start-GUI.bat` and approve elevation, or run the following from an elevated prompt in the project directory if local execution policy permits it.

```powershell
powershell.exe -NoProfile -STA -File .\Start-GUI.ps1
```

1. **Analyze Saved Profile** reads the file on disk. It ignores unsaved checkbox changes.
2. Search by name, handler or note. Presets replace selections across the entire list, including filtered rows. **Select Eligible** excludes scripts, Appx, unmanaged rows, entries without rollback metadata and selected sensitive services and tasks. Presets use the same exclusions. Review every selection with the filter cleared.
3. **Apply Selected** overwrites `components.json` and launches Apply. Read the output and run another audit. The window waits for each command to finish.

### CLI

Run these commands separately from an elevated Windows PowerShell prompt at the project root.

```powershell
.\scripts\Analyze.ps1 -Verbose
Get-Content .\analyze_report.txt
.\scripts\Apply.ps1 -WhatIf
```

For example, in a disposable copy, change only the `Advertising ID` component from `KEEP` to `CONFIGURE`. Inspect its HKCU path and DWORD value, then repeat the preview. For `KEEP`, service startup types and registry values are still compared with the profile's reference values. Package, optional feature, capability and scheduled task presence is informative for `KEEP` because the tool has no supported action to restore those resources. Apply leaves `KEEP` entries alone. A preview lists requested actions without checking whether each setter would change anything.

To execute the reviewed profile and check the result, run each step in order.

```powershell
.\scripts\Apply.ps1
.\scripts\Analyze.ps1
```

## Restore

Inspect `applied_changes.jsonl` locally. Each Apply run creates its own journal session. `Restore.ps1 -ListSessions` shows the sessions and their operation counts. **Restore Full Log** and the default CLI restore process the **entire file**, newest operation first, across all sessions. To roll back only one Apply run, pass `-Session <id>`. Old single-record journal entries are read as the synthetic `legacy` session. Review the preview before deciding whether to execute Restore.

```powershell
.\scripts\Restore.ps1 -WhatIf
.\scripts\Restore.ps1 -ListSessions
.\scripts\Restore.ps1 -Session <session-id> -WhatIf
# Run only after reviewing the journal and current machine state.
.\scripts\Restore.ps1
```

Restore leaves both the journal and the saved profile in place. Replaying it can overwrite subsequent edits. Apply writes a durable **prepared** record before each journaled mutation and appends an **applied** or **failed** result record afterwards. If the process is interrupted between those two records, the operation remains incomplete; Restore checks the current state before attempting the inverse action. Appx removals are journaled with prepared and result records but have no automatic inverse; scripts are not journaled and cannot be restored. Journal write failure prevents the mutation that has not started yet, but a failure while writing the result record can leave an incomplete prepared record. There is no full snapshot, transaction, automatic rollback or conflict check.

Appx removal affects all users and may require manual reinstallation. Scripts can delete files or change network settings without a journal entry. Disabled services may stop dependents. Removed tasks cannot be recreated. Optional feature and capability operations may enter a pending state that requires a Windows restart before Restore can reverse them; reinstallation may also need Windows Update or installation media. An on-demand capability download can fail with access denied in a non-interactive remote session; run Restore from an elevated interactive desktop session or provide a source. Review the [handler and recovery details](docs/PRODUCT.md) before choosing components.

## Project

[Repository](https://github.com/root-keeper/BRT-WinOptimizer) · [Changes](CHANGELOG.md) · [Contributing and tests](CONTRIBUTING.md) · [Security](SECURITY.md)

Author and maintainer — ByReT (FqU). Released under the [MIT License](LICENSE).
