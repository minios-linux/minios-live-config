# MiniOS Live Config

## Overview

MiniOS system-configuration components derived from Debian `live-config`. Components run during late userspace on live boots and support systemd and sysvinit backends.

## Configuration

`boot=live` activates live-config. Components are selected with `live-config.components` or excluded with `live-config.nocomponents`. Configuration can come from:

- kernel parameters;
- `/etc/live/config.conf` and `/etc/live/config.conf.d/*.conf`;
- `minios/config.conf` and `minios/config.conf.d/*.conf` on the live medium.

Kernel parameters take precedence. Media configuration takes precedence over root-filesystem configuration. Persistent systems normally run each component once and record state under `/var/lib/live/config/`.

## MiniOS Features

- User, root, hostname, locale, timezone, keyboard, autologin, service, module, hook, and boot-log configuration
- Wired IPv4 policy through NetworkManager or ifupdown
- User-directory linking or bind mounting on the existing writable MiniOS data medium
- Sudo, PolicyKit, OpenSSH, XRDP, X11, password-hint, and screen-lock posture controls
- Systemd and sysvinit startup integration
- Machine-readable capability inventory at `/usr/share/minios/capabilities/minios-live-config.json`

`LIVE_SECURITY_PROFILE` is not a runtime option. Applications may offer profiles, but they must save the concrete settings enforced by this package.

## Module mode

Set `module-mode=simple|merged` at boot or use `LIVE_MODULE_MODE` in the
live-config configuration. The default is `simple`.

| Module package metadata | `simple` | `merged` |
| --- | --- | --- |
| Format 1 (`var/lib/dpkg/status.d/`) | Assemble writable dpkg status from the mounted modules and reconcile saved changes. | Same dpkg status assembly and reconciliation. |
| Legacy (`var/lib/dpkg/status`) | Use the full status already visible in the live filesystem. | Reconcile the modules' full status snapshots with saved changes. |

Dpkg status preparation runs before the live-config components. Separately,
in `merged` mode the `config-module-mode` component merges module users and
groups and starts rebuilding system caches.

## Network

`LIVE_NETWORK_METHOD` accepts `dhcp`, `static`, or `off`. Unset and `dhcp` preserve the image's existing network setup. Static and off modes select a wired interface explicitly or require exactly one eligible wired interface. `LIVE_NETWORK_BACKEND=auto` prefers NetworkManager and falls back to ifupdown. Successful one-time application is stamped at `/var/lib/live/config/network`.

## User Media

`LIVE_LINK_USER_DIRS` and `LIVE_BIND_USER_DIRS` are mutually exclusive. The default media-relative path is `/minios/userdata`. The component uses the existing `/run/initramfs/memory/data` mount and accepts only writable local block-backed FAT32, exFAT, or NTFS media. RAM, optical, network, overlay, read-only, unsupported filesystems, and all `toram` forms are rejected.

Managed directories are Desktop, Documents, Downloads, Music, Pictures, Public, Templates, and Videos. Paths and contents are validated; two populated trees are never merged automatically. Disabling the feature copies data back before removing managed links or mounts.

## Module User Groups

Modules that require supplementary groups for the live user can install `*.groups` files under `/usr/share/live/config/user-default-groups.d/`. Group names may be separated by whitespace; blank lines and `#` comments are ignored. The `user-groups` component adds existing declared groups to the live user after user creation. It runs idempotently on each live-config invocation so a module added to an existing persistent session can grant its required groups.

## Security

Unset posture settings preserve historical MiniOS behavior. Explicit settings are applied only when their component or package is present. `noroot` takes precedence over sudo and PolicyKit convenience settings. PolicyKit `disabled` removes the MiniOS passwordless rule; it is not a deny-all policy.

## Persistent-session caches

The early `minios-boot` helper owns the `LIVE_LOG_STORAGE`, `LIVE_APT_CACHE`, and
`LIVE_BROWSER_CACHE` policy (and `log-storage=`, `apt-cache=`,
`browser-cache=` boot parameters). It writes a validated browser marker only
after a durable `perch` activation. Component `1240-browser-cache` reads that
marker after the live user exists and redirects known native-browser cache
directories to a shared, bounded tmpfs. It does not remount a profile, the
whole home directory, or all of `~/.cache`.

The component leaves an existing Firefox enterprise policy untouched. When it
creates its own policy to disable Firefox disk caching, it records ownership so
returning to persistent mode removes only that policy. Custom browser cache
paths and sandboxed installations need independent handling. Normal boot
diagnostics are not redirected by this component.

See `live-config(7)` for all boot parameters and variables and `capabilities/README.md` for the capability schema.

## Development

### Module package state (format 1)

New package-bearing modules use decomposed `var/lib/dpkg/status.d/` metadata.
Rebuild the entire module chain when switching an image to format 1.
Updating live-config on an entirely legacy image does not require conversion.
The live loader rejects a chain that mixes the two formats. The running
system uses an ordinary writable status file; decomposition happens only
during module export.
The lightweight `minios-dpkg-state` binary package is built from this same source
and is usable on build hosts without installing a live-config backend. It is
required on format-1 images; legacy live boots do not need it.
See [the format](doc/dpkg-state.md) and [integration points](doc/dpkg-state-integration.md).

The dpkg merge helper is built from `src/minios-update-dpkg-merge.c` and installed
at `/usr/lib/live/minios-update-dpkg-merge`. It reconciles mounted-module state
with the full status database in persistent changes and the previous module-only
baseline. The helper holds dpkg's locks while the frontend publishes the
reconciled files.

Building requires a C11 compiler, pkg-config and GLib development headers.
`make test` also requires Bats and jq and runs shell regression suites alongside
syntax and capabilities validation. The native helper tests require only standard
shell utilities. `make test-sanitize` runs them with ASan and UBSan.

```bash
make test
make test-sanitize
make install DESTDIR=/tmp/minios-live-config
make -C manpages build
```

## License

GPL-3.0+
