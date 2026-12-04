/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef MINIOS_DPKG_LOCK_H
#define MINIOS_DPKG_LOCK_H

_Noreturn void minios_dpkg_locked(const char *program, const char *root, char **command);
void minios_dpkg_check_locks(const char *program, const char *root);

#endif
