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

The checks parse scripts and embedded blocks, read XAML as XML, compare profiles, exercise bulk selection, and run synthetic reports and journal previews in a temporary directory. Only test copies omit the administrator directive. The harness substitutes probes and setters for the fixture. It never loads WPF or performs a real restore.

## Windows release checks

Use a disposable local VM with a checkpoint, a dedicated account and no production data. Record edition, build, architecture, PowerShell version, locale and results. Repeat for each edition and build claimed in release notes.

1. Run isolated checks first. Confirm the CLI rejects a non-elevated process. Test UAC cancellation, the batch launcher and direct STA launch from a path with spaces. Verify text, scaling, keyboard navigation, search and hidden selections.
2. With the original profile, audit and preview Apply. Expect no requested mutations or new journal entries. Compare several reported values with independent Windows tools. Check that unsaved GUI edits do not affect Analyze.
3. In a separate VM copy use a profile containing only the fixture below. Confirm the test key is absent before starting. Check the preview, apply once, inspect the DWORD and one journal line, then audit and apply again. Expect no additional record. Preview Restore, execute it and verify that the value is absent. The key may remain.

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

4. Revert the checkpoint between scenarios. Test an existing DWORD, a second change to the same value, SID mismatch, a malformed journal line, an unwritable journal and an interrupted multi-value change. Compare actual state and journal coverage after each failure.
5. In separate snapshots test a disposable service, a test task, a removable test Appx package across users and optional servicing with a known recovery source. Verify failures, pending reboots and recovery independently. Do not exercise presets on a working machine.
6. Revert the VM. Report skipped checks and unexpected effects. Never publish raw journals, reports or account identifiers.
