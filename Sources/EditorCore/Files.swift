// File access lives in PreFiles so the iPad app can use it without the Mac-only parts of
// EditorCore (agents, tasks, FSEvents). Re-exported so Mac code sees one module.
@_exported import PreFiles
