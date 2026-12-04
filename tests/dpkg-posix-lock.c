/* SPDX-License-Identifier: GPL-3.0-or-later */
#define _POSIX_C_SOURCE 200809L
#define _FILE_OFFSET_BITS 64
#include <fcntl.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int fd = open(argv[1], O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    struct flock lock = {.l_type = F_WRLCK, .l_whence = SEEK_SET};
    if (fd < 0 || fcntl(fd, F_SETLK, &lock) < 0) {
        perror("POSIX test lock");
        return 2;
    }

    /* A separate process tries to acquire an OFD lock while the parent
     * retains a real POSIX lock, as dpkg does. */
    pid_t child = fork();
    if (child < 0) return 2;
    if (!child) {
        execvp(argv[2], argv + 2);
        perror(argv[2]);
        _exit(2);
    }
    int status;
    if (waitpid(child, &status, 0) < 0 || !WIFEXITED(status)) return 2;
    return WEXITSTATUS(status);
}
