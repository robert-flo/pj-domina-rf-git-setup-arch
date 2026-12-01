#!/usr/bin/env bash

# Resolve the latest stable upstream release and compare its generated source
# archive with the version and checksum currently pinned in PKGBUILD.
# Lo manda pj-template-arch (plantillas/hijo/scripts); no lo edites en el hijo.
# Con UPSTREAM_REPO sin definir lee la `fuente` de paquete.yml (la dejan los hijos).

set -Eeuo pipefail

PKGBUILD_PATH="${PKGBUILD_PATH:-PKGBUILD}"
OUTPUT_FILE="${GITHUB_OUTPUT:-}"
SUMMARY_FILE="${GITHUB_STEP_SUMMARY:-}"

download_dir=""

die() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

require_command() {
  command -v "$1" > /dev/null 2>&1 || die "$1 is required."
}

fuente_de_paquete() {
  local f="${PAQUETE_YML:-paquete.yml}"
  [[ -f "$f" ]] || die "no encuentro $f: corré desde la raíz del hijo -arch"
  sed -nE 's/^fuente:[[:space:]]*["'"'"']?([^"'"'"' #]+).*$/\1/p' "$f" | head -n 1
}

read_current_pkgver() {
  awk -F= '/^pkgver=/{print $2; exit}' "$PKGBUILD_PATH"
}

read_current_archive_checksum() {
  awk -F "'" '
    /^sha256sums=\(/ { in_checksums = 1 }
    in_checksums {
      for (field = 2; field <= NF; field += 2) {
        print $field
        exit
      }
    }
  ' "$PKGBUILD_PATH"
}

write_output() {
  local name="$1"
  local value="$2"

  printf '%s=%s\n' "$name" "$value"
  if [[ -n "$OUTPUT_FILE" ]]; then
    printf '%s=%s\n' "$name" "$value" >> "$OUTPUT_FILE"
  fi
}

main() {
  local upstream_repo upstream_tag upstream_version archive_url
  local current_pkgver current_checksum archive_checksum changed
  local sin_tags=""
  local archive_path

  upstream_repo="${UPSTREAM_REPO:-$(fuente_de_paquete)}"
  [[ -n $upstream_repo ]] || die "paquete.yml no define una fuente: $PAQUETE_YML"
  readonly UPSTREAM_REPO="$upstream_repo"

  require_command gh
  require_command jq
  require_command curl
  require_command sha256sum

  # GitHub releases can lag behind tags (v1.1.0/v1.1.1 existed before any
  # release), so resolve the highest stable tag instead of releases/latest.
  # Una fuente sin tags ni releases (el caso de rf-arch mientras su repo no
  # existe) no mata el run: aviso en el resumen y exit 0 (issue #11).
  upstream_tag="$(
    gh api "repos/$UPSTREAM_REPO/tags" --jq '.[].name' 2>/dev/null \
      | grep -E '^v[0-9]+([.][0-9]+)*$' \
      | sort -V \
      | tail -n 1
  )" || sin_tags=true
  if [[ -n "${sin_tags:-}" ]]; then
    local aviso
    aviso="$UPSTREAM_REPO no tiene tags estables vN.N todavía (o no se pudo leer la fuente): nada que actualizar ni publicar"
    printf 'AVISO: %s\n' "$aviso" >&2
    [[ -z "$SUMMARY_FILE" ]] || printf 'AVISO: %s\n' "$aviso" >> "$SUMMARY_FILE"
    write_output changed false
    write_output sin_tags true
    return 0
  fi
  # Con tags el hijo sí necesita su PKGBUILD para comparar y actualizar; sin él es
  # un hijo incompleto y el run muere con el error claro (issue #15).
  [[ -f "$PKGBUILD_PATH" ]] || die "missing PKGBUILD: $PKGBUILD_PATH"
  [[ $upstream_tag =~ ^v([0-9]+([.][0-9]+)*)$ ]] \
    || die "no stable vN.N tag found in upstream: ${upstream_tag:-<empty>}"
  upstream_version="${BASH_REMATCH[1]}"

  archive_url="https://github.com/${UPSTREAM_REPO}/archive/refs/tags/${upstream_tag}.tar.gz"
  download_dir="$(mktemp -d "${TMPDIR:-/tmp}/pj-template-arch-upstream.XXXXXX")"
  trap 'rm -rf "$download_dir"' EXIT
  archive_path="$download_dir/upstream-${upstream_version}.tar.gz"

  # El github.token del Actions no cruza repos: para la fuente privada de un hijo
  # (ravn-home-common) el archive del tag da 404 anónimo y mata el run. Con una
  # credencial a mano (GH_TOKEN, ya exportado por el workflow) va en el header;
  # sin ella, la descarga anónima de fuentes públicas sigue igual (issue #15).
  curl_args=(--fail --location --silent --show-error --retry 3 --retry-delay 2)
  if [[ -n "${GH_TOKEN:-}" ]]; then
    curl_args+=(--header "Authorization: Bearer ${GH_TOKEN}")
  fi
  curl "${curl_args[@]}" "$archive_url" --output "$archive_path"
  archive_checksum="$(sha256sum "$archive_path" | awk '{print $1}')"
  [[ $archive_checksum =~ ^[[:xdigit:]]{64}$ ]] \
    || die 'failed to calculate a valid SHA-256 checksum for the upstream archive.'

  current_pkgver="$(read_current_pkgver)"
  current_checksum="$(read_current_archive_checksum)"
  [[ -n $current_pkgver ]] || die "PKGBUILD does not define pkgver: $PKGBUILD_PATH"

  changed=false
  if [[ $upstream_version != "$current_pkgver" || $archive_checksum != "$current_checksum" ]]; then
    changed=true
  fi

  write_output changed "$changed"
  write_output upstream_tag "$upstream_tag"
  write_output upstream_version "$upstream_version"
  write_output archive_url "$archive_url"
  write_output archive_sha256 "$archive_checksum"
  write_output current_pkgver "$current_pkgver"
  write_output current_archive_sha256 "$current_checksum"
}

main "$@"
