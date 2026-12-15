# BRT™ WinOptimizer architecture

## Configuration and execution

`components.json` is the input to Analyze and Apply. The GUI saves its selections to that same file. The reference profile is never loaded automatically. The three scripts import `WinOptimizer/WinOptimizer.psd1` and call the functions in `WinOptimizer.psm1`. Restore reads the journal independently of the profile.

A component has a stable `id`, a display name, an `automation` handler, an `action` and a handler-specific `payload`. The payload identifies the actual resource. Labels such as `confidence`, `reversible`, `side_effects` and `depends_on` are descriptive. The GUI uses rollback metadata to restrict bulk selection. The engine does not resolve dependencies, validate a complete schema or enforce a safety policy.

Preflight requires elevation. It warns on an unexpected OS caption or a build below 22000. Hardware checks are informational. They do not prevent operations on devices in use. The launcher and GUI workers use process-level execution policy bypass. Only run reviewed files from a protected directory.

### Analysis

Analyze writes differences, incomplete payloads and caught errors to `analyze_report.txt`, replacing the previous report. It skips `SKIP`, `-`, Manual and None entries. For `KEEP`, service startup types and registry values are still compared with the profile's reference values. Package, optional feature, capability and scheduled task presence is informative for `KEEP` because the tool has no supported action to install, enable or recreate those resources. A difference does not authorize a change.

The shipped registry profile uses DWORDs. Analysis compares their kind and numeric value. Registry setters compare both value and kind and rewrite a value when the kind differs. Some failed reads appear as absent resources. DISM inventory is parsed from English text and cached per module instance; setters force a fresh query when they record the result. A missing resource, stale cache or pending restart can affect the result. Check the system independently before acting on unexpected drift.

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

`applied_changes.jsonl` is append-only UTF-8 JSON Lines. New records use schema 2 and are written in pairs. A `prepared` record with the before state, planned after state and resource locator is flushed before a mutation starts. After the handler returns, an `applied` or `failed` `result` record with the same `operation_id` is appended. Every operation belongs to a `session` created for one Apply run; Appx and service mutations inside one component are separate operations. A `prepared` record without a result is an incomplete operation. Legacy single-record entries without an `event` field are still read as operations in the synthetic `legacy` session. Registry locators include the original value kind and, for HKCU, the resolved SID. Tasks and registry values are recorded separately.

Restore groups records by `operation_id` and replays operations newest first. `-ListSessions` lists the sessions and their operation counts. `-Session <id>` limits restore to one Apply run; the default remains full-journal replay. Before an inverse action, Restore compares the current resource with the recorded before state and skips the operation when the resource is already there. This check is best effort: an unreadable or concurrently changed resource can still be overwritten, and restore does not check the recorded after state. Appx, Script and Manual entries have no inverse operation. Appx removals are journaled with prepared and result records; Script and Manual actions are not journaled.

Journal writes use a file stream with an explicit flush. If the prepared record cannot be written, the handler is not called. If the result record cannot be written after a successful mutation, the prepared record remains, the component is reported as failed and the journal is left for inspection. Apply prints a summary and exits with code 1 when any component operation fails. Restore also exits with code 1 when any journal operation fails. Restore does not delete, consume or mark journal records, so replaying the same entries can overwrite later edits.

The prepared/result pair narrows the crash window but does not make Apply transactional across Windows providers. Registry writes, service configuration, task state, DISM features and capabilities, and Appx package removal are separate operations with their own failure modes. Multi-value registry components and multi-path task components are journaled per value or per path, so an interruption can leave some operations applied and others incomplete. A service restore restores startup type only; running state, delayed start and dependent services are outside the record. Optional feature and capability restore may need installation media or network access and can require a restart. On-demand capability downloads can be denied in a non-interactive remote session; run Restore from an elevated interactive desktop session or provide a source. Inspect errors and recheck affected resources independently.

### GUI boundaries

Search changes visibility only. General and Gaming Focus use exclusion patterns. Privacy matches text in IDs, names and notes. All bulk actions exclude Appx, scripts, Manual, None, entries without rollback metadata, task removal and IDs matching FamilySafety, WbioSrvc or SCardSvr. These rules still allow disruptive changes such as disabling WSL or removing OpenSSH Server. Individual choices can include operations excluded from presets. The Rollback column is a conservative hint.

The GUI starts each worker as a child PowerShell process, captures both output streams asynchronously and polls the process with a WPF `DispatcherTimer`. Analyze, Apply and Restore buttons are disabled while the worker runs, the status line shows elapsed time and the child output and exit code are displayed when the process exits. Closing the window with a running worker asks for confirmation and stops the child process. The shared journal precludes concurrent workers. The batch launcher's `net session` check can fail even in an elevated process. If elevation repeats, cancel and use the direct STA command in the [README](../README.md).
