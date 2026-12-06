# synology-amp-runner

Runs an [Amp](https://ampcode.com) runner directly on a Synology NAS (built for the DS1019+ on DSM 7.4), so agents get root access to inspect and look after it. Everything lives under `/volume1/amp-runner`. It is a port of [udm-amp-runner](https://github.com/lox/udm-amp-runner) and keeps its shape and safety model. The NAS's real jobs, file sharing and the UniFi Protect archive (`protect-archive`), always win.

## Security model

- Amp connects outbound to Amp's service; the runner opens no ports.
- Credentials live in `/volume1/amp-runner/credentials` (root only, `0700` directory, `0600` files). `manage.sh credential set` reads them from stdin, so they never appear in shell history or process arguments.
- At start, `run.sh` writes the Amp token to Amp's private profile (`home/.local/share/amp/secrets.json`) and unsets `AMP_API_KEY`, so agent shell commands do not inherit it.
- `syno-api` calls DSM's web API through `/usr/syno/bin/synowebapi --exec` as root, so no DSM password is stored. It runs only read methods unless given `-X METHOD --confirm`, and refuses storage, package, DSM update, File Station, reboot, and shutdown calls even then.
- The runner remains a trusted root process, not a sandbox: an agent can still read the credential files or run any command. The default [`AGENTS.md`](package/runner-AGENTS.md) tells agents not to, and not to touch network, SSH, firewall, users, permissions, volumes, storage pools, data, Package Center, or DSM updates without an explicit request.
- Remote-control terminal access is off by default (`AMP_REMOTE_CONTROL_TERMINAL` in `amp-runner-env`).

## Resource limits

DSM 7 on the DS1019+ runs kernel 4.4 with cgroup v1 and systemd 219, which lack the gateway's `MemoryHigh`, `MemorySwapMax`, `CPUWeight`, `IOWeight`, `TasksMax`, and `OOMPolicy`. `amp-runner.service` uses the cgroup v1 equivalents:

| Gateway | DSM |
| --- | --- |
| `MemoryHigh=1G` | `memory.soft_limit_in_bytes` = 1 GiB, which `run.sh` writes to the unit's cgroup itself |
| `MemoryMax=1536M` | `MemoryLimit=1536M` |
| `CPUWeight=20` | `CPUShares=205` (a fifth of the default 1024), plus `CPUAffinity=2 3`, which keeps cores 0 and 1 free for DSM. The kernel has no CFS bandwidth control, so `CPUQuota` would not be enforced |
| `IOWeight=20` | None: the kernel's blkio controller has no weights, so `BlockIOWeight` would not be enforced. The best-effort I/O priority 7 below does work, with DSM's cfq scheduler |
| `Nice=10`, best-effort I/O priority 7, `OOMScoreAdjust=800` | Same |
| `OOMPolicy=continue` | systemd 219's behaviour: killing an agent command does not stop the unit |

## Persistence

The Amp CLI, settings, credentials, and helpers are on `/volume1`, which DSM updates keep. `manage.sh` copies `amp-runner.service` into `/etc/systemd/system` as a regular file. DSM updates can reset `/etc`, so `manage.sh install` also adds a Task Scheduler boot-up task, `amp-runner on-boot`, which runs `manage.sh on-boot` as root at every boot to put the unit back and start the runner. It shows in Control Panel > Task Scheduler. If the API call that creates it fails, `install` says so and prints the steps to add it by hand.

## Install

You need SSH only for the install. With your own admin account:

1. In DSM, open Control Panel > Terminal & SNMP, tick **Enable SSH service**, and click Apply.
2. From your computer, SSH in with your admin account and install the latest [release](https://github.com/lox/synology-amp-runner/releases) as root:

   ```sh
   ssh your-admin@192.168.1.189
   curl -fsSL https://raw.githubusercontent.com/lox/synology-amp-runner/main/install.sh | sudo sh
   ```

   sudo asks for your admin password. Pass a tag (`sudo sh -s v0.1.0`), a package URL, or a local `synology-amp-runner.tgz` path to install another one. Running it again upgrades in place: it keeps your `amp-runner-env`, appends settings that new releases add, and restarts the runner.
3. Set the Amp access token and start the runner:

   ```sh
   sudo /volume1/amp-runner/manage.sh credential set amp-api-key
   sudo /volume1/amp-runner/manage.sh start
   sudo /volume1/amp-runner/manage.sh status
   ```
4. Check Control Panel > Task Scheduler lists `amp-runner on-boot` (Boot-up, root, enabled).
5. Untick **Enable SSH service** again and click Apply. Later updates and changes can go through an Amp thread on the runner, or by turning SSH on again.

The runner appears in Amp as `wandi-nas` (`RUNNER_ID`) and starts threads in `/volume1/amp-runner/workspace`, where it installs the default [`AGENTS.md`](package/runner-AGENTS.md) on first start. It installs the Amp CLI on first start with Amp's official installer, confined to `/volume1/amp-runner/home`, and links it as `/volume1/amp-runner/bin/amp`, which is first on the runner's `PATH`, so tools that run `amp portal login-url` find it.

To install an unreleased checkout from a machine that can SSH to the NAS:

```sh
host=your-admin@192.168.1.189
build/package.sh && scp dist/synology-amp-runner.tgz install.sh "$host:/tmp/" && ssh -t "$host" 'sudo sh /tmp/install.sh /tmp/synology-amp-runner.tgz'
```

## manage.sh

Run it with `sudo`.

| Command | Effect |
| --- | --- |
| `status` | Unit state and limits, memory use, boot task, Amp CLI version, which credentials are set |
| `install` | Install the unit and boot task and start the runner, unless it is already running |
| `install!` | Reinstall the unit and boot task, then restart the runner |
| `update` | Update the Amp CLI and restart the runner |
| `uninstall` | Stop the runner and remove the unit and boot task; keeps `/volume1/amp-runner` |
| `start`, `stop`, `restart` | Control `amp-runner.service` |
| `on-boot` | Restore the unit and start the runner (what the boot task runs) |
| `credential set <name>`, `credential list` | Manage `amp-api-key` |

## Helpers for agents

| Helper | Effect |
| --- | --- |
| `syno-info` | Model, DSM version, uptime, load, memory, volumes and RAID state, SATA disk SMART health and temperatures (disks in standby are not woken; DSM's smartctl cannot read the NVMe cache), system and CPU temperatures, fan mode, key service states |
| `syno-api API METHOD [key=JSON ...]` | DSM web API as root, such as `syno-api SYNO.Core.System info`; writes need `-X METHOD --confirm` |
| `syno-backup [create\|list]` | Export the DSM configuration (`.dss`, the same as Control Panel > Update & Restore > Configuration Backup) to `/volume1/amp-runner/backups`, keeping `BACKUP_KEEP` |

## Releases

Push a tag such as `v0.1.0` (the Buildkite pipeline needs **Build tags** turned on in its GitHub settings). Buildkite runs the tests, builds `synology-amp-runner.tgz`, and publishes it with `install.sh` as a GitHub release. `install.sh` installs the latest release, so publish one before following the install steps above.

## Tests

`tests/run.sh` runs shellcheck and lifecycle and guard checks in a sandbox with stub `systemctl`, `synowebapi`, and `synoconfbkp`. It needs bash, jq, and shellcheck, and runs on macOS or Linux. The package itself does not need jq.
