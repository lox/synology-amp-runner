#!/usr/bin/env bash
# Runs the package's lifecycle and guard tests in a sandbox with stub systemctl,
# synowebapi, and synoconfbkp, so nothing touches the host's systemd or DSM.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scripts=("${repo}"/install.sh "${repo}"/build/package.sh "${repo}"/package/*.sh "${repo}"/package/bin/* "${repo}"/tests/run.sh "${repo}"/.buildkite/release)
bash -n "${scripts[@]}"
shellcheck -x "${scripts[@]}"

failures=0
fail() {
	echo "FAIL: $*" >&2
	failures=$((failures + 1))
}

# mode prints a file's permission bits with GNU (Linux) or BSD (macOS) stat.
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

sandbox="$(mktemp -d)"
trap 'rm -rf "${sandbox}"' EXIT

# Stub systemctl: log every call; report the runner inactive.
mkdir -p "${sandbox}/stubs"
cat > "${sandbox}/stubs/systemctl" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${sandbox}/systemctl.log"
case "\$1" in is-active) exit 3 ;; esac
EOF
# Stub synowebapi: log every call, print DSM's banner before the reply, and
# remember whether the boot task exists.
cat > "${sandbox}/stubs/synowebapi" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${sandbox}/synowebapi.log"
echo "[Line 254] Exec WebAPI:  api=\$2, version=1, method=\$3"
case "\$2 \$3" in
	# Like DSM 7.4: get succeeds with no data whatever the name; list shows tasks.
	"api=SYNO.Core.EventScheduler method=get") echo '{"httpd_restart":false,"success":true}' ;;
	"api=SYNO.Core.EventScheduler method=list")
		if [[ -e "${sandbox}/boot-task" ]]; then echo '{"data":[{"task_name":"amp-runner on-boot"}],"success":true}'
		else echo '{"data":[],"success":true}'; fi ;;
	"api=SYNO.Core.EventScheduler.Root method=create") touch "${sandbox}/boot-task"; echo '{"success":true}' ;;
	"api=SYNO.Core.EventScheduler method=delete") rm -f "${sandbox}/boot-task"; echo '{"success":true}' ;;
	"api=SYNO.Test.Fail method=get") echo '{"error":{"code":102},"success":false}' ;;
	*) printf '{\n  "data": {"model": "DS1019+"},\n  "success": true\n}\n' ;;
