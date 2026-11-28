#!/usr/bin/env bash
# Starts the Amp runner. amp-runner.service runs this; use manage.sh instead of
# running it by hand.
set -euo pipefail

readonly root="${AMP_RUNNER_ROOT:-/volume1/amp-runner}"
readonly credentials_dir="${root}/credentials"
readonly workspace="${root}/workspace"
export HOME="${root}/home"
export AMP_HOME="${HOME}/.amp"
readonly amp_data_dir="${HOME}/.local/share/amp"
readonly amp_secrets_file="${amp_data_dir}/secrets.json"
# DSM mounts /tmp noexec, and Amp's Bun runtime unpacks native modules into
# the temp directory and loads them from there ("failed to map segment").
export TMPDIR="${root}/tmp"
export BUN_TMPDIR="${TMPDIR}"

# Agent shell commands inherit this process's environment, so no credential
# may live in it.
unset AMP_API_KEY

# shellcheck source=package/amp-runner-env
. "${root}/amp-runner-env"

[[ "${RUNNER_ID:-}" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || {
	echo "Amp Runner: set RUNNER_ID in ${root}/amp-runner-env" >&2
	exit 1
}

test -s "${credentials_dir}/amp-api-key" || {
	echo "Amp Runner: run 'sudo ${root}/manage.sh credential set amp-api-key' first" >&2
	exit 1
}

# Best effort: DSM's systemd 219 cannot set a soft memory limit, so write it
# to this unit's cgroup v1 memory controller directly. Under memory pressure
# the kernel reclaims from the runner first once it is above this limit.
if [[ -n "${AMP_RUNNER_MEMORY_SOFT_LIMIT_BYTES:-}" ]]; then
	cgroup="$(awk -F: '$2 ~ /(^|,)memory(,|$)/ { print $3 }' /proc/self/cgroup 2>/dev/null || true)"
	soft_limit="/sys/fs/cgroup/memory${cgroup}/memory.soft_limit_in_bytes"
	if [[ -n "${cgroup}" && -w "${soft_limit}" ]]; then
		echo "${AMP_RUNNER_MEMORY_SOFT_LIMIT_BYTES}" > "${soft_limit}" || true
	fi
fi

mkdir -p "${HOME}" "${workspace}" "${TMPDIR}"
chmod 0700 "${HOME}" "${workspace}" "${TMPDIR}"
if [[ ! -e "${workspace}/AGENTS.md" ]]; then
	cp "${root}/runner-AGENTS.md" "${workspace}/AGENTS.md"
fi

if [[ ! -x "${AMP_HOME}/bin/amp" ]]; then
	echo "Amp Runner: installing Amp CLI"
	curl -fsSL https://ampcode.com/install.sh | bash
fi
# Put amp on the PATH that agent commands get (the unit puts ${root}/bin
# first), for tools such as the browser-bridge plugin that run
# `amp portal login-url`.
ln -sfn "${AMP_HOME}/bin/amp" "${root}/bin/amp"

# Persist authentication in Amp's private profile instead of exporting it to
# the runner and every command the runner starts. DSM may lack jq, so the JSON
# is written by hand; the token is escaped as a JSON string.
token="$(cat "${credentials_dir}/amp-api-key")"
token="${token%$'\n'}"
token="${token//\\/\\\\}"
token="${token//\"/\\\"}"
[[ "${token}" != *[[:cntrl:]]* ]] || {
	echo "Amp Runner: amp-api-key contains control characters; set it again" >&2
	exit 1
}
mkdir -p "${amp_data_dir}"
chmod 0700 "${amp_data_dir}"
umask 077
printf '{"apiKey@https://ampcode.com/":"%s"}\n' "${token}" > "${amp_secrets_file}.tmp"
mv "${amp_secrets_file}.tmp" "${amp_secrets_file}"
unset token
umask 022

args=(--no-tui --runner-id "${RUNNER_ID}")
if [[ "${AMP_REMOTE_CONTROL_TERMINAL:-false}" == true ]]; then
	args+=(--remote-control-terminal)
else
	args+=(--no-remote-control-terminal)
fi

cd "${workspace}"
echo "Amp Runner: starting ${RUNNER_ID} in ${workspace}"
exec "${AMP_HOME}/bin/amp" "${args[@]}"
