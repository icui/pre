#include "PreGitShim.h"
#include <git2.h>

int pre_git_set_fsync_gitdir(int enabled) {
    return git_libgit2_opts(GIT_OPT_ENABLE_FSYNC_GITDIR, enabled);
}

int pre_git_set_config_search_path(int level, const char *path) {
    return git_libgit2_opts(GIT_OPT_SET_SEARCH_PATH, level, path);
}

int pre_git_set_server_timeouts(int connect_ms, int io_ms) {
    int error = git_libgit2_opts(GIT_OPT_SET_SERVER_CONNECT_TIMEOUT, connect_ms);
    return error < 0 ? error : git_libgit2_opts(GIT_OPT_SET_SERVER_TIMEOUT, io_ms);
}