esac
EOF
cat > "${sandbox}/stubs/synoconfbkp" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "${sandbox}/synoconfbkp.log"
printf dss > "\${2#--filepath=}"
EOF
chmod +x "${sandbox}"/stubs/*
export PATH="${sandbox}/stubs:${PATH}"
export SYNOWEBAPI="${sandbox}/stubs/synowebapi" SYNOCONFBKP="${sandbox}/stubs/synoconfbkp" AMP_RUNNER_ALLOW_NON_ROOT=1

root="${sandbox}/volume1/amp-runner"
mkdir -p "${sandbox}/volume1"
export PACKAGE_ROOT="${root}" SYSTEMD_UNIT_DIR="${sandbox}/etc/systemd/system"
mkdir -p "${SYSTEMD_UNIT_DIR}"
"${repo}/build/package.sh" "${sandbox}/dist" >/dev/null

# install.sh refuses a missing volume rather than creating it.
if PACKAGE_ROOT="${sandbox}/volume9/amp-runner" sh "${repo}/install.sh" "${sandbox}/dist/synology-amp-runner.tgz" 2>/dev/null; then
	fail "install.sh installed onto a missing volume"
fi
[[ -e "${sandbox}/volume9" ]] && fail "install.sh created a missing volume"

# Install: the unit is a regular file in /etc, enabled, the boot task exists
# and runs on-boot as root, and credentials are private.
sh "${repo}/install.sh" "${sandbox}/dist/synology-amp-runner.tgz" > "${sandbox}/install.out"
unit="${SYSTEMD_UNIT_DIR}/amp-runner.service"
[[ -f "${unit}" && ! -L "${unit}" ]] || fail "unit is not a regular file in ${SYSTEMD_UNIT_DIR}"
cmp -s "${unit}" "${repo}/package/amp-runner.service" || fail "installed unit differs from the package"
grep -qx 'enable amp-runner.service' "${sandbox}/systemctl.log" || fail "unit was not enabled"
[[ -e "${sandbox}/boot-task" ]] || fail "boot task was not created"
grep 'EventScheduler.Root method=create' "${sandbox}/synowebapi.log" | grep -qF -e 'event="bootup"' || fail "boot task is not a boot-up task"
grep 'EventScheduler.Root method=create' "${sandbox}/synowebapi.log" | grep -qF "operation=\"${root}/manage.sh on-boot\"" || fail "boot task does not run on-boot"
grep 'EventScheduler.Root method=create' "${sandbox}/synowebapi.log" | grep -qF 'owner={"0":"root"}' || fail "boot task does not run as root"
[[ "$(mode "${root}/credentials")" == 700 ]] || fail "credentials dir is not 0700"
grep -q 'credential set amp-api-key' "${sandbox}/install.out" || fail "install did not ask for the Amp token"
grep -q '^restart' "${sandbox}/systemctl.log" && fail "install started the runner without a token"

# Reinstall over a symlinked unit and edited settings: the symlink becomes a
# regular file, settings survive, new settings are appended, and the existing
# boot task is not created twice.
rm -f "${unit}"
ln -s "${root}/amp-runner.service" "${unit}"
sed -i.bak -e 's/^RUNNER_ID=.*/RUNNER_ID="custom-id"/' -e '/^BACKUP_KEEP=/d' "${root}/amp-runner-env"
# shellcheck disable=SC1003 # a token ending in a backslash, quoted for JSON
token='secret-"token\'
printf '%s\n' "${token}" | "${root}/manage.sh" credential set amp-api-key >/dev/null
sh "${repo}/install.sh" "${sandbox}/dist/synology-amp-runner.tgz" >/dev/null
[[ -f "${unit}" && ! -L "${unit}" ]] || fail "symlinked unit was not replaced"
grep -qx 'RUNNER_ID="custom-id"' "${root}/amp-runner-env" || fail "existing settings were overwritten"
grep -qx 'BACKUP_KEEP="10"' "${root}/amp-runner-env" || fail "new setting was not appended"
grep -qx 'restart amp-runner.service' "${sandbox}/systemctl.log" || fail "install with a token did not start the runner"
[[ "$(grep -c 'method=create' "${sandbox}/synowebapi.log")" == 1 ]] || fail "reinstall created a second boot task"
[[ "$(cat "${root}/credentials/amp-api-key")" == "${token}" ]] || fail "credential not saved without its newline"
[[ "$(mode "${root}/credentials/amp-api-key")" == 600 ]] || fail "credential is not 0600"

# on-boot after a DSM update wiped the unit: it comes back and starts.
rm -f "${unit}"
: > "${sandbox}/systemctl.log"
"${root}/manage.sh" on-boot >/dev/null
[[ -f "${unit}" ]] || fail "on-boot did not restore the unit"
grep -qx 'start amp-runner.service' "${sandbox}/systemctl.log" || fail "on-boot did not start the runner"

