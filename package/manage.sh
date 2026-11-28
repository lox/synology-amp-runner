#!/usr/bin/env bash
# Installs, updates, and controls the Amp runner on Synology DSM.
set -euo pipefail

PACKAGE_ROOT="${PACKAGE_ROOT:-"$(dirname -- "$(readlink -f -- "$0")")"}"
SYSTEMD_UNIT_DIR="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
readonly unit=amp-runner.service
readonly boot_task="amp-runner on-boot"
readonly credentials_dir="${PACKAGE_ROOT}/credentials"
readonly credential_names="amp-api-key"
readonly syno_api="${PACKAGE_ROOT}/bin/syno-api"

usage() {
	cat >&2 <<EOF
Usage: $0 <command>

  status                     Show whether the runner is installed and running
  install                    Install and start the runner unless it is running
  install!                   Reinstall the unit and boot task, then (re)start
  update                     Update the Amp CLI, then restart the runner
  uninstall                  Stop the runner and remove its unit and boot task
  start | stop | restart     Control amp-runner.service
  on-boot                    Restore the unit and start the runner (boot task)
  credential set <name>      Read a credential from stdin into ${credentials_dir}
  credential list            Show which credentials are set

Credentials: ${credential_names}
EOF
	exit 2
}

# private_dir creates directories readable by root only.
private_dir() {
	mkdir -p "$@"
	chmod 0700 "$@"
}

# install_unit copies the unit into ${SYSTEMD_UNIT_DIR} as a regular file, so
# systemd can read it before /volume1 is mounted. DSM updates can reset /etc,
# so the boot task runs on-boot to put it back. Removing the destination first
# also replaces a symlink.
install_unit() {
	local src="${PACKAGE_ROOT}/${unit}" dst="${SYSTEMD_UNIT_DIR}/${unit}"
	if [[ -L "${dst}" || ! -f "${dst}" || "$(cat "${src}")" != "$(cat "${dst}")" ]]; then
		rm -f "${dst}"
		cp "${src}" "${dst}"
		chmod 0644 "${dst}"
	fi
	systemctl daemon-reload
	systemctl enable "${unit}"
}

# boot_task_exists looks for the task in the list of event tasks. Do not use
# EventScheduler get: DSM answers it with success and no data for any name.
boot_task_exists() {
	"${syno_api}" SYNO.Core.EventScheduler list 2>/dev/null | grep -qF "\"${boot_task}\""
}

# install_boot_task adds a DSM Task Scheduler task that runs on-boot as root at
# every boot-up, so the runner comes back after a DSM update resets /etc. It
# shows in Control Panel > Task Scheduler.
install_boot_task() {
	if boot_task_exists; then
		return 0
	fi
	if "${syno_api}" -X create --confirm SYNO.Core.EventScheduler.Root \
		task_name="\"${boot_task}\"" owner='{"0":"root"}' event='"bootup"' \
		depend_on_task='""' enable=true notify_enable=false notify_mail='""' notify_if_error=false \
		operation="\"${PACKAGE_ROOT}/manage.sh on-boot\"" operation_type='"script"' >/dev/null &&
		boot_task_exists; then
		echo "Added the Task Scheduler boot-up task '${boot_task}'"
	else
		cat >&2 <<EOF
Could not add the boot-up task through the DSM API. Add it by hand so the
runner survives DSM updates: Control Panel > Task Scheduler > Create >
Triggered Task > User-defined script, named '${boot_task}', user root,
event Boot-up, with this command:
  ${PACKAGE_ROOT}/manage.sh on-boot
EOF
	fi
}

remove_boot_task() {
	if boot_task_exists; then
		"${syno_api}" -X delete --confirm SYNO.Core.EventScheduler task_name="\"${boot_task}\"" >/dev/null ||
			echo "Could not remove the boot-up task '${boot_task}'; delete it in Control Panel > Task Scheduler" >&2
	fi
}

prepare_dirs() {
	private_dir "${credentials_dir}" "${PACKAGE_ROOT}/home" "${PACKAGE_ROOT}/workspace" "${PACKAGE_ROOT}/backups"
}

