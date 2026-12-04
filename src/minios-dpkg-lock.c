/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#include "minios-dpkg-lock.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static _Noreturn void lock_error(const char *program, const char *operation, const char *path) {
    fprintf(stderr, "%s: %s %s: %s\n", program, operation, path, strerror(errno));
    exit(1);
}

static int open_database(const char *program, const char *root) {
    int db = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (db < 0) lock_error(program, "cannot open root", root);
    const char *parts[] = {"var", "lib", "dpkg"};
    for (size_t i = 0; i < sizeof parts / sizeof parts[0]; i++) {
        int next = openat(db, parts[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (next < 0) lock_error(program, "cannot open dpkg directory under", root);
        close(db);
        db = next;
    }

    return db;
}

static int inherited_lock(int db, const char *name, const char *variable) {
    const char *value = getenv(variable);
    if (!value || strspn(value, "0123456789") != strlen(value)) return -1;
    errno = 0;
    long fd = strtol(value, NULL, 10);
    if (errno || fd < 64 || fd > INT_MAX) return -1;
    struct stat expected, actual;
    if (fstatat(db, name, &expected, AT_SYMLINK_NOFOLLOW) || fstat((int)fd, &actual) ||
        !S_ISREG(expected.st_mode) || actual.st_dev != expected.st_dev ||
        actual.st_ino != expected.st_ino) return -1;
    return (int)fd;
}

static void acquire_lock(const char *program, int db, const char *name,
                         const char *variable, bool inherited_only) {
    int held = inherited_lock(db, name, variable);
    if (held < 0) {
        if (inherited_only) {
            errno = EBADF;
            lock_error(program, "missing or invalid inherited dpkg lock", name);
        }
        int fd = openat(db, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0660);
        if (fd < 0) lock_error(program, "cannot open dpkg lock", name);
        struct stat st;
        if (fstat(fd, &st)) lock_error(program, "cannot inspect dpkg lock", name);
        if (!S_ISREG(st.st_mode)) {
            errno = EINVAL;
            lock_error(program, "not a regular dpkg lock", name);
        }
        held = fcntl(fd, F_DUPFD, 64);
        if (held < 0) lock_error(program, "cannot retain dpkg lock", name);
        close(fd);
    }

    /* This also verifies ownership of an inherited descriptor. The same OFD
     * can lock again, but an independent open conflicts with an active lock.
     * If there was no lock yet, the inherited OFD now holds it for the shell. */
    struct flock lock = {.l_type = F_WRLCK, .l_whence = SEEK_SET};
    if (fcntl(held, F_OFD_SETLK, &lock)) {
        if (errno == EAGAIN || errno == EACCES)
            lock_error(program, "dpkg database is busy:", name);
        lock_error(program, "cannot acquire dpkg lock", name);
    }
    if (inherited_only) return;
    char descriptor[32];
    snprintf(descriptor, sizeof descriptor, "%d", held);
    if (setenv(variable, descriptor, 1))
        lock_error(program, "cannot export dpkg lock descriptor", name);
}

static void lock_database(const char *program, const char *root, bool inherited_only) {
    int db = open_database(program, root);
    acquire_lock(program, db, "lock-frontend", "MINIOS_DPKG_FRONTEND_FD", inherited_only);
    acquire_lock(program, db, "lock", "MINIOS_DPKG_DB_FD", inherited_only);
    close(db);
}

_Noreturn void minios_dpkg_locked(const char *program, const char *root, char **command) {
    lock_database(program, root, false);
    execvp(command[0], command);
    lock_error(program, "cannot execute", command[0]);
}

void minios_dpkg_check_locks(const char *program, const char *root) {
    lock_database(program, root, true);
}
