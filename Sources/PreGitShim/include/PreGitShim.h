#ifndef PRE_GIT_SHIM_H
#define PRE_GIT_SHIM_H

// The custom-transport API (EmbeddedGitSSH.swift), which git2.h leaves out.
#include <git2.h>
#include <git2/sys/errors.h>
#include <git2/sys/remote.h>
#include <git2/sys/transport.h>

// Swift cannot call the variadic git_libgit2_opts, so the options Pre sets go through here.

/// Flush object, index and ref writes to storage before renaming them into place.
int pre_git_set_fsync_gitdir(int enabled);

/// Where libgit2 looks for global, XDG or system configuration (`GIT_CONFIG_LEVEL_*`).
int pre_git_set_config_search_path(int level, const char *path);

/// Milliseconds to wait for a server connection, and for each read or write on it, before failing.
int pre_git_set_server_timeouts(int connect_ms, int io_ms);

#endif
