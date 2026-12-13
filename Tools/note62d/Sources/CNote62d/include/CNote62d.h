#ifndef CNOTE62D_H
#define CNOTE62D_H

#include <spawn.h>

/// A pipe whose both ends are close-on-exec from the start (`pipe2` where there is one), so a process started at the
/// same moment on another thread cannot inherit them. Returns 0, or -1 with `errno` set.
int n62_pipe_cloexec(int descriptors[2]);

/// Adds to the file actions "close every descriptor from `lowest` up" (`posix_spawn_file_actions_addclosefrom_np`
/// of glibc 2.34 and newer; on older Linux one close action for every descriptor that is open now). Returns 0, or an
/// error number. On systems that close by default (Darwin) it does nothing and returns 0.
int n62_spawn_closefrom(posix_spawn_file_actions_t *actions, int lowest);

#endif
