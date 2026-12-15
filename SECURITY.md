# Security

BRT™ WinOptimizer runs with administrator privileges. Treat the entire project folder, configuration and restore journal as trusted inputs. A profile can contain executable PowerShell. A modified journal can redirect privileged writes.

Use a protected local copy. Do not run from a shared writable folder or replay a journal supplied by another user. Keep backups outside the project. Journals and reports can include SIDs, registry data, task names and local paths. A prepared journal record without a result is a potentially privileged restore instruction left by an interrupted run; review it before replaying it.

If a vulnerability is suspected, use **Report a vulnerability** in the [repository security area](https://github.com/root-keeper/BRT-WinOptimizer/security) when available. Otherwise open an issue requesting a private contact channel without disclosing sensitive details. Share the affected revision, Windows build, impact and a minimal sanitized reproduction privately with ByReT (FqU).
