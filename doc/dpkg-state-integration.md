# Module status integration contract

| Producer / consumer | Responsibility |
| --- | --- |
| minios-live build-live | Export core through a private overlay against an empty baseline; preserve mutable core status |
| minios-live build-modules | Prepare full build status from selected lower modules, retain initial baseline, pack unmounted upper before compression |
| Kernel runtime module | No /var/lib/dpkg; installer metadata under usr/share/minios/kernel-dpkg is a separate format |
| apt2sb / script2sb / chroot2sb | Prepare selected lower chain before package operations; savechanges exports private stage |
| savechanges module export | Pack captured status against its captured build/module baseline |
| Persistence changes.sb | Preserve complete status and runtime baseline; never pack |
| dir2sb | Require already prepared module metadata; refuse raw status without an explicit preceding pack operation |
| Store / Module Manager | Delegate to minios-tools, with no separate status implementation |
| Image Builder | Delegates captures to savechanges; raw customization overlays must not contain monolithic status |
| live-config | Before boot components run, assemble format-1 status and reconcile it with writable status and the previous baseline in both modes. With legacy modules, use the effective full status in `simple` or reconcile full module snapshots in `merged`. |
| Installer BundleOverlay | Materialize a clean status from the selected module roots before native-install preflight and copy, including the copy fallback |
| sb activation | Refresh full runtime status after branch changes |

New builds require the entire package-bearing chain in format 1. An in-place
live-config upgrade can still boot an entirely legacy chain in simple or
merged mode without installing `minios-dpkg-state`. Boot rejects mixed
package metadata, and module export still uses format 1.
The `config-module-mode` component's `merged` behavior (merging module users
and groups and starting cache updates) is independent of dpkg status preparation.

Install `minios-dpkg-state` on build hosts and explicitly include it in the
core package list for a format-1 image.
An APT rule shipped by live-config protects an already installed
`minios-dpkg-state` from autoremove, including on upgraded format-1 systems.
The package also suggests the helper so APT's default resolver keeps it in a
combined upgrade and autoremove before the rule is installed. APT does not
install suggestions by default, and explicit removal remains possible.
Kernel installer records remain independent and must not be converted into
this format. Native installation from module roots materializes its own clean
full status, without session changes.
