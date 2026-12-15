# Contributing to BRT™ WinOptimizer

Keep public text in English. For a profile change, identify the affected Windows resource, the intended action, side effects, scope and recovery procedure. Update both JSON files together, keep release actions at `KEEP` and preserve existing IDs. Preserve UTF-8 BOMs for Windows PowerShell 5.1. Keep generated reports and local profiles out of patches.

## Isolated checks

Run from a clean checkout in a non-elevated shell. Review the source first. The harness executes project code, including extracted GUI logic. It is not a security sandbox.

```powershell
# PowerShell 7
pwsh -NoProfile -File ./tests/Check.ps1
# Windows PowerShell 5.1
powershell.exe -NoProfile -File .\tests\Check.ps1
```

The checks parse scripts and embedded blocks, read XAML as XML, compare profiles, exercise bulk selection, and run isolated Analyze/Apply/Restore scenarios in temporary copies. The synthetic scenarios cover write-ahead prepared and result records, session separation, selective restore, legacy journals, incomplete operations, failed mutations and journal write failures. Only test copies omit the administrator directive. The harness substitutes probes and setters for the fixture. It never loads WPF or performs a real restore.

## Windows release checks

Use a disposable local VM with a checkpoint, a dedicated account and no production data. Record edition, build, architecture, PowerShell version, locale and results. Repeat for each edition and build claimed in release notes.

1. Run isolated checks first. Confirm the CLI rejects a non-elevated process. Test UAC cancellation, the batch launcher and direct STA launch from a path with spaces. Verify text, scaling, keyboard navigation, search and hidden selections.
2. With the original profile, audit and preview Apply. Expect no requested mutations or new journal entries. Compare several reported values with independent Windows tools. Check that unsaved GUI edits do not affect Analyze.
3. In a separate VM copy use a profile containing only the fixture below. Confirm the test key is absent before starting. Check the preview, apply once, inspect the DWORD, prepared/result records and session id, then audit and apply again. Expect no additional records. Preview Restore, run it and verify that the value is absent. The key may remain.

```json
{
  "components": [{
    "id": "brt-fixture",
    "name": "Disposable DWORD",
    "automation": "Registry",
    "action": "CONFIGURE",
    "reversible": true,
    "note": "VM test only",
    "payload": {
      "values": [{"hive":"HKCU","path":"Software\\BRTWinOptimizerTest","name":"Probe","type":"REG_DWORD","value":1}]
    }
  }]
}
```

4. Run `tests/WindowsValidation.ps1` from an elevated Windows PowerShell prompt on a fresh checkpoint. It creates a fresh temporary project copy for every scenario, verifies real state with independent registry, service, task, DISM and Appx providers, and writes results to a text file. Use `-SkipCapability` or `-SkipOptionalFeature` when those servicing scenarios need a separate snapshot. Optional feature and capability operations can leave a pending state that requires a restart before Restore can run again; capability reinstallation also needs access to an installation source or Windows Update. `-IncludeAppx` removes a preinstalled package and demonstrates that Restore cannot recreate it; run it only on a checkpointed disposable VM and revert the snapshot afterwards.
5. Run `tests/GuiAcceptance.ps1` from an elevated interactive Task Scheduler task (`/IT /RL HIGHEST`) in the logged-on user session. It launches the real WPF window, drives it with UI Automation, captures screenshots, checks the Apply warning and performs Apply and Restore against a disposable test profile. Review the screenshots; automated inspection does not replace visual review of layout, scaling and keyboard navigation.
6. In separate snapshots test a removable test Appx package across users and optional servicing with a known recovery source. Verify failures, pending reboots and recovery independently. Do not exercise presets on a working machine.
7. Revert the checkpoint between scenarios that remove packages or change servicing state. Revert the VM when finished. Report skipped checks and unexpected effects. Never publish raw journals, reports or account identifiers.
