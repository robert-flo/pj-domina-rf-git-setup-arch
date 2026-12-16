#!/usr/bin/env bash
# Delega la publicación al único publicador del canal [omarchy-personal]:
# robert-flo/omarchy-personal-repo (ADR 0007).
#
# El hijo ya compiló, probó con `pacman -U` y commiteó PKGBUILD/.SRCINFO en su rama principal.
# Este script delega toda firma y publicación al repositorio central: dispara
# sync-arch-pkgbuilds.yml en omarchy-personal-repo si cuenta con PUBLISH_TOKEN
# (secrets.PJ_TEMPLATE_TOKEN); si no hay token o el PAT no cubre omarchy-personal-repo,
# avisa y termina en 0 porque el cron horario (:15) de omarchy-personal-repo recogerá el
# PKGBUILD actualizado automáticamente.
#
# Lo manda pj-template-arch (plantillas/hijo/scripts); no lo edites en el hijo.
set -euo pipefail

readonly CANAL_REPO="robert-flo/omarchy-personal-repo"
readonly SYNC_WORKFLOW="sync-arch-pkgbuilds.yml"

die() {
  printf 'ERROR: %s\n' "$1" >&2
  exit 1
}

canal_de_paquete() {
  local f="${PAQUETE_YML:-paquete.yml}"
  [[ -f "$f" ]] || die "no encuentro $f: corré desde la raíz del hijo -arch"
  local c
  c="$(sed -nE 's/^canal:[[:space:]]*["'"'"']?([^"'"'"' #]+).*$/\1/p' "$f" | head -n 1)"
  printf '%s' "${c:-stable}"
}

main() {
  local canal f pkg_label

  if (( $# >= 1 )); then
    for f in "$@"; do
      [[ -f "$f" && "$f" == *.pkg.tar.zst && "$f" != *.sig ]] \
        || die "no es un paquete construido (*.pkg.tar.zst): $f"
    done
    pkg_label="$(basename "$1")"
  else
    pkg_label="PKGBUILD"
  fi

  canal="${CANAL:-$(canal_de_paquete)}"
  [[ $canal =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "canal inválido: $canal"

  if [[ "$canal" != "stable" ]]; then
    printf 'AVISO: %s publica actualmente el canal stable; override CANAL=%s se informa solo como referencia.\n' \
      "$CANAL_REPO" "$canal" >&2
  fi

  if [[ -z "${PUBLISH_TOKEN:-}" ]]; then
    printf 'AVISO: sin PJ_TEMPLATE_TOKEN para disparar %s ahora; el cron horario (:15) de %s sincronizará %s automáticamente.\n' \
      "$SYNC_WORKFLOW" "$CANAL_REPO" "$pkg_label" >&2
    [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] \
      || printf 'Publicación delegada a %s (cron horario :15; sin PJ_TEMPLATE_TOKEN para disparo inmediato).\n' \
        "$CANAL_REPO" >> "$GITHUB_STEP_SUMMARY"
    return 0
  fi

  if GH_TOKEN="$PUBLISH_TOKEN" gh workflow run "$SYNC_WORKFLOW" -R "$CANAL_REPO" --ref main >/dev/null 2>&1; then
    printf 'disparado %s en %s (canal %s) para %s\n' "$SYNC_WORKFLOW" "$CANAL_REPO" "$canal" "$pkg_label"
    [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] \
      || printf 'Disparado `%s` en `%s` (canal `%s`) para `%s`.\n' \
        "$SYNC_WORKFLOW" "$CANAL_REPO" "$canal" "$pkg_label" >> "$GITHUB_STEP_SUMMARY"
  else
    printf 'AVISO: no se pudo disparar %s en %s ahora (verificá permiso actions:write del PAT); el cron horario (:15) recogerá el PKGBUILD.\n' \
      "$SYNC_WORKFLOW" "$CANAL_REPO" >&2
    [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] \
      || printf 'AVISO: disparo inmediato de `%s` en `%s` omitido; el cron horario (:15) sincronizará el PKGBUILD.\n' \
        "$SYNC_WORKFLOW" "$CANAL_REPO" >> "$GITHUB_STEP_SUMMARY"
  fi
}

main "$@"
