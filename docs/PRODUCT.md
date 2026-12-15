# BRT™ WinOptimizer architecture

## Configuration and execution

`components.json` is the input to Analyze and Apply. The GUI saves its selections to that same file. The reference profile is never loaded automatically. The three scripts import `WinOptimizer/WinOptimizer.psd1` and call the functions in `WinOptimizer.psm1`. Restore reads the journal independently of the profile.

A component has a stable `id`, a display name, an `automation` handler, an `action` and a handler-specific `payload`. The payload identifies the actual resource. Labels such as `confidence`, `reversible`, `side_effects` and `depends_on` are descriptive. The GUI uses rollback metadata to restrict bulk selection. The engine does not resolve dependencies, validate a complete schema or enforce a safety policy.

Preflight requires elevation. It warns on an unexpected OS caption or a build below 22000. Hardware checks are informational. They do not prevent operations on devices in use. The launcher and GUI workers use process-level execution policy bypass. Only run reviewed files from a protected directory.

### Analysis

Analyze writes differences, incomplete payloads and caught errors to `analyze_report.txt`, replacing the previous report. It skips `SKIP`, `-`, Manual and None entries. For `KEEP`, it can still compare installed packages, enabled features, existing tasks, configured service startup types and registry values with reference data. A difference does not authorize a change.

The shipped registry profile uses DWORDs. Analysis compares their kind and numeric value. A setter can skip an equal value of a different kind. Some failed reads appear as absent resources. DISM inventory is parsed from English text and cached per module instance. A missing resource, stale cache or pending restart can affect the result. Check the system independently before acting on unexpected drift.

### Application order and recovery

Apply processes the following phases in order and preserves profile order within each phase. It skips `KEEP`, `SKIP` and `-`. Manual and None have no phase. Treat custom action names as unsupported. In particular, any unskipped Script action can execute code.

| Phase | Applied operation | What Restore can attempt |
| --- | --- | --- |
| Appx | `REMOVE` uninstalls matching packages for all users. Provisioning is separate. | Skips the entry. No package archive is saved. |
| Service | `DISABLE` sets Disabled and attempts a forced stop. `CONFIGURE` sets the requested startup type. | Restores startup type only. Running state, delayed start and dependent services are outside the record. |
| OptionalFeature | `DISABLE` and `REMOVE` both request DISM disablement. | Re-enables a previously enabled feature. |
| Capability | `REMOVE` requests DISM removal. | Requests installation of a previously installed capability. |
| ScheduledTask | `DISABLE` disables a task. `REMOVE` unregisters it. | Re-enables an existing task previously enabled. No task XML or running instance is saved. |
| Registry | `CONFIGURE` and `DISABLE` write the payload value, which may be nonzero. `CLEAR` and `REMOVE` delete the value. | Writes the previous value and recorded kind or removes a newly added value. Created keys can remain. |
| Script | Runs the supplied PowerShell block as administrator. Analyze reports active scripts as pending without probing their effects. | No journal or inverse operation. Repetition can repeat side effects. |

HKCU is resolved through the console user's SID under HKEY_USERS. Restore skips a recorded SID mismatch. Older entries without a SID lack that protection. Avoid session changes and remote or multi-user scenarios. Registry reads can conflate access failures with missing values. Complex registry types are outside the validated profile.

### Journal and failure handling

`Write-AuditLog` appends one UTF-8 JSON object per detected change to `applied_changes.jsonl`. Fields are `automation`, `locator`, `before`, `after` and a UTC `timestamp`. Registry locators include the original value kind and, for HKCU, the resolved SID. Tasks and registry values are recorded separately. Other handlers generally record a summary, such as package presence. The reported after-state can be inferred from command success.

A component can fail midway. Completed earlier writes remain, and a process interruption or append failure can leave a gap. Apply normally continues after a caught component error. Restore reverses the lines, handles entries individually and can continue after errors. Neither command groups runs, checks current state against `after`, consumes entries or guarantees a complete exit status. Inspect errors and recheck affected resources.

### GUI boundaries

Search changes visibility only. General and Gaming Focus use exclusion patterns. Privacy matches text in IDs, names and notes. All bulk actions exclude Appx, scripts, Manual, None, entries without rollback metadata, task removal and IDs matching FamilySafety, WbioSrvc or SCardSvr. These rules still allow disruptive changes such as disabling WSL or removing OpenSSH Server. Individual choices can include operations excluded from presets. The Rollback column is a conservative hint.

The GUI waits for child processes and displays their captured output after completion. The fixed output filenames and the shared journal preclude concurrent use. The batch launcher's `net session` check can fail even in an elevated process. If elevation repeats, cancel and use the direct STA command in the [README](../README.md).
