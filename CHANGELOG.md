# Changelog

## Unreleased

- Adopted the BRT™ WinOptimizer name and English interface. Retained the module identity, commands, profile paths and journal format.
- Corrected drift checks for disabled services, queued tasks and DWORD values. Unknown analysis handlers now produce errors.
- Kept task logging separate from common handler output, isolated DISM console output and surfaced journal write failures. Restore now handles a single line and reports missing task definitions.
- Limited bulk selections, preserved saved actions and made unsupported rollback cases visible. Moved unresolved language templates and the additional OCR language script to manual handling.
- Clarified the scope of Analyze and Restore. The GUI displays both output streams and removes only its two worker output files.
- Added isolated PowerShell checks and a Windows validation procedure.

## 1.0.0

Original release with the PowerShell module, WPF interface, component profiles and Analyze, Apply and Restore scripts.
