/*
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* Flatpak says nothing while it downloads extra data, which is all there is to an image extension. It downloads in the
 * caller's own process, so the kernel's count of what this process's connections received is the progress. */
#include <dirent.h>
#include <linux/tcp.h>
#include <netinet/in.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/socket.h>

uint64_t oas_bytes_received(void) {
    uint64_t total = 0;
    DIR *fds = opendir("/proc/self/fd");
    struct dirent *entry;

    if (fds == NULL)
        return 0;
    while ((entry = readdir(fds)) != NULL) {
        struct tcp_info info;
        socklen_t length = sizeof info;
        int fd = atoi(entry->d_name);

        /* Anything that is not a TCP socket refuses the question */
        if (fd > 2 && getsockopt(fd, IPPROTO_TCP, TCP_INFO, &info, &length) == 0
            && length >= offsetof(struct tcp_info, tcpi_bytes_received) + sizeof info.tcpi_bytes_received)
            total += info.tcpi_bytes_received;
    }
    closedir(fds);
    return total;
}
