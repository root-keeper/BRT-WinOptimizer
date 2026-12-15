# BRT™ WinOptimizer

BRT™ WinOptimizer compares Windows 11 settings with a local JSON profile. A native WPF window and three Windows PowerShell scripts share the same module. You can inspect differences, apply selected changes and attempt to restore recorded values.

Unlike a one-pass debloat script, the tool separates the component list from the code that changes Windows. You can review the saved profile and run an audit before applying it. Embedded PowerShell scripts are an exception to this declarative model.

**Release status** — This revision has no Windows integration results. Use a disposable VM for evaluation. Back up the machine and the profile independently before making changes. The journal cannot replace a backup.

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

For example, in a disposable copy, change only the `Advertising ID` component from `KEEP` to `CONFIGURE`. Inspect its HKCU path and DWORD value, then repeat the preview. A drift report can include differences for `KEEP` entries. Apply leaves those entries alone. A preview lists requested actions without checking whether each setter would change anything.

To execute the reviewed profile and check the result, run each step in order.

```powershell
.\scripts\Apply.ps1
.\scripts\Analyze.ps1
```

## Restore

Inspect `applied_changes.jsonl` locally. **Restore Full Log** and the CLI process the **entire file**, newest record first, across all runs. Review the preview before deciding whether to execute Restore.

```powershell
.\scripts\Restore.ps1 -WhatIf
# Run only after reviewing the journal and current machine state.
.\scripts\Restore.ps1
```

Restore leaves both the journal and the saved profile in place. Replaying it can overwrite subsequent edits. Apply records selected before/after values **after** individual operations. A failure may leave partial or unrecorded changes. There is no full snapshot, automatic rollback or conflict check.

Appx removal affects all users and may require manual reinstallation. Scripts can delete files or change network settings without a journal entry. Disabled services may stop dependents. Removed tasks cannot be recreated. Servicing operations may need installation media, network access or a reboot. Review the [handler and recovery details](docs/PRODUCT.md) before choosing components.

## Project

[Repository](https://github.com/root-keeper/BRT-WinOptimizer) · [Changes](CHANGELOG.md) · [Contributing and tests](CONTRIBUTING.md) · [Security](SECURITY.md)

Author and maintainer — ByReT (FqU). Released under the [MIT License](LICENSE).
