#!/usr/bin/env bash
# Builds dist/synology-amp-runner.tgz, which install.sh extracts into /volume1/amp-runner.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dest="${1:-${repo}/dist}"
mkdir -p "${dest}"
chmod 0755 "${repo}"/package/*.sh "${repo}"/package/bin/*
if tar --version 2>/dev/null | grep -q 'GNU tar'; then
	owner=(--owner=0 --group=0)
else
	# bsdtar (macOS): COPYFILE_DISABLE stops it adding ._ metadata files.
	export COPYFILE_DISABLE=1
	owner=(--uid 0 --gid 0)
fi
tar czf "${dest}/synology-amp-runner.tgz" --no-xattrs "${owner[@]}" -C "${repo}/package" .
echo "${dest}/synology-amp-runner.tgz"