# start_if_configured <start|restart>
start_if_configured() {
	if [[ -s "${credentials_dir}/amp-api-key" ]]; then
		systemctl "$1" "${unit}"
		echo "Amp runner started; check it with 'sudo $0 status'"
	else
		echo "Set the Amp access token, then start the runner:"
		echo "  sudo $0 credential set amp-api-key"
		echo "  sudo $0 start"
	fi
}

do_install() {
	prepare_dirs
	install_unit
	install_boot_task
	start_if_configured restart
}

do_status() {
	local amp="${PACKAGE_ROOT}/home/.amp/bin/amp" memory
	if [[ ! -f "${SYSTEMD_UNIT_DIR}/${unit}" ]]; then
		echo "Amp runner is not installed"
		return 1
	fi
	echo "Unit: $(systemctl is-enabled "${unit}" 2>/dev/null || true), $(systemctl is-active "${unit}" 2>/dev/null || true)"
	systemctl show "${unit}" -p MemoryLimit -p CPUShares -p CPUAffinity 2>/dev/null || true
	memory="/sys/fs/cgroup/memory/system.slice/${unit}/memory.usage_in_bytes"
	if [[ -r "${memory}" ]]; then
		echo "Memory in use: $(($(cat "${memory}") / 1048576)) MiB"
	fi
	if boot_task_exists; then
		echo "Boot task: ${boot_task}"
	else
		echo "Boot task: missing (run 'sudo $0 install!')"
	fi
	if [[ -x "${amp}" ]]; then
		echo "Amp CLI: $(HOME="${PACKAGE_ROOT}/home" "${amp}" --version 2>/dev/null || echo unknown)"
	else
		echo "Amp CLI: not installed yet (the runner installs it on start)"
	fi
	credential_list
}

do_update() {
	echo "Updating Amp CLI"
	private_dir "${PACKAGE_ROOT}/home"
	curl -fsSL https://ampcode.com/install.sh | HOME="${PACKAGE_ROOT}/home" AMP_HOME="${PACKAGE_ROOT}/home/.amp" bash
	if systemctl is-active --quiet "${unit}"; then
		systemctl restart "${unit}"
		echo "Amp runner restarted"
	fi
}

do_uninstall() {
	systemctl disable --now "${unit}" || true
	rm -f "${SYSTEMD_UNIT_DIR}/${unit}"
	systemctl daemon-reload || true
	remove_boot_task
	echo "Removed ${unit}. Credentials, Amp profile, and backups remain in ${PACKAGE_ROOT}."
	echo "Delete them with: sudo rm -rf ${PACKAGE_ROOT}"
}

credential_set() {
	local name="${1:-}" value
	[[ "${name}" =~ ^[a-z-]+$ && " ${credential_names} " == *" ${name} "* ]] || usage
	if [[ -t 0 ]]; then
		read -rsp "${name}: " value
		echo >&2
	else
		value="$(cat)"
	fi
	value="${value%$'\n'}"
	[[ -n "${value}" ]] || {
		echo "Empty ${name}; nothing saved" >&2
		exit 1
	}
	private_dir "${credentials_dir}"
	(
		umask 077
		printf '%s' "${value}" > "${credentials_dir}/${name}.tmp"
	)
	mv "${credentials_dir}/${name}.tmp" "${credentials_dir}/${name}"
	echo "Saved ${name}"
}

credential_list() {
	local name
	for name in ${credential_names}; do
		if [[ -s "${credentials_dir}/${name}" ]]; then
			echo "${name}: set"
		else
			echo "${name}: missing"
		fi
	done
}

case "${1:-}" in
	status) do_status ;;
	install)
		if systemctl is-active --quiet "${unit}"; then
			echo "Amp runner is already installed and running."
			echo "To reinstall the unit and boot task, run '$0 install!'; to update the Amp CLI, run '$0 update'."
			exit 0
		fi
		do_install
		;;
	install!) do_install ;;
	update) do_update ;;
	uninstall) do_uninstall ;;
	start | stop | restart) systemctl "$1" "${unit}" ;;
	on-boot)
		prepare_dirs
		install_unit
		start_if_configured start
		;;
	credential)
		case "${2:-}" in
			set) credential_set "${3:-}" ;;
			list) credential_list ;;
			*) usage ;;
		esac
		;;
	*) usage ;;
esac
