#!/usr/bin/env bash

# Fast, network-free contract tests for the upstream package automation
# and for the AGENTS.md capability contract.

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
readonly PACKAGE_DIR
# El PKGBUILD es multi-fuente: el archive del tag es la primera entrada y el
# launcher vendido la segunda. update_package solo toca el primer checksum.
readonly SOURCE_ARCHIVE_LINE='  "${pkgname}-${pkgver}.tar.gz::${url}/archive/refs/tags/v${pkgver}.tar.gz"'
readonly SOURCE_LAUNCHER_LINE='  "${pkgname}"'
readonly LAUNCHER_SHA='e1940018f1f1f042fdb697fdfcf022076cfcd2821c3689aaa3fd5c6d3583f150'

test_dir=""

die() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_file_line() {
  local expected="$1"
  local path="$2"
  grep -Fxq "$expected" "$path" || die "missing '$expected' in $path"
}

expect_fail() {
  local why="$1"; shift
  if ( "$@" ) > /dev/null 2>&1; then
    die "la mutación no fue detectada: $why"
  fi
}

setup() {
  test_dir="$(mktemp -d "${TMPDIR:-/tmp}/git-setup-automation-test.XXXXXX")"
  trap 'rm -rf "$test_dir"' EXIT
  mkdir -p "$test_dir/bin"
  cp "$PACKAGE_DIR/PKGBUILD" "$test_dir/PKGBUILD"

  cat > "$test_dir/bin/gh" <<'MOCK_GH'
#!/usr/bin/env bash
# El contrato de la plantilla resuelve el tag estable con
# `gh api repos/<fuente>/tags --jq '.[].name'`: nada de releases/latest.
# Sin tags (o con el repo ausente) la lista sale vacía o el llamado falla y
# el script sale limpio con el aviso (issue #11).
if [[ -n ${MOCK_GH_REPO_MISSING:-} ]]; then
  printf 'gh: Not Found (HTTP 404)\n' >&2
  exit 1
fi
if [[ -n ${MOCK_GH_NO_RELEASES:-} ]]; then
  exit 0
fi
printf '%s\n' 'v9.8.7'
MOCK_GH

  cat > "$test_dir/bin/curl" <<'MOCK_CURL'
#!/usr/bin/env bash
set -Eeuo pipefail
output=""
while (($#)); do
  if [[ $1 == --output ]]; then
    output="$2"
    shift 2
  else
    shift
  fi
done
[[ -n $output ]]
printf '%s\n' 'deterministic upstream archive fixture' > "$output"
MOCK_CURL

  cat > "$test_dir/bin/jq" <<'MOCK_JQ'
#!/usr/bin/env bash
# Stub: check_upstream.sh lo exige con require_command y no lo llama (el
# --jq de gh api corre dentro de gh). El ci.yml generado no instala jq.
exit 0
MOCK_JQ
  chmod +x "$test_dir/bin/gh" "$test_dir/bin/curl" "$test_dir/bin/jq"
}

test_check_detects_release() {
  local output_file="$test_dir/check-output"
  local expected_checksum

  expected_checksum="$(printf '%s\n' 'deterministic upstream archive fixture' | sha256sum | awk '{print $1}')"
  PATH="$test_dir/bin:$PATH" \
    PKGBUILD_PATH="$test_dir/PKGBUILD" \
    GITHUB_OUTPUT="$output_file" \
    "$PACKAGE_DIR/scripts/check_upstream.sh" > /dev/null

  assert_file_line 'changed=true' "$output_file"
  assert_file_line 'upstream_tag=v9.8.7' "$output_file"
  assert_file_line 'upstream_version=9.8.7' "$output_file"
  assert_file_line "archive_sha256=$expected_checksum" "$output_file"
}

test_check_exits_clean_without_releases() {
  local output_file="$test_dir/no-releases-output"
  local log="$test_dir/no-releases.log"
  local status=0

  MOCK_GH_NO_RELEASES=1 \
    PATH="$test_dir/bin:$PATH" \
    PKGBUILD_PATH="$test_dir/PKGBUILD" \
    GITHUB_OUTPUT="$output_file" \
    "$PACKAGE_DIR/scripts/check_upstream.sh" >"$log" 2>&1 || status=$?

  [[ $status -eq 0 ]] \
    || die "an upstream without releases must exit 0 (got $status): $(cat "$log")"
  grep -q 'nada que actualizar' "$log" \
    || die "missing the no-releases report: $(cat "$log")"
  grep -qxF 'changed=false' "$output_file" \
    || die "a run without tags must record changed=false: $(cat "$output_file")"
  grep -qxF 'sin_tags=true' "$output_file" \
    || die "a run without tags must record sin_tags=true: $(cat "$output_file")"
}

test_check_survives_missing_upstream_repo() {
  local log="$test_dir/repo-missing.log"
  local status=0

  MOCK_GH_REPO_MISSING=1 \
    PATH="$test_dir/bin:$PATH" \
    PKGBUILD_PATH="$test_dir/PKGBUILD" \
    "$PACKAGE_DIR/scripts/check_upstream.sh" >"$log" 2>&1 || status=$?

  [[ $status -eq 0 ]] \
    || die "a missing upstream repo must not fail the run (issue #11): $(cat "$log")"
  grep -q 'nada que actualizar' "$log" \
    || die "missing the unreadable-source report: $(cat "$log")"
}

test_update_changes_version_and_resets_release() {
  local checksum
  checksum="$(printf '%s\n' 'deterministic upstream archive fixture' | sha256sum | awk '{print $1}')"

  PKGBUILD_PATH="$test_dir/PKGBUILD" \
    UPSTREAM_VERSION=9.8.7 \
    ARCHIVE_SHA256="$checksum" \
    "$PACKAGE_DIR/scripts/update_package.sh" > /dev/null

  assert_file_line 'pkgver=9.8.7' "$test_dir/PKGBUILD"
  assert_file_line 'pkgrel=1' "$test_dir/PKGBUILD"
  assert_file_line "  '$checksum'" "$test_dir/PKGBUILD"
  # Multi-fuente: el update toca solo el primer checksum; el del launcher
  # vendido queda intacto.
  assert_file_line "  '$LAUNCHER_SHA'" "$test_dir/PKGBUILD"
  # El launcher sigue entrando como fuente local.
  assert_file_line "$SOURCE_LAUNCHER_LINE" "$test_dir/PKGBUILD"
}

test_pkgbuild_uses_tag_archive() {
  assert_file_line "$SOURCE_ARCHIVE_LINE" "$PACKAGE_DIR/PKGBUILD"
  assert_file_line "$SOURCE_LAUNCHER_LINE" "$PACKAGE_DIR/PKGBUILD"
  assert_file_line "url='https://github.com/robert-flo/pj-domina-rf-git-setup'" "$PACKAGE_DIR/PKGBUILD"
}

test_check_sees_matching_package() {
  local output_file="$test_dir/matching-output"

  PATH="$test_dir/bin:$PATH" \
    PKGBUILD_PATH="$test_dir/PKGBUILD" \
    GITHUB_OUTPUT="$output_file" \
    "$PACKAGE_DIR/scripts/check_upstream.sh" > /dev/null

  assert_file_line 'changed=false' "$output_file"
}

test_same_version_checksum_change_increments_release() {
  local checksum
  checksum="$(printf 'b%.0s' {1..64})"

  PKGBUILD_PATH="$test_dir/PKGBUILD" \
    UPSTREAM_VERSION=9.8.7 \
    ARCHIVE_SHA256="$checksum" \
    "$PACKAGE_DIR/scripts/update_package.sh" > /dev/null

  assert_file_line 'pkgver=9.8.7' "$test_dir/PKGBUILD"
  assert_file_line 'pkgrel=2' "$test_dir/PKGBUILD"
  assert_file_line "  '$checksum'" "$test_dir/PKGBUILD"
  assert_file_line "  '$LAUNCHER_SHA'" "$test_dir/PKGBUILD"
}

# ---------------------------------------------------------------------- #
# AGENTS.md: contrato de pruebas por capacidad. Las dos reglas duras      #
# (el WK nunca instala; el CI del -arch verifica la instalación en        #
# contenedor Arch) viven en AGENTS.md y este test las vigila: si alguien  #
# borra cualquiera de las dos, la aserción muere.                         #
# ---------------------------------------------------------------------- #
AGENTS_FILE="$PACKAGE_DIR/AGENTS.md"

check_agents_capability_contract() { # check_agents_capability_contract <agents_md>
  local path="$1"
  grep -qF 'El WK NUNCA instala' "$path" || \
    die "AGENTS.md no declara la regla dura 'El WK NUNCA instala' (pacman -U prohibido en la PC de Roberto)"
  grep -qF 'el CI del -arch verifica la instalación en contenedor Arch' "$path" || \
    die "AGENTS.md no declara el piso 'el CI del -arch verifica la instalación en contenedor Arch'"
}

test_agents_declares_capability_contract() {
  [[ -f "$AGENTS_FILE" ]] || die 'AGENTS.md no existe en la raíz del repo'
  check_agents_capability_contract "$AGENTS_FILE"
}

test_contract_survives_deletion_of_each_rule() {
  local no_install="$test_dir/AGENTS.sin-wk.md"
  local no_ci="$test_dir/AGENTS.sin-ci.md"
  grep -v 'El WK NUNCA instala' "$AGENTS_FILE" > "$no_install"
  cmp -s "$AGENTS_FILE" "$no_install" && die 'el fixture de mutación no borró la regla del WK'
  expect_fail 'AGENTS.md sin la regla del WK' check_agents_capability_contract "$no_install"
  grep -v 'el CI del -arch verifica la instalación en contenedor Arch' "$AGENTS_FILE" > "$no_ci"
  cmp -s "$AGENTS_FILE" "$no_ci" && die 'el fixture de mutación no borró el piso del CI'
  expect_fail 'AGENTS.md sin el piso del CI' check_agents_capability_contract "$no_ci"
}

main() {
  setup
  test_pkgbuild_uses_tag_archive
  test_check_detects_release
  test_check_exits_clean_without_releases
  test_check_survives_missing_upstream_repo
  test_update_changes_version_and_resets_release
  test_check_sees_matching_package
  test_same_version_checksum_change_increments_release
  test_agents_declares_capability_contract
  test_contract_survives_deletion_of_each_rule
  printf 'PASS: upstream automation contracts\n'
}

main "$@"
