#!/bin/sh
# Installs or upgrades synology-amp-runner on Synology DSM.
#
#   curl -fsSL https://raw.githubusercontent.com/lox/synology-amp-runner/main/install.sh | sudo sh
#   sudo sh install.sh [latest | <release tag> | <package URL> | <path to synology-amp-runner.tgz>]
set -e

# The PACKAGE_ROOT override and AMP_RUNNER_ALLOW_NON_ROOT are for the test suite.
if [ "$(id -u)" -ne 0 ] && [ -z "${AMP_RUNNER_ALLOW_NON_ROOT:-}" ]; then
  echo "Run this as root: pipe it to 'sudo sh'" >&2
  exit 1
fi

PACKAGE="${1:-latest}"
case "${PACKAGE}" in
  latest) PACKAGE="https://github.com/lox/synology-amp-runner/releases/latest/download/synology-amp-runner.tgz" ;;
  v[0-9]*) PACKAGE="https://github.com/lox/synology-amp-runner/releases/download/${PACKAGE}/synology-amp-runner.tgz" ;;
esac

PACKAGE_ROOT="${PACKAGE_ROOT:-/volume1/amp-runner}"
ENV_FILE="${PACKAGE_ROOT}/amp-runner-env"
# Without its volume, mkdir would put the runner on DSM's small system partition.
if [ ! -d "$(dirname "${PACKAGE_ROOT}")" ]; then
  echo "$(dirname "${PACKAGE_ROOT}") does not exist; create the volume first" >&2
  exit 1
fi

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT

case "${PACKAGE}" in
  http://* | https://*) curl -fsSL -o "${WORKDIR}/package.tgz" "${PACKAGE}" ;;
  *) cp "${PACKAGE}" "${WORKDIR}/package.tgz" ;;
esac

# The package ships a default amp-runner-env; keep the user's settings when
# extracting over an existing install.
if [ -f "${ENV_FILE}" ]; then
  cp "${ENV_FILE}" "${WORKDIR}/env.existing"
fi

mkdir -p "${PACKAGE_ROOT}"
tar xzf "${WORKDIR}/package.tgz" -C "${PACKAGE_ROOT}"

if [ -f "${WORKDIR}/env.existing" ]; then
  echo "Keeping your existing ${ENV_FILE}"
  cp "${ENV_FILE}" "${WORKDIR}/env.default"
  cp "${WORKDIR}/env.existing" "${ENV_FILE}"
  # Append settings introduced by this release, with their default values.
  while IFS= read -r line || [ -n "${line}" ]; do
    key="${line%%=*}"
    case "${key}" in
      '' | \#* | *[!A-Za-z0-9_]*) continue ;;
    esac
    if ! grep -q "^${key}=" "${ENV_FILE}"; then
      printf '%s\n' "${line}" >> "${ENV_FILE}"
    fi
  done < "${WORKDIR}/env.default"
fi

"${PACKAGE_ROOT}/manage.sh" install!
