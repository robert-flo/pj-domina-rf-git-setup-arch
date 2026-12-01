#!/usr/bin/env bash

# Orquestación local del flujo update-upstream: revisa upstream y solo llama a
# update_package.sh cuando check_upstream.sh reporta un cambio, con las mismas
# variables que le pasa el workflow. makepkg queda a cargo del Makefile.
# Lo manda pj-template-arch (plantillas/hijo/scripts); no lo edites en el hijo.

set -Eeuo pipefail

out="$(scripts/check_upstream.sh)"
printf '%s\n' "$out"

changed="$(printf '%s\n' "$out" | sed -n 's/^changed=//p')"
if [[ "$changed" == true ]]; then
  UPSTREAM_VERSION="$(printf '%s\n' "$out" | sed -n 's/^upstream_version=//p')" \
    ARCHIVE_SHA256="$(printf '%s\n' "$out" | sed -n 's/^archive_sha256=//p')" \
    scripts/update_package.sh
fi
