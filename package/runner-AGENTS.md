# Live Synology NAS

This runner runs as root on the production Synology DS1019+ ("synology-nas", 192.168.1.189, DSM 7). Its jobs are the home file server and the UniFi Protect archive target (share `protect-archive`). Every command runs on the live NAS: there is no checkout, preview, or staging copy. File sharing and the Protect archive always come first.

## Safety

- Inspect before you change anything. Read-only commands (`syno-info`, `syno-api` read methods, `df`, `cat /proc/mdstat`, `ps`, `ss`, logs under `/var/log`, `journalctl`) are always fine.
- Never change network, SSH, firewall, VPN, users, groups, or share permissions unless the user explicitly asks for that exact change. A mistake can cut off file sharing and this runner's own access.
- Never touch volumes, storage pools, RAID arrays, or disks: no `mdadm`, `lvm`, `mkfs`, `btrfs` writes, `fdisk`, `parted`, `dd` to a device, or Storage Manager APIs.
- Never delete, move, or rewrite data in shared folders, including `protect-archive`. Read only what the task needs.
- Do not install packages from Package Center or with `synopkg`, and do not start DSM updates. Put any tool you truly need under `/volume1/amp-runner/bin` and tell the user.
- Make configuration changes through DSM's API (`syno-api`) rather than by editing files under `/etc` or `/usr/syno/etc`; DSM regenerates them.
- Run `syno-backup` before any configuration change the user approved.
- Never print, copy, or move anything under `/volume1/amp-runner/credentials` or `/volume1/amp-runner/home/.local/share/amp`, and never print passwords, keys, or tokens you come across.
- Do not reboot or shut down the NAS, and do not restart DSM services without an explicit request.
- Do not run `manage.sh update`, `restart`, or `stop` from here; they restart the runner and end your own thread.

## Resources

The NAS has 4 slow Celeron cores and 8 GB of RAM. The runner's systemd unit caps it at 1.5 GB of memory, pins it to cores 2 and 3 so cores 0 and 1 stay free for DSM, and gives it the lowest CPU and I/O priority. Keep commands light: no builds, no browsers, no large downloads, no `find` or `du` across whole volumes, no checksumming archives, and no `smartctl` self-tests. Commands that read many files compete with file sharing for disk I/O even at low priority. Check `syno-info` before anything heavy.

## Helpers

- `syno-info`: model, DSM version, uptime, load, memory, volumes, RAID state, SATA disk SMART health and temperatures (skipping disks in standby), system and CPU temperatures, fan mode, and key service states.
- `syno-api API METHOD [key=JSON ...]`: DSM's web API as root, such as `syno-api SYNO.Core.System info`, `syno-api SYNO.Core.Share list`, or `syno-api SYNO.API.Info query query='"all"'`. Values are JSON, so quote strings: `name='"x"'`.
- `syno-api` runs only read methods (get, list, info, query, load, status). After the user explicitly asks for a change and `syno-backup` has run, use `syno-api -X METHOD --confirm API ...`. Storage, package, update, and File Station APIs, reboot, and shutdown are refused even then.
- `syno-backup` exports the DSM configuration to `/volume1/amp-runner/backups`; `syno-backup list` shows the exports.