# run.sh: the Amp token reaches Amp's private profile as valid JSON, never the
# environment that agent commands inherit, and amp lands on the agents' PATH.
mkdir -p "${root}/home/.amp/bin"
cat > "${root}/home/.amp/bin/amp" <<EOF
#!/usr/bin/env bash
env > "${sandbox}/amp.env"
echo "\$*" > "${sandbox}/amp.args"
pwd > "${sandbox}/amp.pwd"
EOF
chmod +x "${root}/home/.amp/bin/amp"
AMP_RUNNER_ROOT="${root}" AMP_API_KEY=leaked "${root}/run.sh" >/dev/null
{ grep -q -F "${token}" "${sandbox}/amp.env" || grep -q '^AMP_API_KEY=' "${sandbox}/amp.env"; } && fail "a credential reached the runner environment"
secrets="${root}/home/.local/share/amp/secrets.json"
[[ "$(jq -r '."apiKey@https://ampcode.com/"' "${secrets}")" == "${token}" ]] || fail "secrets.json lacks the token: $(cat "${secrets}")"
[[ "$(mode "${secrets}")" == 600 ]] || fail "secrets.json is not 0600"
grep -qx -- '--no-tui --runner-id custom-id --no-remote-control-terminal' "${sandbox}/amp.args" || fail "unexpected amp args: $(cat "${sandbox}/amp.args")"
[[ "$(cat "${sandbox}/amp.pwd")" == "${root}/workspace" ]] || fail "runner did not start in the workspace"
# DSM's /tmp is noexec, so Bun must unpack native modules on the volume.
for var in TMPDIR BUN_TMPDIR; do
	grep -qx "${var}=${root}/tmp" "${sandbox}/amp.env" || fail "${var} is not on the volume"
done
[[ "$(mode "${root}/tmp")" == 700 ]] || fail "temp dir is not 0700"
cmp -s "${root}/workspace/AGENTS.md" "${repo}/package/runner-AGENTS.md" || fail "AGENTS.md not installed"
[[ "$(readlink "${root}/bin/amp")" == "${root}/home/.amp/bin/amp" ]] || fail "amp is not linked into bin"
grep -q "^Environment=PATH=/volume1/amp-runner/bin:" "${repo}/package/amp-runner.service" || fail "bin is not first on the unit's PATH"

# syno-api: reads run and strip DSM's banner; writes need -X and --confirm;
# storage, package, and power changes are refused outright.
: > "${sandbox}/synowebapi.log"
out="$("${root}/bin/syno-api" SYNO.Core.System info)" || fail "syno-api read failed"
[[ "${out}" == "{"* && "${out}" == *DS1019+* ]] || fail "syno-api did not return the JSON reply: ${out}"
grep -qx -- '--exec api=SYNO.Core.System method=info version=1' "${sandbox}/synowebapi.log" || fail "unexpected synowebapi args: $(cat "${sandbox}/synowebapi.log")"
: > "${sandbox}/synowebapi.log"
for args in "SYNO.Core.Share set" "SYNO.Core.Share delete" "-X set SYNO.Core.Share" \
	"-X set --confirm SYNO.Storage.CGI.Volume" "-X delete --confirm SYNO.Core.Package" \
	"-X start --confirm SYNO.Core.Upgrade.Server" "-X reboot --confirm SYNO.Core.System" \
	"SYNO.Core.System info api=SYNO.Core.User" "SYNO.Core.System info notkeyvalue"; do
	# shellcheck disable=SC2086 # split the argument list on purpose
	if "${root}/bin/syno-api" ${args} >/dev/null 2>&1; then fail "syno-api accepted: ${args}"; fi
done
[[ -s "${sandbox}/synowebapi.log" ]] && fail "a refused syno-api called synowebapi: $(cat "${sandbox}/synowebapi.log")"
"${root}/bin/syno-api" -X set --confirm SYNO.Core.Share name='"x"' >/dev/null || fail "confirmed syno-api write failed"
grep -qx -- '--exec api=SYNO.Core.Share method=set name="x" version=1' "${sandbox}/synowebapi.log" || fail "confirmed write sent: $(tail -n 1 "${sandbox}/synowebapi.log")"
if "${root}/bin/syno-api" SYNO.Test.Fail get >/dev/null 2>&1; then
	fail "syno-api reported success for a failed call"
fi

# syno-backup keeps the newest BACKUP_KEEP exports, private.
sed -i.bak 's/^BACKUP_KEEP=.*/BACKUP_KEEP="2"/' "${root}/amp-runner-env"
for stamp in 20250101-000000 20250102-000000; do printf old > "${root}/backups/dsm-${stamp}.dss"; done
file="$(AMP_RUNNER_ROOT="${root}" "${root}/bin/syno-backup")" || fail "syno-backup failed"
[[ -s "${file}" && "$(mode "${file}")" == 600 ]] || fail "syno-backup export missing or not 0600"
[[ "$(find "${root}/backups" -name 'dsm-*.dss' | wc -l | tr -d ' ')" == 2 ]] || fail "syno-backup kept the wrong number of exports"
[[ -e "${root}/backups/dsm-20250101-000000.dss" ]] && fail "syno-backup kept the oldest export"

# uninstall removes the unit and the boot task and keeps the data.
"${root}/manage.sh" uninstall >/dev/null
[[ -e "${unit}" ]] && fail "uninstall left the unit"
[[ -e "${sandbox}/boot-task" ]] && fail "uninstall left the boot task"
[[ -s "${root}/credentials/amp-api-key" ]] || fail "uninstall removed credentials"

if [[ "${failures}" -gt 0 ]]; then
	echo "${failures} check(s) failed" >&2
	exit 1
fi
echo "All checks passed"
