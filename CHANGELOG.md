# Changelog

## 1.0.1

- Added write-ahead journal records: a durable prepared record before each journaled mutation and an applied or failed result record afterwards. Records use session and operation ids, incomplete operations are recoverable, and legacy single-record journals are still read as the legacy session.
- Restore now supports -ListSessions and -Session for selective rollback, checks the current state before restoring, and both Apply and Restore return exit code 1 when errors remain. Analyze returns exit code 1 when components report errors.
- Corrected component identifiers for Microsoft Copilot, Microsoft Teams, Media Player and the Compatibility Appraiser task. Removed retired Xbox Console Companion, the unconfirmed NFC policy and Recall placeholders. Added Windows AI Fabric Service, the Recall optional feature, Recall policy/task and Recall availability policy, and the IPP printing optional feature with matching notes.
- Changed KEEP drift semantics: package, optional feature, capability and scheduled task presence is informational for KEEP because no supported action can restore those resources. Registry setters now compare value kind as well as value.
- The GUI runs Analyze, Apply and Restore asynchronously, reports progress, shows child exit codes, stops running workers when the window closes and warns about selected actions with no automatic rollback.
- Added extended isolated checks, a reproducible Windows CLI validation harness and an interactive GUI acceptance driver. Recorded Windows 11 Pro 26H2 validation scope and limitations in docs/WINDOWS-VALIDATION.md.

## Unreleased

- Adopted the BRT™ WinOptimizer name and English interface. Retained the module identity, commands, profile paths and journal format.
- Corrected drift checks for disabled services, queued tasks and DWORD values. Unknown analysis handlers now produce errors.
- Kept task logging separate from common handler output, isolated DISM console output and surfaced journal write failures. Restore now handles a single line and reports missing task definitions.
- Limited bulk selections, preserved saved actions and made unsupported rollback cases visible. Moved unresolved language templates and the additional OCR language script to manual handling.
- Clarified the scope of Analyze and Restore. The GUI displays both output streams and no longer leaves worker output files behind.
- Added isolated PowerShell checks and a Windows validation procedure.

## 1.0.0

Original release with the PowerShell module, WPF interface, component profiles and Analyze, Apply and Restore scripts.
