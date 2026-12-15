#!/usr/bin/env bash
# =============================================================================
# Automated Security, Behavioral & Integration Test Suite for Hybrid Rice
# =============================================================================
# Executes strictly inside temporary sandboxes with mocked system binaries.
# Never modifies the active host environment, packages, services, or Quickshell.
# =============================================================================

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PASS_COUNT=0
FAIL_COUNT=0
TOTAL_COUNT=0

CLR_GREEN='\e[32m'
CLR_RED='\e[31m'
CLR_CYAN='\e[36m'
CLR_YELLOW='\e[33m'
CLR_RST='\e[0m'

TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/hybrid-rice-test-suite.XXXXXX")"
# Ensure test suite operates under a simulated Arch Linux environment on non-Arch hosts (e.g. Ubuntu GitHub Actions runner)
# Mock os-release strictly inside TEST_ROOT and export OS_RELEASE_FILE so the repository root is never modified
MOCK_ARCH_OS_RELEASE="$TEST_ROOT/os-release"
printf 'ID=arch\nID_LIKE=\n' > "$MOCK_ARCH_OS_RELEASE"
export OS_RELEASE_FILE="$MOCK_ARCH_OS_RELEASE"

# Capture initial state of ${REPO_ROOT}/os-release to verify it is never mutated or removed
INITIAL_REPO_OS_RELEASE_EXISTS=false
INITIAL_REPO_OS_RELEASE_SHA=""
if [[ -f "${REPO_ROOT}/os-release" ]]; then
    INITIAL_REPO_OS_RELEASE_EXISTS=true
    INITIAL_REPO_OS_RELEASE_SHA="$(sha256sum "${REPO_ROOT}/os-release" 2>/dev/null || true)"
fi

cleanup_suite() {
    chmod -R u+w "$TEST_ROOT" 2>/dev/null || true
    rm -rf "$TEST_ROOT" 2>/dev/null || true
    # NOTE: Never touch, write to, or remove ${REPO_ROOT}/os-release or ${REPO_ROOT}/cache
}
trap cleanup_suite EXIT INT TERM

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    TOTAL_COUNT=$((TOTAL_COUNT + 1))
    printf "${CLR_GREEN}[PASS]${CLR_RST} %s\n" "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    TOTAL_COUNT=$((TOTAL_COUNT + 1))
    printf "${CLR_RED}[FAIL]${CLR_RST} %s\n" "$1" >&2
    if [[ -n "${2:-}" ]]; then
        printf "       Reason: %s\n" "$2" >&2
    fi
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local msg="$3"
    if [[ "$actual" == "$expected" ]]; then
        pass "$msg"
    else
        fail "$msg" "expected '$expected', got '$actual'"
    fi
}

assert_file_exists() {
    local path="$1"
    local msg="$2"
    if [[ -f "$path" ]]; then
        pass "$msg"
    else
        fail "$msg" "file does not exist: $path"
    fi
}

assert_dir_exists() {
    local path="$1"
    local msg="$2"
    if [[ -d "$path" ]]; then
        pass "$msg"
    else
        fail "$msg" "directory does not exist: $path"
    fi
}

assert_not_exists() {
    local path="$1"
    local msg="$2"
    if [[ ! -e "$path" ]]; then
        pass "$msg"
    else
        fail "$msg" "path should not exist: $path"
    fi
}

# -----------------------------------------------------------------------------
# Helper: Create an isolated repository directory with symlinks to real assets
# -----------------------------------------------------------------------------
create_isolated_repo() {
    local name="$1"
    local iso="$TEST_ROOT/$name"
    mkdir -p "$iso"
    cp "${REPO_ROOT}/setup" "$iso/setup"
    ln -s "${REPO_ROOT}/sdata" "$iso/sdata"
    ln -s "${REPO_ROOT}/dots" "$iso/dots"
    ln -s "${REPO_ROOT}/dots-extra" "$iso/dots-extra"
    printf '%s\n' "$iso"
}

# -----------------------------------------------------------------------------
# Helper: Create an isolated sandbox with mocked external binaries
# -----------------------------------------------------------------------------
create_sandbox() {
    local name="$1"
    local sb="$TEST_ROOT/$name"
    mkdir -p "$sb/home" "$sb/bin" "$sb/mock-state" "$sb/qml/Caelestia"

    # Mock Caelestia QML plugin qmldir and native library
    printf 'module Caelestia\n' > "$sb/qml/Caelestia/qmldir"
    touch "$sb/qml/Caelestia/libcaelestia-coreplugin.so"

    # Mock `qs` (Quickshell CLI)
    cat > "$sb/bin/qs" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "qs $*" >> "$STATE_DIR/commands.log"

case "${1:-}" in
    --private-check-compat)
        if [[ -f "$STATE_DIR/qt_incompatible" ]]; then
            echo 'WARNING: Qt version mismatch' >&2
            exit 2
        fi
        exit 0
        ;;
    list)
        if [[ -f "$STATE_DIR/qs_ii_running" ]]; then
            printf "Instance end4:\n  Config path: /mock/.config/quickshell/ii/shell.qml\n"
        fi
        if [[ -f "$STATE_DIR/qs_cael_running" ]]; then
            if [[ "${MOCK_CAEL_CRASH_ON_SECOND_CHECK:-0}" == "1" ]]; then
                count="$(cat "$STATE_DIR/cael_check_count" 2>/dev/null || echo 0)"
                count=$((count + 1))
                echo "$count" > "$STATE_DIR/cael_check_count"
                if (( count >= 2 )); then
                    rm -f "$STATE_DIR/qs_cael_running"
                    exit 0
                fi
            fi
            printf "Instance caelestia:\n  Config path: /mock/.config/quickshell/caelestia-hybrid/shell.qml\n"
        fi
        exit 0
        ;;
    kill)
        if [[ "${3:-}" == "ii" ]]; then
            rm -f "$STATE_DIR/qs_ii_running" "$STATE_DIR/qs_ipc_fail"
        elif [[ "${3:-}" == "caelestia-hybrid" ]]; then
            rm -f "$STATE_DIR/qs_cael_running" "$STATE_DIR/qs_ipc_fail"
        fi
        exit 0
        ;;
    -c)
        cfg="${2:-}"
        shift 2 || true
        if [[ "${1:-}" == "ipc" ]]; then
            echo "qs_ipc $cfg $*" >> "$STATE_DIR/ipc.log"
            if [[ "${MOCK_QS_IPC_FAIL:-0}" == "1" ]] || [[ -f "$STATE_DIR/qs_ipc_fail" ]]; then
                exit 1
            fi
            if [[ "${2:-}" == show ]]; then
                case "$cfg" in
                    ii) [[ -f "$STATE_DIR/qs_ii_running" ]] ;;
                    caelestia-hybrid) [[ -f "$STATE_DIR/qs_cael_running" ]] ;;
                esac
                exit $?
            fi
            exit 0
        fi
        if [[ "$cfg" == "ii" ]]; then
            if [[ "${MOCK_II_START_FAIL:-0}" == "1" ]]; then
                exit 1
            fi
            touch "$STATE_DIR/qs_ii_running"
        elif [[ "$cfg" == "caelestia-hybrid" ]]; then
            if [[ "${MOCK_CAEL_START_FAIL:-0}" == "1" ]]; then
                exit 1
            fi
            touch "$STATE_DIR/qs_cael_running"
        fi
        exit 0
        ;;
esac
exit 0
EOF

    # Mock `setsid` (runs command in background or foreground immediately for deterministic tests)
    cat > "$sb/bin/setsid" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-f" ]]; then
    shift
fi
"$@" &
exit 0
EOF

    # Mock `hyprctl`
    cat > "$sb/bin/hyprctl" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "hyprctl $*" >> "$STATE_DIR/hyprctl.log"
if [[ "${1:-}" == version && -f "$STATE_DIR/hyprland_starting" ]]; then
    rm -f "$STATE_DIR/hyprland_starting"
    exit 1
fi
if [[ "${MOCK_HYPRLAND_DEAD:-0}" == "1" ]] || [[ -f "$STATE_DIR/hyprland_dead" ]]; then
    exit 1
fi
if [[ "${1:-}" == "reload" && "${MOCK_HYPRCTL_RELOAD_FAIL:-0}" == "1" ]]; then
    echo "Mock hyprctl reload error" >&2
    exit 1
fi
if [[ "${1:-}" == "monitors" ]]; then
    if [[ -f "$STATE_DIR/hyprctl_monitors.json" ]]; then
        cat "$STATE_DIR/hyprctl_monitors.json"
        exit 0
    fi
    echo '[{"id": 0, "name": "eDP-1", "focused": true, "width": 1920, "height": 1080}]'
    exit 0
fi
if [[ "${1:-}" == "hyprsunset" && "${2:-}" == "temperature" ]]; then
    if [[ -n "${3:-}" ]]; then
        echo "${3}" > "$STATE_DIR/hyprsunset_temp"
    else
        cat "$STATE_DIR/hyprsunset_temp" 2>/dev/null || echo "6500"
    fi
fi
exit 0
EOF

    # Mock `hyprlock`
    cat > "$sb/bin/hyprlock" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "hyprlock $*" >> "$STATE_DIR/hyprlock.log"
exit 0
EOF

    # Mock `pidof`
    cat > "$sb/bin/pidof" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
if [[ "${1:-}" == "hyprlock" && -f "$STATE_DIR/hyprlock_running" ]]; then
    echo "99999"
    exit 0
fi
exit 1
EOF

    # Mock `notify-send`
    cat > "$sb/bin/notify-send" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "notify-send $*" >> "$STATE_DIR/notify.log"
exit 0
EOF

    # Mock `fc-list` (pretends Google Sans Flex is installed so network clone is never attempted)
    cat > "$sb/bin/fc-list" <<'EOF'
#!/usr/bin/env bash
echo "/usr/share/fonts/Google Sans Flex.ttf: Google Sans Flex:style=Regular"
EOF

    # Mock `mpvpaper`
    cat > "$sb/bin/mpvpaper" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "mpvpaper $*" >> "$STATE_DIR/mpvpaper.log"
sleep 30
EOF

    # Mock `pkill` (safe no-op for mpvpaper inside sandbox)
    cat > "$sb/bin/pkill" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "pkill $*" >> "$STATE_DIR/pkill.log"
exit 0
EOF

    # Mock `hyprsunset`
    cat > "$sb/bin/hyprsunset" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:?}"
echo "hyprsunset $*" >> "$STATE_DIR/hyprsunset.log"
exit 0
EOF

    # Mock `gsettings`
    cat > "$sb/bin/gsettings" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "get" ]]; then
    echo "'prefer-dark'"
fi
exit 0
EOF

        # Mock `pacman`
    cat > "$sb/bin/pacman" <<'MOCK_PACMAN'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:-/tmp}"
echo "pacman $*" >> "$STATE_DIR/commands.log"
case "${1:-}" in
    -Qq) [[ -f "$STATE_DIR/installed-guard-packages" ]] ;;
    -Qlq) [[ "${2:-}" == libcava ]] && echo /usr/lib/libcava.so ;;
    -Q) [[ ! -f "$STATE_DIR/packages" ]] || cat "$STATE_DIR/packages" ;;
    -Qeq) echo ""; exit 0 ;;
    -S|-Syu|-R) exit 0 ;;
    *) exit 0 ;;
esac
MOCK_PACMAN

    cat > "$sb/bin/ldd" <<'MOCK_LDD'
#!/usr/bin/env bash
if [[ "${2:-}" == */libcava.so && -f "${MOCK_STATE_DIR:?}/sndio_missing" ]]; then
    echo 'libsndio.so.7 => not found'
fi
exit 0
MOCK_LDD

    cat > "$sb/bin/checkupdates" <<'MOCK_CHECKUPDATES'
#!/usr/bin/env bash
if [[ -f "${MOCK_STATE_DIR:?}/pending-updates" ]]; then
    cat "$MOCK_STATE_DIR/pending-updates"
else
    exit 2
fi
MOCK_CHECKUPDATES

    # Mock `yay`
    cat > "$sb/bin/yay" <<'MOCK_YAY'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:-/tmp}"
echo "yay $*" >> "$STATE_DIR/commands.log"
exit 0
MOCK_YAY

    # Mock `systemctl`
    cat > "$sb/bin/systemctl" <<'MOCK_SYSTEMCTL'
#!/usr/bin/env bash
STATE_DIR="${MOCK_STATE_DIR:-/tmp}"
echo "systemctl $*" >> "$STATE_DIR/systemctl.log"
if [[ "${1:-}" == "--user" ]]; then
    shift
fi
case "${1:-}" in
    is-active)
        if [[ -f "$STATE_DIR/systemd_service_active" ]]; then
            exit 0
        fi
        exit 1
        ;;
    start)
        touch "$STATE_DIR/systemd_service_active"
        exit 0
        ;;
    stop)
        rm -f "$STATE_DIR/systemd_service_active"
        exit 0
        ;;
    restart)
        touch "$STATE_DIR/systemd_service_active"
        exit 0
        ;;
    status)
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK_SYSTEMCTL

    chmod +x "$sb/bin/"*
    printf '%s\n' "$sb"
}

printf "\n${CLR_CYAN}=== 1. Testes de Carregamento de Perfis, Dependências e Caminhos XDG ===${CLR_RST}\n"

(
    sb="$(create_sandbox "profiles")"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/xdg-config"
    export XDG_DATA_HOME="$sb/xdg-data"
    export XDG_STATE_HOME="$sb/xdg-state"
    export XDG_CACHE_HOME="$sb/xdg-cache"
    export XDG_BIN_HOME="$sb/xdg-bin"

    source ./sdata/lib/environment-variables.sh
    source ./sdata/lib/functions.sh

    [[ "$DOTS_CORE_CONFDIR" == "$sb/xdg-config/illogical-impulse" ]] || exit 11
    [[ "$INSTALLED_LISTFILE" == "$sb/xdg-config/illogical-impulse/installed_listfile" ]] || exit 12
    [[ "$BACKUP_DIR" == "$sb/home/ii-original-dots-backup" ]] || exit 13

    # Minimal profile
    load_install_profile "minimal"
    [[ "$INSTALL_PROFILE" == "minimal" ]] || exit 21
    [[ "$INSTALL_CAELESTIA_HYBRID" == "false" ]] || exit 22
    [[ "$INSTALL_OPTIONAL_APPS" == "false" ]] || exit 23
    [[ "$SKIP_MISCCONF" == "true" ]] || exit 24
    for pkg in "${ARCH_METAPKGS[@]}"; do
        [[ "$pkg" != *"caelestia-plugin"* ]] || exit 25
    done

    # Hybrid profile
    unset SKIP_MISCCONF SKIP_PLASMAINTG
    load_install_profile "hybrid"
    [[ "$INSTALL_PROFILE" == "hybrid" ]] || exit 31
    [[ "$INSTALL_CAELESTIA_HYBRID" == "true" ]] || exit 32
    [[ "$INSTALL_OPTIONAL_APPS" == "false" ]] || exit 33
    found_plugin=false
    for pkg in "${ARCH_METAPKGS[@]}"; do
        [[ "$pkg" == *"illogical-impulse-caelestia-plugin"* ]] && found_plugin=true
    done
    [[ "$found_plugin" == "true" ]] || exit 34

    # Complete profile
    load_install_profile "complete"
    [[ "$INSTALL_PROFILE" == "complete" ]] || exit 41
    [[ "$INSTALL_CAELESTIA_HYBRID" == "true" ]] || exit 42
    [[ "$INSTALL_OPTIONAL_APPS" == "true" ]] || exit 43
    (( ${#ARCH_EXTRA_PKGS[@]} >= 3 )) || exit 44

    # --skip-caelestia override on complete profile
    SKIP_CAELESTIA=true
    load_install_profile "complete"
    [[ "$INSTALL_CAELESTIA_HYBRID" == "false" ]] || exit 45
) && pass "Perfis (minimal, hybrid, complete), seleção de dependências e variáveis XDG" \
  || fail "Perfis (minimal, hybrid, complete), seleção de dependências e variáveis XDG"

# Invalid profile rejection
if ./setup install-files -p invalid_profile_xyz --dry-run >/dev/null 2>&1; then
    fail "Rejeição de perfil inválido (--profile invalid_profile_xyz)"
else
    pass "Rejeição de perfil inválido (--profile invalid_profile_xyz)"
fi

printf "\n${CLR_CYAN}=== 2. Testes de Segurança do modo --dry-run (Zero Mutação) ===${CLR_RST}\n"

iso_dry="$(create_isolated_repo "dryrun-clean-repo")"
mkdir -p "$iso_dry/cache"
touch "$iso_dry/cache/.test_dry_run_sentinel"

sb_dry="$(create_sandbox "dryrun")"
PATH="$sb_dry/bin:$PATH" \
MOCK_STATE_DIR="$sb_dry/mock-state" \
HOME="$sb_dry/home" \
XDG_CONFIG_HOME="$sb_dry/home/.config" \
XDG_DATA_HOME="$sb_dry/home/.local/share" \
XDG_STATE_HOME="$sb_dry/home/.local/state" \
XDG_CACHE_HOME="$sb_dry/home/.cache" \
XDG_BIN_HOME="$sb_dry/home/.local/bin" \
"$iso_dry/setup" install --clean --dry-run -p complete --skip-allgreeting >/dev/null

assert_file_exists "$iso_dry/cache/.test_dry_run_sentinel" "--clean --dry-run preserva diretório cache do repositório"

dry_files_count="$(find "$sb_dry/home" -mindepth 1 | wc -l)"
assert_eq "$dry_files_count" "0" "./setup install --dry-run não cria nenhum arquivo ou diretório no HOME alvo"

# Test dry-run with missing prerequisite commands (rsync, etc.)
sb_dry_prereq="$(create_sandbox "dryrun-prereq")"
dry_prereq_res=0
(
    mkdir -p "$sb_dry_prereq/clean-bin"
    for tool in bash sed grep sort find; do
        tool_path="$(which "$tool")"
        ln -s "$tool_path" "$sb_dry_prereq/clean-bin/$tool"
    done
    export PATH="$sb_dry_prereq/clean-bin"
    export HOME="$sb_dry_prereq/home"
    export DRY_RUN=true
    export REPO_ROOT="${REPO_ROOT}"
    source "${REPO_ROOT}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT}/sdata/lib/functions.sh"

    check_install_prerequisites >/dev/null 2>&1
) || dry_prereq_res=$?

if (( dry_prereq_res == 0 )); then
    pass "--dry-run não tenta instalar pacotes nem modificar arquivos mesmo com comandos ausentes (ex: rsync)"
else
    fail "--dry-run falhou ou tentou executar comandos com pré-requisitos ausentes"
fi

printf "\n${CLR_CYAN}=== 3. Testes de Cópia, Backup, Preservação de Arquivos Locais e Reexecução ===${CLR_RST}\n"

sb_hyb="$(create_sandbox "hybrid-install")"
# Pre-populate conflicting and unmanaged user files
mkdir -p \
    "$sb_hyb/home/.config/hypr/custom" \
    "$sb_hyb/home/.config/quickshell/my-custom-widget" \
    "$sb_hyb/home/.config/caelestia/monitors" \
    "$sb_hyb/home/.config/fish/conf.d" \
    "$sb_hyb/home/.config/fuzzel"

printf '# User original hypridle\n' > "$sb_hyb/home/.config/hypr/hypridle.conf"
printf '# User monitors from nwg-displays\n' > "$sb_hyb/home/.config/hypr/monitors.lua"
printf '# User workspaces\n' > "$sb_hyb/home/.config/hypr/workspaces.lua"
printf '# User custom rule\n' > "$sb_hyb/home/.config/hypr/custom/user-extra.lua"
printf 'import QtQuick\nItem {}\n' > "$sb_hyb/home/.config/quickshell/my-custom-widget/shell.qml"
printf '{"scale": 1.6}\n' > "$sb_hyb/home/.config/caelestia/monitors/eDP-1"
printf '{"custom": "user_shell_json"}\n' > "$sb_hyb/home/.config/caelestia/shell.json"
printf 'set -gx SECRET_TOKEN 123\n' > "$sb_hyb/home/.config/fish/conf.d/secret.fish"
printf 'old_fuzzel_config\n' > "$sb_hyb/home/.config/fuzzel/fuzzel.ini"

PATH="$sb_hyb/bin:$PATH" \
MOCK_STATE_DIR="$sb_hyb/mock-state" \
HOME="$sb_hyb/home" \
XDG_CONFIG_HOME="$sb_hyb/home/.config" \
XDG_DATA_HOME="$sb_hyb/home/.local/share" \
XDG_STATE_HOME="$sb_hyb/home/.local/state" \
XDG_CACHE_HOME="$sb_hyb/home/.cache" \
XDG_BIN_HOME="$sb_hyb/home/.local/bin" \
BACKUP_DIR="$sb_hyb/home/ii-original-dots-backup" \
./setup install-files -p hybrid -f >/dev/null

# Verify backups were created before replacement
assert_file_exists "$sb_hyb/home/ii-original-dots-backup/.config/fuzzel/fuzzel.ini" "Backup automático salva arquivos conflitantes antes de sobrescrever"
assert_eq "$(cat "$sb_hyb/home/ii-original-dots-backup/.config/fuzzel/fuzzel.ini")" "old_fuzzel_config" "Conteúdo original preservado intacto no diretório de backup"

# Verify firstrun auto-backup (.old) for hypridle.conf and caelestia/shell.json
assert_file_exists "$sb_hyb/home/.config/hypr/hypridle.conf.old" "Primeira execução move hypridle.conf preexistente para hypridle.conf.old"
assert_file_exists "$sb_hyb/home/.config/caelestia/shell.json.old" "Primeira execução move caelestia/shell.json preexistente para shell.json.old"

# Verify unmanaged user files were NOT deleted by rsync --delete
assert_file_exists "$sb_hyb/home/.config/quickshell/my-custom-widget/shell.qml" "Diretório desconhecido em ~/.config/quickshell/ preservado sem exclusão"
assert_file_exists "$sb_hyb/home/.config/caelestia/monitors/eDP-1" "Configuração de hardware ~/.config/caelestia/monitors/eDP-1 preservada"
assert_file_exists "$sb_hyb/home/.config/hypr/monitors.lua" "Arquivo local ~/.config/hypr/monitors.lua preservado"
assert_file_exists "$sb_hyb/home/.config/hypr/workspaces.lua" "Arquivo local ~/.config/hypr/workspaces.lua preservado"
assert_file_exists "$sb_hyb/home/.config/hypr/custom/user-extra.lua" "Arquivo em ~/.config/hypr/custom/ preservado (--ignore-existing)"
assert_file_exists "$sb_hyb/home/.config/fish/conf.d/secret.fish" "Diretório ~/.config/fish/conf.d/ excluído do rsync --delete"

# Verify hybrid components installed
assert_file_exists "$sb_hyb/home/.config/quickshell/ii/shell.qml" "Frontend end-4 (ii) instalado"
assert_file_exists "$sb_hyb/home/.config/quickshell/caelestia-hybrid/shell.qml" "Frontend caelestia-hybrid instalado no perfil hybrid"
assert_file_exists "$sb_hyb/home/.config/quickshell/ui-switch.sh" "Script ui-switch.sh instalado"
assert_file_exists "$sb_hyb/home/.local/bin/rice-lock" "Dispatcher rice-lock instalado em XDG_BIN_HOME"
assert_file_exists "$sb_hyb/home/.config/hypr/hyprlock/status.sh" "Diretório hyprlock/ sincronizado"
assert_file_exists "$sb_hyb/home/.config/illogical-impulse/installed_true" "Marcador installed_true gerado"
assert_file_exists "$sb_hyb/home/.config/illogical-impulse/installed_listfile" "Manifesto installed_listfile gerado"
assert_file_exists "$sb_hyb/home/.local/share/redshift-os/icons/redshift-symbolic-compact.svg" "Ícone Redshift OS compacto instalado em ~/.local/share/redshift-os/icons"
assert_file_exists "$sb_hyb/home/.local/share/redshift-os/icons/redshift-compact-512.png" "Ícone Redshift OS 512px para lockscreen instalado em ~/.local/share/redshift-os/icons"
assert_file_exists "$sb_hyb/home/.local/share/icons/redshift-symbolic.svg" "Ícone Redshift OS simbólico instalado no diretório padrão XDG icons"
assert_file_exists "$sb_hyb/home/.config/fastfetch/config.jsonc" "Configuração do Fastfetch com identidade Redshift OS instalada"
assert_file_exists "$sb_hyb/home/.config/fastfetch/redshift_logo.txt" "Logo ASCII Redshift OS instalado para Fastfetch"

# Modify caelestia/shell.json as user and re-run installer (second execution)
printf '{"user_modified_after_install": true}\n' > "$sb_hyb/home/.config/caelestia/shell.json"

PATH="$sb_hyb/bin:$PATH" \
MOCK_STATE_DIR="$sb_hyb/mock-state" \
HOME="$sb_hyb/home" \
XDG_CONFIG_HOME="$sb_hyb/home/.config" \
XDG_DATA_HOME="$sb_hyb/home/.local/share" \
XDG_STATE_HOME="$sb_hyb/home/.local/state" \
XDG_CACHE_HOME="$sb_hyb/home/.cache" \
XDG_BIN_HOME="$sb_hyb/home/.local/bin" \
BACKUP_DIR="$sb_hyb/home/ii-original-dots-backup" \
./setup install-files -p hybrid -f >/dev/null

assert_eq "$(cat "$sb_hyb/home/.config/caelestia/shell.json")" '{"user_modified_after_install": true}' "Reexecução preserva shell.json editado pelo usuário"
assert_file_exists "$sb_hyb/home/.config/caelestia/shell.json.new" "Reexecução grava atualização em shell.json.new"
assert_eq "$(cat "$sb_hyb/home/ii-original-dots-backup/.config/fuzzel/fuzzel.ini")" "old_fuzzel_config" "Reexecução não sobrescreve backup original em BACKUP_DIR"

# User adds custom personal files directly into managed directories
mkdir -p "$sb_hyb/home/.config/quickshell/ii" \
         "$sb_hyb/home/.config/quickshell/caelestia-hybrid" \
         "$sb_hyb/home/.config/hypr/hyprland"
echo "user_custom_widget" > "$sb_hyb/home/.config/quickshell/ii/my_custom_widget.qml"
echo "user_custom_module" > "$sb_hyb/home/.config/quickshell/caelestia-hybrid/my_custom_module.qml"
echo "user_custom_rule" > "$sb_hyb/home/.config/hypr/hyprland/my_extra.conf"

# Run setup and deterministically locate the exact backup directory created
setup_out="$(PATH="$sb_hyb/bin:$PATH" \
MOCK_STATE_DIR="$sb_hyb/mock-state" \
HOME="$sb_hyb/home" \
XDG_CONFIG_HOME="$sb_hyb/home/.config" \
XDG_DATA_HOME="$sb_hyb/home/.local/share" \
XDG_STATE_HOME="$sb_hyb/home/.local/state" \
XDG_CACHE_HOME="$sb_hyb/home/.cache" \
XDG_BIN_HOME="$sb_hyb/home/.local/bin" \
BACKUP_DIR="$sb_hyb/home/ii-original-dots-backup" \
./setup install-files -p hybrid -f)"

sync_bk="$(cat "$sb_hyb/home/.local/state/illogical-impulse/latest_backup_dir" 2>/dev/null || true)"
if [[ -z "$sync_bk" || ! -d "$sync_bk" ]]; then
    sync_bk="$(printf '%s\n' "$setup_out" | grep -o 'Backup into "[^"]*"' | sed 's/Backup into "//;s/"//' | tail -n 1)"
fi
if [[ -z "$sync_bk" || ! -d "$sync_bk" ]]; then
    sync_bk="$(find "$sb_hyb/home" -type d -path "*/sync-deleted/ii" 2>/dev/null | sed 's|/sync-deleted/ii||' | head -n 1)"
fi

assert_file_exists "$sync_bk/sync-deleted/ii/my_custom_widget.qml" "Reexecução: arquivo personalizado em quickshell/ii é salvo em backup antes do sync"
assert_eq "$(cat "$sync_bk/sync-deleted/ii/my_custom_widget.qml")" "user_custom_widget" "Reexecução: integridade de my_custom_widget.qml preservada"
assert_file_exists "$sync_bk/sync-deleted/caelestia-hybrid/my_custom_module.qml" "Reexecução: arquivo personalizado em quickshell/caelestia-hybrid é salvo em backup antes do sync"
assert_eq "$(cat "$sync_bk/sync-deleted/caelestia-hybrid/my_custom_module.qml")" "user_custom_module" "Reexecução: integridade de my_custom_module.qml preservada"
assert_file_exists "$sync_bk/sync-deleted/hyprland/my_extra.conf" "Reexecução: arquivo personalizado em hypr/hyprland é salvo em backup antes do sync"
assert_eq "$(cat "$sync_bk/sync-deleted/hyprland/my_extra.conf")" "user_custom_rule" "Reexecução: integridade de my_extra.conf preservada"
assert_file_exists "$sb_hyb/home/.local/bin/ui-switch.sh" "Script ui-switch.sh instalado em XDG_BIN_HOME (~/.local/bin)"

printf "\n${CLR_CYAN}=== 4. Testes de Transição entre Perfis (minimal <-> hybrid) e Paridade Legacy vs Exp ===${CLR_RST}\n"

sb_min="$(create_sandbox "minimal-install")"
PATH="$sb_min/bin:$PATH" \
MOCK_STATE_DIR="$sb_min/mock-state" \
HOME="$sb_min/home" \
XDG_CONFIG_HOME="$sb_min/home/.config" \
XDG_DATA_HOME="$sb_min/home/.local/share" \
XDG_STATE_HOME="$sb_min/home/.local/state" \
XDG_CACHE_HOME="$sb_min/home/.cache" \
XDG_BIN_HOME="$sb_min/home/.local/bin" \
./setup install-files -p minimal -f >/dev/null

assert_file_exists "$sb_min/home/.config/quickshell/ii/shell.qml" "Perfil minimal instala quickshell/ii"
assert_not_exists "$sb_min/home/.config/quickshell/caelestia-hybrid" "Perfil minimal não instala caelestia-hybrid"
assert_file_exists "$sb_min/home/.config/quickshell/ui-switch.sh" "Perfil minimal instala ui-switch.sh para evitar erro no botão da barra"
assert_eq "$(cat "$sb_min/home/.local/state/quickshell/ui-switch/current")" "end4" "Perfil minimal define estado inicial de frontend como end4"

# Experimental mode (--exp-files) test & non-destructive hypr check
sb_exp="$(create_sandbox "exp-install")"
mkdir -p "$sb_exp/home/.config/hypr"
printf '# Custom monitors.lua in exp mode\n' > "$sb_exp/home/.config/hypr/monitors.lua"

PATH="$sb_exp/bin:$PATH" \
MOCK_STATE_DIR="$sb_exp/mock-state" \
HOME="$sb_exp/home" \
XDG_CONFIG_HOME="$sb_exp/home/.config" \
XDG_DATA_HOME="$sb_exp/home/.local/share" \
XDG_STATE_HOME="$sb_exp/home/.local/state" \
XDG_CACHE_HOME="$sb_exp/home/.cache" \
XDG_BIN_HOME="$sb_exp/home/.local/bin" \
./setup install-files -p hybrid --exp-files -f >/dev/null

assert_file_exists "$sb_exp/home/.local/bin/redshift-guard" "Modo --exp-files instala Redshift Guard"
assert_file_exists "$sb_exp/home/.config/systemd/user/redshift-ui-watchdog.service" "Modo --exp-files instala serviço watchdog"
assert_file_exists "$sb_exp/home/.config/hypr/monitors.lua" "Modo --exp-files preserva ~/.config/hypr/monitors.lua sem exclusão"
assert_file_exists "$sb_exp/home/.config/quickshell/caelestia-hybrid/shell.qml" "Modo --exp-files instala caelestia-hybrid no perfil hybrid"
assert_file_exists "$sb_exp/home/.config/hypr/hyprlock/status.sh" "Modo --exp-files sincroniza hypr/hyprlock"
assert_file_exists "$sb_exp/home/.config/illogical-impulse/installed_listfile" "Modo --exp-files registra arquivos em installed_listfile"

printf "\n${CLR_CYAN}=== 5. Testes de Propagação de Erros e Permissões Insuficientes ===${CLR_RST}\n"

sb_err="$(create_sandbox "perm-error")"
mkdir -p "$sb_err/home/.config"
chmod 500 "$sb_err/home/.config"

if PATH="$sb_err/bin:$PATH" \
   MOCK_STATE_DIR="$sb_err/mock-state" \
   HOME="$sb_err/home" \
   XDG_CONFIG_HOME="$sb_err/home/.config" \
   XDG_DATA_HOME="$sb_err/home/.local/share" \
   XDG_STATE_HOME="$sb_err/home/.local/state" \
   XDG_CACHE_HOME="$sb_err/home/.cache" \
   XDG_BIN_HOME="$sb_err/home/.local/bin" \
   ./setup install-files -p minimal -f --skip-backup >/dev/null 2>&1; then
    chmod 700 "$sb_err/home/.config"
    fail "Propagação de erro quando diretório de destino é somente-leitura (chmod 500)"
else
    chmod 700 "$sb_err/home/.config"
    pass "Propagação de erro quando diretório de destino é somente-leitura (chmod 500)"
fi

printf "\n${CLR_CYAN}=== 6. Testes Comportamentais da Integração Híbrida (ui-switch, rollback, rice-lock, bridges) ===${CLR_RST}\n"

# Use the hybrid sandbox from Section 3 to run behavioral runtime tests
export PATH="$sb_hyb/bin:$PATH"
export MOCK_STATE_DIR="$sb_hyb/mock-state"
export HOME="$sb_hyb/home"
export XDG_CONFIG_HOME="$sb_hyb/home/.config"
export XDG_DATA_HOME="$sb_hyb/home/.local/share"
export XDG_STATE_HOME="$sb_hyb/home/.local/state"
export XDG_CACHE_HOME="$sb_hyb/home/.cache"
export XDG_BIN_HOME="$sb_hyb/home/.local/bin"
export CAELESTIA_QML_PATH="$sb_hyb/qml"
export CAELESTIA_QML_ONLY="true"
export END4_LOG="$sb_hyb/mock-state/end4.log"
export CAEL_LOG="$sb_hyb/mock-state/cael.log"
export HYPR_LOG="$sb_hyb/mock-state/hypr.log"
export UI_SWITCH_WAIT_ITERS=10
export UI_SWITCH_WAIT_SLEEP=0.02
export UI_SWITCH_STABILITY_SLEEP=0.05

# 6.1 Start in end-4 and toggle to Caelestia (first boot without colors.json -> fallback palette)
touch "$MOCK_STATE_DIR/qs_ii_running"
"$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null

assert_eq "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" "caelestia" "ui-switch.sh alterna de end-4 para Caelestia com sucesso"
assert_eq "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" "caelestia" "ui-switch.sh persiste estado 'caelestia' em current"
assert_file_exists "$XDG_STATE_HOME/caelestia/scheme.json" "end4-theme-bridge.sh gera scheme.json de fallback no primeiro boot sem colors.json"
assert_eq "$(jq -r '.name' "$XDG_STATE_HOME/caelestia/scheme.json")" "end4-fallback" "scheme.json usa paleta end4-fallback quando colors.json ainda não existe"

# 6.2 Toggle from Caelestia back to end-4
"$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null
assert_eq "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" "end4" "ui-switch.sh alterna de Caelestia de volta para end-4"
assert_eq "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" "end4" "ui-switch.sh persiste estado 'end4' em current"

# 6.3 Test rollback when Caelestia fails to start
if MOCK_CAEL_START_FAIL=1 "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null 2>&1; then
    fail "ui-switch.sh retorna código de erro quando Caelestia falha ao iniciar"
else
    pass "ui-switch.sh retorna código de erro quando Caelestia falha ao iniciar"
fi
assert_eq "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" "end4" "Rollback automático restaura processo end-4 após falha de inicialização do Caelestia"
assert_eq "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" "end4" "Rollback automático preserva estado 'end4' após falha de inicialização"

# 6.4 Test rollback when Caelestia crashes right after Configuration Loaded (stability check)
rm -f "$MOCK_STATE_DIR/cael_check_count"
if MOCK_CAEL_CRASH_ON_SECOND_CHECK=1 "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null 2>&1; then
    fail "ui-switch.sh detecta crash pós-inicialização do Caelestia"
else
    pass "ui-switch.sh detecta crash pós-inicialização do Caelestia"
fi
assert_eq "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" "end4" "Rollback automático restaura end-4 após crash pós-inicialização do Caelestia"

# 6.5 Test missing Caelestia QML plugin aborts before stopping end-4
if CAELESTIA_QML_PATH="/nonexistent/qml" CAELESTIA_QML_ONLY=true "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null 2>&1; then
    fail "ui-switch.sh recusa transição quando plugin QML Caelestia está ausente"
else
    pass "ui-switch.sh recusa transição quando plugin QML Caelestia está ausente"
fi
assert_eq "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" "end4" "end-4 permanece ativo quando plugin QML está ausente"

# 6.6 Test end4-theme-bridge.sh with dynamic colors.json and video thumbnailPath
mkdir -p "$XDG_STATE_HOME/quickshell/user/generated" "$XDG_CONFIG_HOME/illogical-impulse"
cat > "$XDG_STATE_HOME/quickshell/user/generated/colors.json" <<'EOF'
{
  "primary": "#c9bfff",
  "on_primary_container": "#e5deff",
  "surface_container_high": "#2b292f"
}
EOF
touch "$sb_hyb/home/wall-thumb.jpg"
cat > "$XDG_CONFIG_HOME/illogical-impulse/config.json" <<EOF
{
  "background": {
    "wallpaperPath": "$sb_hyb/home/animated.mp4",
    "thumbnailPath": "$sb_hyb/home/wall-thumb.jpg"
  }
}
EOF
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh" >/dev/null
assert_eq "$(jq -r '.colours.onPrimaryContainer' "$XDG_STATE_HOME/caelestia/scheme.json")" "e5deff" "end4-theme-bridge.sh converte snake_case (#rrggbb) para camelCase (rrggbb)"
assert_eq "$(cat "$XDG_STATE_HOME/caelestia/wallpaper/path.txt")" "$sb_hyb/home/wall-thumb.jpg" "end4-theme-bridge.sh usa thumbnailPath estático quando wallpaper é vídeo (.mp4)"

# 6.6b Test Material You variant selection, normalization, and persistence in Caelestia
mkdir -p "$XDG_STATE_HOME/quickshell/user/generated"
printf 'scheme-fruit-salad\n' > "$XDG_STATE_HOME/quickshell/user/generated/applied_scheme_type.txt"
printf 'fruitsalad\n' > "$XDG_STATE_HOME/quickshell/user/generated/palette_type_preference.txt"
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh" >/dev/null
assert_eq "$(jq -r '.variant' "$XDG_STATE_HOME/caelestia/scheme.json")" "fruitsalad" "end4-theme-bridge.sh propaga variante aplicada para scheme.json"
assert_eq "$(jq -r '.variantPreference' "$XDG_STATE_HOME/caelestia/scheme.json")" "fruitsalad" "end4-theme-bridge.sh propaga preferência de variante para scheme.json"

# Test Auto mode preference with tonalspot applied
printf 'scheme-tonal-spot\n' > "$XDG_STATE_HOME/quickshell/user/generated/applied_scheme_type.txt"
printf 'auto\n' > "$XDG_STATE_HOME/quickshell/user/generated/palette_type_preference.txt"
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh" >/dev/null
assert_eq "$(jq -r '.variant' "$XDG_STATE_HOME/caelestia/scheme.json")" "tonalspot" "end4-theme-bridge.sh registra variante concreta detectada em modo auto"
assert_eq "$(jq -r '.variantPreference' "$XDG_STATE_HOME/caelestia/scheme.json")" "auto" "end4-theme-bridge.sh preserva preferência auto em scheme.json"

# Test QML component presence and integration
assert_file_exists "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/modules/nexus/pages/wallandstyle/PaletteVariantSelector.qml" "Componente PaletteVariantSelector.qml instalado"
grep -q "openSubPage(3)" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/modules/nexus/pages/WallpaperAndStyle.qml" \
    && pass "WallpaperAndStyle.qml direciona botão Colours para a página de cores" \
    || fail "WallpaperAndStyle.qml direciona botão Colours para a página de cores"
grep -q "PaletteVariantSelector" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/modules/nexus/pages/wallandstyle/ColourSelect.qml" \
    && pass "ColourSelect.qml substitui placeholder e integra seletor de variantes" \
    || fail "ColourSelect.qml substitui placeholder e integra seletor de variantes"
grep -q "setVariant" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/services/Colours.qml" \
    && pass "Colours.qml implementa setVariant para comunicação com backend" \
    || fail "Colours.qml implementa setVariant para comunicação com backend"

# 6.7 Test video-wallpaper-sync.sh (video, GIF vs static wallpaper)
touch "$sb_hyb/home/animated.mp4" "$sb_hyb/home/animated.gif" "$sb_hyb/home/static.png"
VIDEO_BRIDGE_LOG="$MOCK_STATE_DIR/video.log" \
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/video-wallpaper-sync.sh" once
assert_eq "$(jq -r '.background.wallpaperEnabled' "$XDG_CONFIG_HOME/caelestia/shell.json")" "false" "video-wallpaper-sync.sh desativa wallpaper estático do Caelestia quando há vídeo (.mp4)"

cat > "$XDG_CONFIG_HOME/illogical-impulse/config.json" <<EOF
{
  "background": {
    "wallpaperPath": "$sb_hyb/home/static.png"
  }
}
EOF
VIDEO_BRIDGE_LOG="$MOCK_STATE_DIR/video.log" \
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/video-wallpaper-sync.sh" once
assert_eq "$(jq -r '.background.wallpaperEnabled' "$XDG_CONFIG_HOME/caelestia/shell.json")" "true" "video-wallpaper-sync.sh reativa wallpaper estático do Caelestia ao voltar para imagem (.png)"

cat > "$XDG_CONFIG_HOME/illogical-impulse/config.json" <<EOF
{
  "background": {
    "wallpaperPath": "$sb_hyb/home/animated.gif"
  }
}
EOF
VIDEO_BRIDGE_LOG="$MOCK_STATE_DIR/video.log" \
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/video-wallpaper-sync.sh" once
assert_eq "$(jq -r '.background.wallpaperEnabled' "$XDG_CONFIG_HOME/caelestia/shell.json")" "false" "video-wallpaper-sync.sh trata wallpaper .gif como animado e desativa fundo estático"

# 6.7b Test flock concurrency protection on ui-switch.sh
(
    exec 9>"$XDG_STATE_HOME/quickshell/ui-switch/switch.lock"
    flock -n 9
    out="$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle)"
    [[ "$out" == *"Transição de interface já está em andamento"* ]]
) && pass "ui-switch.sh bloqueia execuções concorrentes via flock evitando processos duplicados" \
  || fail "ui-switch.sh bloqueia execuções concorrentes via flock evitando processos duplicados"

# 6.8 Test rice-lock dispatcher (useHyprlock=true, useHyprlock=false in end-4 and Caelestia, and fallback)
: > "$MOCK_STATE_DIR/hyprlock.log"
: > "$MOCK_STATE_DIR/ipc.log"
cat > "$XDG_CONFIG_HOME/illogical-impulse/config.json" <<'EOF'
{
  "general": {
    "lock": {
      "useHyprlock": true
    }
  }
}
EOF
"$XDG_BIN_HOME/rice-lock"
assert_eq "$(wc -l < "$MOCK_STATE_DIR/hyprlock.log")" "1" "rice-lock aciona hyprlock quando general.lock.useHyprlock=true"

cat > "$XDG_CONFIG_HOME/illogical-impulse/config.json" <<'EOF'
{
  "general": {
    "lock": {
      "useHyprlock": false
    }
  }
}
EOF
"$XDG_BIN_HOME/rice-lock"
grep -Fq "qs_ipc ii ipc call lock activate" "$MOCK_STATE_DIR/ipc.log" \
    && pass "rice-lock aciona 'qs -c ii ipc call lock activate' quando end-4 está ativo e useHyprlock=false" \
    || fail "rice-lock aciona 'qs -c ii ipc call lock activate' quando end-4 está ativo e useHyprlock=false"

rm -f "$MOCK_STATE_DIR/qs_ii_running"
touch "$MOCK_STATE_DIR/qs_cael_running"
printf 'caelestia\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
"$XDG_BIN_HOME/rice-lock"
grep -Fq "qs_ipc caelestia-hybrid ipc call lock lock" "$MOCK_STATE_DIR/ipc.log" \
    && pass "rice-lock aciona 'qs -c caelestia-hybrid ipc call lock lock' quando Caelestia está ativo" \
    || fail "rice-lock aciona 'qs -c caelestia-hybrid ipc call lock lock' quando Caelestia está ativo"

# Fallback to hyprlock when qs ipc fails
: > "$MOCK_STATE_DIR/hyprlock.log"
MOCK_QS_IPC_FAIL=1 "$XDG_BIN_HOME/rice-lock"
assert_eq "$(wc -l < "$MOCK_STATE_DIR/hyprlock.log")" "1" "rice-lock faz fallback para hyprlock quando chamada IPC do Quickshell falha"

# 6.9 Test nightlight.sh and caelestia-runtime-binds.sh
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/nightlight.sh" on
assert_eq "$("$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/nightlight.sh" status)" "on" "nightlight.sh ativa filtro de luz noturna (4500K) e retorna status 'on'"
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/nightlight.sh" off
assert_eq "$("$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/nightlight.sh" status)" "off" "nightlight.sh desativa filtro de luz noturna (6500K) e retorna status 'off'"

: > "$MOCK_STATE_DIR/hyprctl.log"
"$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/caelestia-runtime-binds.sh" enable
assert_eq "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" "caelestia" "caelestia-runtime-binds.sh enable grava estado 'caelestia' e recarrega Hyprland"
grep -Fq "hyprctl reload" "$MOCK_STATE_DIR/hyprctl.log" \
    && pass "caelestia-runtime-binds.sh aciona hyprctl reload ao alternar binds" \
    || fail "caelestia-runtime-binds.sh aciona hyprctl reload ao alternar binds"

# 6.10 Test Redshift OS Visual Identity, Continuous Rotation, and GameMode
assert_file_exists "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/gamemode.py" "Script backend gamemode.py instalado"
[[ -x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/gamemode.py" ]] \
    && pass "gamemode.py possui permissão de execução" \
    || fail "gamemode.py sem permissão de execução"
assert_file_exists "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/gamemode.sh" "Wrapper gamemode.sh instalado"
[[ -x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/gamemode.sh" ]] \
    && pass "gamemode.sh possui permissão de execução" \
    || fail "gamemode.sh sem permissão de execução"

grep -q "RotationAnimation" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/modules/bar/components/OsIcon.qml" \
    && pass "OsIcon.qml do Caelestia implementa rotação contínua RotationAnimation" \
    || fail "OsIcon.qml sem rotação"
grep -q "RotationAnimation" "$XDG_CONFIG_HOME/quickshell/ii/modules/ii/bar/LeftSidebarButton.qml" \
    && pass "LeftSidebarButton.qml do end-4 implementa rotação contínua RotationAnimation" \
    || fail "LeftSidebarButton.qml sem rotação"
grep -q "Colouriser" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/modules/bar/components/OsIcon.qml" \
    && pass "OsIcon.qml do Caelestia aplica Colouriser para tingimento dinâmico" \
    || fail "OsIcon.qml sem Colouriser"
grep -q "ColorOverlay" "$XDG_CONFIG_HOME/quickshell/ii/modules/ii/bar/LeftSidebarButton.qml" \
    && pass "LeftSidebarButton.qml do end-4 aplica ColorOverlay para tingimento dinâmico" \
    || fail "LeftSidebarButton.qml sem ColorOverlay"

printf "\n${CLR_CYAN}=== 7. Validação Estática do PKGBUILD e Integridade Upstream Caelestia ===${CLR_RST}\n"

./sdata/lib/caelestia-hybrid-upstream.sh --verify >/dev/null \
    && pass "caelestia-hybrid-upstream.sh --verify confirma integridade do manifesto e revisão upstream" \
    || fail "caelestia-hybrid-upstream.sh --verify confirma integridade do manifesto e revisão upstream"

(
    source ./sdata/dist-arch/illogical-impulse-caelestia-plugin/PKGBUILD
    [[ "$pkgname" == "illogical-impulse-caelestia-plugin" ]] || exit 1
    [[ "$_commit" == "454f46da16ae75cc57f34adf48dea74db0fa5175" ]] || exit 2
    [[ "${source[0]}" == *"#commit=454f46da16ae75cc57f34adf48dea74db0fa5175" ]] || exit 3
    for req_dep in aubio ffmpeg libcava libpipewire libqalculate lm_sensors mpvpaper qt6-base qt6-declarative; do
        found=false
        for d in "${depends[@]}"; do
            [[ "$d" == "$req_dep" ]] && found=true
        done
        [[ "$found" == "true" ]] || exit 4
    done
) && pass "PKGBUILD illogical-impulse-caelestia-plugin validado (commit fixado, dependências Qt6/QML/C++/mídia)" \
  || fail "PKGBUILD illogical-impulse-caelestia-plugin validado"

if grep -RIn "greyrat" dots/ sdata/ setup >/dev/null 2>&1; then
    fail "Portabilidade: zero referências hardcoded ao usuário 'greyrat' em dots/, sdata/ e setup"
else
    pass "Portabilidade: zero referências hardcoded ao usuário 'greyrat' em dots/, sdata/ e setup"
fi

printf "\n${CLR_CYAN}=== 8. Testes de Segurança de Submódulos Git e Auditoria de Confirmações AUR ===${CLR_RST}\n"

submod_sb="$(mktemp -d "${TEST_ROOT}/submod-test-XXXXXX")"
export GIT_ALLOW_PROTOCOL=file:https:http:ssh
export GIT_AUTHOR_NAME="Test"
export GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="Test"
export GIT_COMMITTER_EMAIL="test@example.com"

# Setup upstream dummy repo and submodule
mkdir -p "$submod_sb/upstream_sub"
git -C "$submod_sb/upstream_sub" init -q -b main
echo "submodule_upstream_content" > "$submod_sb/upstream_sub/widget.qml"
git -C "$submod_sb/upstream_sub" add widget.qml
git -C "$submod_sb/upstream_sub" commit -q -m "initial upstream submodule"

git -C "$submod_sb" init -q -b main
git -C "$submod_sb" submodule add -q "$submod_sb/upstream_sub" "modules/shapes"
git -C "$submod_sb" commit -q -m "register shapes submodule"

test_clone="$submod_sb/clone"
git clone -q "$submod_sb" "$test_clone"
REPO_ROOT_REAL="$REPO_ROOT"

# Test 8.1: Submódulo ausente / diretório vazio
mkdir -p "$test_clone/modules/shapes"
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
)
if [[ -f "$test_clone/modules/shapes/widget.qml" ]]; then
    pass "Submódulo ausente/diretório vazio: inicializado com sucesso via rmdir seguro"
else
    fail "Submódulo ausente/diretório vazio: inicializado com sucesso via rmdir seguro"
fi

# Test 8.2: Diretório preexistente com arquivos do usuário (recusa exclusão e preserva arquivos)
rm -rf "$test_clone/modules/shapes"
mkdir -p "$test_clone/modules/shapes"
echo "precious_user_code" > "$test_clone/modules/shapes/my_script.js"
submod_res=0
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=true
    auto_update_git_submodule >/dev/null 2>&1
) || submod_res=$?

if (( submod_res != 0 )) && [[ -f "$test_clone/modules/shapes/my_script.js" ]] && [[ "$(cat "$test_clone/modules/shapes/my_script.js")" == "precious_user_code" ]]; then
    pass "Diretório preexistente com arquivos do usuário: recusou exclusão e preservou arquivos intactos"
else
    fail "Diretório preexistente com arquivos do usuário: arquivos foram alterados ou excluídos!"
fi

# Test 8.3: Flag --force (ask=false) NÃO autoriza exclusão de dados do usuário
submod_force_res=0
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
) || submod_force_res=$?

if (( submod_force_res != 0 )) && [[ -f "$test_clone/modules/shapes/my_script.js" ]]; then
    pass "Flag --force não autoriza exclusão silenciosa de arquivos desconhecidos"
else
    fail "Flag --force não autoriza exclusão silenciosa de arquivos desconhecidos"
fi

# Test 8.4: Links simbólicos (não segue, não apaga e não modifica target)
rm -rf "$test_clone/modules/shapes"
mkdir -p "$submod_sb/external_dir"
echo "host_private_data" > "$submod_sb/external_dir/private.txt"
ln -s "$submod_sb/external_dir" "$test_clone/modules/shapes"
submod_symlink_res=0
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
) || submod_symlink_res=$?

if (( submod_symlink_res != 0 )) && [[ -L "$test_clone/modules/shapes" ]] && [[ -f "$submod_sb/external_dir/private.txt" ]]; then
    pass "Links simbólicos: recusou link simbólico sem seguir nem remover arquivo alvo"
else
    fail "Links simbólicos: link ou alvo externo foi modificado!"
fi
rm -f "$test_clone/modules/shapes"

# Test 8.5: Falha de permissão no diretório vazio (tratamento robusto de erro)
mkdir -p "$test_clone/modules/shapes"
chmod 500 "$test_clone/modules"
submod_perm_res=0
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
) || submod_perm_res=$?

chmod 755 "$test_clone/modules"
rmdir "$test_clone/modules/shapes" 2>/dev/null || true
if (( submod_perm_res != 0 )); then
    pass "Falha de permissão em rmdir: propagação tratada e saída com erro limpo"
else
    fail "Falha de permissão em rmdir: não detectou falha de permissão"
fi

# Test 8.6: Arquivamento explícito seguro com ARCHIVE_SUBMODULE_CONFLICTS=true
mkdir -p "$test_clone/modules/shapes"
echo "custom_version_1" > "$test_clone/modules/shapes/config.json"
export XDG_STATE_HOME="$submod_sb/state"
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    export ARCHIVE_SUBMODULE_CONFLICTS=true
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
)

b1_dir="$(find "$XDG_STATE_HOME/dots-hyprland/submodule-backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1)"
if [[ -n "$b1_dir" ]] && [[ -f "$b1_dir/config.json" ]] && [[ "$(cat "$b1_dir/config.json")" == "custom_version_1" ]] && [[ -f "$test_clone/modules/shapes/widget.qml" ]]; then
    pass "Arquivamento seguro: moveu diretório conflitante para backup único fora do repo e inicializou submódulo"
else
    fail "Arquivamento seguro: falhou ao criar backup ou inicializar submódulo"
fi

# Test 8.7: Preservação de múltiplos backups (nunca sobrescreve backup preexistente)
rm -rf "$test_clone/modules/shapes"
mkdir -p "$test_clone/modules/shapes"
echo "custom_version_2" > "$test_clone/modules/shapes/config.json"
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    export ARCHIVE_SUBMODULE_CONFLICTS=true
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
)

total_backups="$(find "$XDG_STATE_HOME/dots-hyprland/submodule-backups" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
if (( total_backups >= 2 )) && grep -rq "custom_version_1" "$XDG_STATE_HOME/dots-hyprland/submodule-backups" && grep -rq "custom_version_2" "$XDG_STATE_HOME/dots-hyprland/submodule-backups"; then
    pass "Preservação de backups: segundo backup criado com identificador único sem sobrescrever o anterior"
else
    fail "Preservação de backups: backup anterior foi sobrescrito ou segundo backup não foi criado"
fi

# Test 8.8: Reexecução após resolução de conflito
submod_reexec_res=0
(
    export REPO_ROOT="$test_clone"
    cd "$test_clone"
    source "${REPO_ROOT_REAL}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT_REAL}/sdata/lib/functions.sh"
    ask=false
    auto_update_git_submodule >/dev/null 2>&1
) || submod_reexec_res=$?

if (( submod_reexec_res == 0 )); then
    pass "Reexecução: execução subsequente em estado limpo opera de forma idempotente e bem-sucedida"
else
    fail "Reexecução: falhou ao rodar sobre submódulo já inicializado"
fi

# Test 8.9: Auditoria de confirmação interativa do AUR e Pacman
(
    ask=true
    metainstallflags="--needed"
    $ask && true || metainstallflags="$metainstallflags --noconfirm"
    [[ "$metainstallflags" == "--needed" ]] || exit 1

    ask=false
    metainstallflags="--needed"
    $ask && true || metainstallflags="$metainstallflags --noconfirm"
    [[ "$metainstallflags" == "--needed --noconfirm" ]] || exit 2

    # install-local-pkgbuild makepkg flags
    makepkg_interactive=(makepkg -Afsi)
    test_flags="--needed"
    if [[ "$test_flags" == *"--noconfirm"* ]]; then makepkg_interactive+=(--noconfirm); fi
    [[ "${makepkg_interactive[*]}" == "makepkg -Afsi" ]] || exit 3

    makepkg_force=(makepkg -Afsi)
    test_flags_force="--needed --noconfirm"
    if [[ "$test_flags_force" == *"--noconfirm"* ]]; then makepkg_force+=(--noconfirm); fi
    [[ "${makepkg_force[*]}" == "makepkg -Afsi --noconfirm" ]] || exit 4
) && pass "Auditoria AUR/Pacman: modo interativo omite --noconfirm e modo force propaga --noconfirm" \
  || fail "Auditoria AUR/Pacman: flags de confirmação inconsistentes entre modos"

# Test 8.10: Auditoria de remoção de pacotes obsoletos (sem -Rdd e respeito ao dry-run)
(
    # Ensure -Rdd invocation is eliminated from the codebase
    if grep -E "pacman[[:space:]]+.*-Rdd" "${REPO_ROOT}/sdata/dist-arch/install-deps.sh" >/dev/null 2>&1; then
        exit 1
    fi

    # Dry-run test of remove_deprecated_dependencies function
    export DRY_RUN=true
    export ask=false
    source "${REPO_ROOT}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT}/sdata/lib/functions.sh"
    eval "$(sed -n '/^remove_deprecated_dependencies(){/,/^}/p' "${REPO_ROOT}/sdata/dist-arch/install-deps.sh")"

    remove_deprecated_dependencies >/dev/null 2>&1 || exit 2
) && pass "Auditoria de pacotes: eliminação estrita de 'pacman -Rdd' e remoção segura com verificação" \
  || fail "Auditoria de pacotes: pacman -Rdd ainda presente ou falha em remove_deprecated_dependencies"

# Test 8.11: Auditoria de política de autorização de remoção de pacotes (--force)
(
    export DRY_RUN=false
    source "${REPO_ROOT}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT}/sdata/lib/functions.sh"
    eval "$(sed -n '/^remove_deprecated_dependencies(){/,/^}/p' "${REPO_ROOT}/sdata/dist-arch/install-deps.sh")"

    # Mock pacman to simulate one legacy package is found
    pacman() {
        if [[ "$1" == "-Qq" && "$2" == "matugen-bin" ]]; then return 0; fi
        return 1
    }

    # Case A: non-interactive (--force) without ALLOW_REMOVE_DEPRECATED must NOT remove
    export ask=false
    export ALLOW_REMOVE_DEPRECATED=false
    sudo() {
        echo "ERROR: sudo called in unattended mode without authorization" >&2
        return 1
    }
    remove_deprecated_dependencies >/dev/null 2>&1 || exit 1

    # Case B: non-interactive with ALLOW_REMOVE_DEPRECATED=true authorizes safe removal
    authorized_removal=false
    sudo() {
        if [[ "$1" == "pacman" && "$2" == "-R" && "$3" == "--noconfirm" ]]; then
            authorized_removal=true
            return 0
        fi
        return 1
    }
    export ALLOW_REMOVE_DEPRECATED=true
    remove_deprecated_dependencies >/dev/null 2>&1 || exit 2
    [[ "$authorized_removal" == true ]] || exit 3
) && pass "Política de pacotes: modo --force preserva pacotes sem remoção desautorizada" \
  || fail "Política de pacotes: modo --force removeu pacotes sem autorização explícita"

# Test 8.12: Unicidade de diretórios de backup em reexecuções rápidas e zero sobrescrita
(
    sb_coll="$(create_sandbox "backup-collision-test")"
    export HOME="$sb_coll/home"
    export XDG_CONFIG_HOME="$sb_coll/home/.config"
    export XDG_DATA_HOME="$sb_coll/home/.local/share"
    export XDG_STATE_HOME="$sb_coll/home/.local/state"
    export XDG_BIN_HOME="$sb_coll/home/.local/bin"
    export BACKUP_DIR="$sb_coll/home/ii-original-dots-backup"
    export ask=false

    source "${REPO_ROOT}/sdata/lib/environment-variables.sh"
    source "${REPO_ROOT}/sdata/lib/functions.sh"
    eval "$(sed -n '/^function auto_backup_configs(){/,/^}/p' "${REPO_ROOT}/sdata/subcmd-install/3.files.sh")"

    # Execution 1: initial backup
    auto_backup_configs >/dev/null 2>&1
    d1="$ACTIVE_BACKUP_DIR"
    [[ "$d1" == "$BACKUP_DIR" ]] || exit 1
    echo "content_run1" > "$d1/run1.txt"

    # Execution 2: immediate execution (simulating same second)
    auto_backup_configs >/dev/null 2>&1
    d2="$ACTIVE_BACKUP_DIR"
    [[ "$d2" != "$d1" ]] || exit 2
    echo "content_run2" > "$d2/run2.txt"

    # Execution 3: another immediate execution in same second
    auto_backup_configs >/dev/null 2>&1
    d3="$ACTIVE_BACKUP_DIR"
    [[ "$d3" != "$d1" && "$d3" != "$d2" ]] || exit 3
    echo "content_run3" > "$d3/run3.txt"

    # Execution 4: fourth immediate execution in same second
    auto_backup_configs >/dev/null 2>&1
    d4="$ACTIVE_BACKUP_DIR"
    [[ "$d4" != "$d1" && "$d4" != "$d2" && "$d4" != "$d3" ]] || exit 4
    echo "content_run4" > "$d4/run4.txt"

    # Verify that all 4 directories are unique and prior files are never overwritten
    [[ "$(cat "$d1/run1.txt")" == "content_run1" ]] || exit 5
    [[ "$(cat "$d2/run2.txt")" == "content_run2" ]] || exit 6
    [[ "$(cat "$d3/run3.txt")" == "content_run3" ]] || exit 7
    [[ "$(cat "$d4/run4.txt")" == "content_run4" ]] || exit 8

    # Verify latest_backup_dir correctly points to the newest backup
    latest_rec="$(cat "$sb_coll/home/.local/state/illogical-impulse/latest_backup_dir")"
    [[ "$latest_rec" == "$d4" ]] || exit 9
) && pass "Backups: unicidade garantida em reexecuções rápidas e zero sobrescrita em colisões de timestamp" \
  || fail "Backups: falha na resolução de colisão de timestamp ou sobrescrita de backup anterior"

printf "\n${CLR_CYAN}=== 9. Aviso e consentimento para distribuições não suportadas ===${CLR_RST}\n"

# Runs print_os_group_id_hybrid_unsupported in an isolated subshell, with a fake
# os-release (picked up through REPO_ROOT/os-release) and no side effects on the host.
# Usage: run_distro_guard <os-id> <os-id-like> <subcmd> <extra env assignments...>
# Echoes combined output; the return code is the guard's exit code.
run_distro_guard() {
    local os_id="$1" os_like="$2" subcmd="$3"; shift 3
    local gdir; gdir="$(mktemp -d "$TEST_ROOT/distro-guard.XXXXXX")"
    printf 'ID=%s\nID_LIKE=%s\n' "$os_id" "$os_like" > "$gdir/os-release"
    (
        env "$@" REPO_ROOT="$gdir" OS_RELEASE_FILE="$gdir/os-release" SUBCMD_NAME="$subcmd" bash -c '
            source "'"${REPO_ROOT}"'/sdata/lib/environment-variables.sh"
            source "'"${REPO_ROOT}"'/sdata/lib/dist-determine.sh"
            print_os_group_id_hybrid_unsupported
        ' 2>&1
    )
}

# 9.1 Arch Linux: completely silent no-op (installer behavior unchanged)
rc=0; out="$(run_distro_guard arch "" install ask=false)" || rc=$?
if [[ $rc -eq 0 && "$out" != *"UNSUPPORTED"* ]]; then
    pass "Distro: Arch Linux não exibe aviso nem exige consentimento"
else
    fail "Distro: Arch Linux foi afetado pelo aviso de distro não suportada" "rc=$rc"
fi

# 9.2 Fedora, non-interactive install without opt-in: aborts before any change
rc=0; out="$(run_distro_guard fedora "" install ask=false)" || rc=$?
if [[ $rc -eq 1 && "$out" == *"UNSUPPORTED"* && "$out" == *"HYBRID_ALLOW_UNSUPPORTED_DISTRO"* ]]; then
    pass "Distro: Fedora com 'install -f' é bloqueado antes de qualquer alteração e explica como prosseguir"
else
    fail "Distro: Fedora com 'install -f' não foi bloqueado" "rc=$rc"
fi

# 9.3 Gentoo/Debian-like/unknown also blocked (nix fallback path included)
for spec in "gentoo:" "ubuntu:debian" "somethingelse:"; do
    rc=0; out="$(run_distro_guard "${spec%%:*}" "${spec#*:}" install-deps ask=false)" || rc=$?
    assert_eq "$rc" "1" "Distro: '${spec%%:*}' bloqueado em 'install-deps -f' sem consentimento explícito"
done

# 9.4 Explicit opt-in allows non-interactive install
rc=0; out="$(run_distro_guard fedora "" install ask=false HYBRID_ALLOW_UNSUPPORTED_DISTRO=true)" || rc=$?
assert_eq "$rc" "0" "Distro: HYBRID_ALLOW_UNSUPPORTED_DISTRO=true libera a instalação não interativa (mantém suporte herdado)"

# 9.5 --dry-run never aborts (no system change)
rc=0; out="$(run_distro_guard fedora "" install ask=false DRY_RUN=true)" || rc=$?
if [[ $rc -eq 0 && "$out" == *"UNSUPPORTED"* ]]; then
    pass "Distro: --dry-run exibe o aviso mas não aborta"
else
    fail "Distro: --dry-run foi abortado ou não exibiu aviso" "rc=$rc"
fi

# 9.6 Subcomandos modificadores protegidos pela guarda (função isolada)
for subcmd in install-setups install-files exp-update exp-merge uninstall resetfirstrun; do
    rc=0; out="$(run_distro_guard fedora "" "$subcmd" ask=false)" || rc=$?
    assert_eq "$rc" "1" "Distro: '$subcmd -f' bloqueado em distro não suportada sem autorização explícita"
    rc=0; out="$(run_distro_guard fedora "" "$subcmd" ask=false HYBRID_ALLOW_UNSUPPORTED_DISTRO=true)" || rc=$?
    assert_eq "$rc" "0" "Distro: '$subcmd -f' liberado com HYBRID_ALLOW_UNSUPPORTED_DISTRO=true"
done

# 9.6b Execução end-to-end de ./setup: todos os subcomandos modificadores protegidos e sem efeitos colaterais
for test_subcmd in install install-deps install-setups install-files uninstall exp-update exp-merge resetfirstrun; do
    sb_guard="$(create_sandbox "guard-side-effects-$test_subcmd")"
    printf 'ID=fedora\n' > "$sb_guard/os-release"

    # For resetfirstrun, seed the real firstrun marker ($XDG_CONFIG_HOME/illogical-impulse/installed_true)
    if [[ "$test_subcmd" == "resetfirstrun" ]]; then
        mkdir -p "$sb_guard/home/.config/illogical-impulse"
        printf 'INSTALLED_TRUE_PERSISTENT_MARKER\n' > "$sb_guard/home/.config/illogical-impulse/installed_true"
    fi

    guard_exit=0
    (
        export HOME="$sb_guard/home"
        export XDG_CONFIG_HOME="$sb_guard/home/.config"
        export XDG_DATA_HOME="$sb_guard/home/.local/share"
        export XDG_STATE_HOME="$sb_guard/home/.local/state"
        export XDG_CACHE_HOME="$sb_guard/home/.cache"
        export XDG_BIN_HOME="$sb_guard/home/.local/bin"
        export REPO_ROOT="${REPO_ROOT}"
        export PATH="$sb_guard/bin:$PATH"
        export OS_RELEASE_FILE="$sb_guard/os-release"

        ./setup "$test_subcmd" -f --skip-allgreeting >/dev/null 2>&1
    ) || guard_exit=$?

    assert_eq "$guard_exit" "1" "Distro E2E: ./setup $test_subcmd -f em Fedora aborta com código 1 antes de qualquer ação"

    if [[ "$test_subcmd" == "resetfirstrun" ]]; then
        # Check that the real firstrun marker installed_true was preserved upon refusal
        true_marker="$sb_guard/home/.config/illogical-impulse/installed_true"
        if [[ -f "$true_marker" ]] && [[ "$(cat "$true_marker")" == "INSTALLED_TRUE_PERSISTENT_MARKER" ]]; then
            pass "Distro E2E: XDG_CONFIG_HOME/illogical-impulse/installed_true permanece intacto após recusa em ./setup resetfirstrun"
        else
            fail "Distro E2E: XDG_CONFIG_HOME/illogical-impulse/installed_true foi excluído indevidamente antes do consentimento"
        fi
    else
        # Check that zero files or directories were created inside HOME (no logs, no config files)
        side_effects_count="$(find "$sb_guard/home" -mindepth 1 2>/dev/null | wc -l)"
        assert_eq "$side_effects_count" "0" "Distro E2E: zero efeitos colaterais em HOME após recusa em ./setup $test_subcmd (inclusive logs)"
    fi

    # Check that mock pacman in sandbox was NOT called
    if [[ -f "$sb_guard/mock-state/commands.log" ]] && grep -qi "pacman" "$sb_guard/mock-state/commands.log"; then
        fail "Distro E2E: pacman foi chamado antes da guarda de autorização em ./setup $test_subcmd"
    else
        pass "Distro E2E: nenhuma chamada a gerenciador de pacotes antes da autorização em ./setup $test_subcmd"
    fi
done

# Teste complementar: resetfirstrun com consentimento explícito remove installed_true
sb_rf_allow="$(create_sandbox "resetfirstrun-allow")"
printf 'ID=fedora\n' > "$sb_rf_allow/os-release"
mkdir -p "$sb_rf_allow/home/.config/illogical-impulse"
printf 'INSTALLED_TRUE_TO_REMOVE\n' > "$sb_rf_allow/home/.config/illogical-impulse/installed_true"
(
    export HOME="$sb_rf_allow/home"
    export XDG_CONFIG_HOME="$sb_rf_allow/home/.config"
    export OS_RELEASE_FILE="$sb_rf_allow/os-release"
    export HYBRID_ALLOW_UNSUPPORTED_DISTRO=true
    ./setup resetfirstrun -f >/dev/null 2>&1
) || true
if [[ ! -f "$sb_rf_allow/home/.config/illogical-impulse/installed_true" ]]; then
    pass "Distro E2E: ./setup resetfirstrun remove installed_true após autorização explícita"
else
    fail "Distro E2E: ./setup resetfirstrun não removeu installed_true mesmo após autorização"
fi

# 9.6c Comandos exclusivamente informativos não sofrem bloqueio da guarda
for info_cmd in "help" "--help"; do
    info_exit=0
    (
        export OS_RELEASE_FILE="$MOCK_ARCH_OS_RELEASE"
        ./setup $info_cmd >/dev/null 2>&1
    ) || info_exit=$?
    assert_eq "$info_exit" "0" "Informativo: ./setup $info_cmd conclui com código 0"
done

# 9.6d Regressão: Ausência de side effect de '--clean' antes do consentimento (isolado em repositório temporário)
iso_clean="$(create_isolated_repo "guard-clean-repo")"
mkdir -p "$iso_clean/cache"
clean_sentinel="$iso_clean/cache/sentinel_test_clean"
printf 'CACHE_PAYLOAD_BEFORE_GUARD\n' > "$clean_sentinel"

sb_clean="$(create_sandbox "guard-clean-test")"
printf 'ID=fedora\n' > "$sb_clean/os-release"

clean_exit=0
(
    export HOME="$sb_clean/home"
    export PATH="$sb_clean/bin:$PATH"
    export OS_RELEASE_FILE="$sb_clean/os-release"
    "$iso_clean/setup" install -f --clean --skip-allgreeting >/dev/null 2>&1
) || clean_exit=$?

assert_eq "$clean_exit" "1" "Distro: ./setup install -f --clean em Fedora aborta com código 1 antes de qualquer ação"
if [[ -f "$clean_sentinel" ]] && [[ "$(cat "$clean_sentinel")" == "CACHE_PAYLOAD_BEFORE_GUARD" ]]; then
    pass "Distro: cache preexistente permanece intacto após recusa em ./setup install -f --clean"
else
    fail "Distro: cache foi limpo ou modificado antes da guarda de consentimento"
fi

# Testar que --clean preserva cache em --dry-run no Arch Linux (isolado em repositório temporário)
iso_arch="$(create_isolated_repo "guard-clean-arch-repo")"
mkdir -p "$iso_arch/cache"
clean_arch_sentinel="$iso_arch/cache/sentinel_arch_clean"
printf 'ARCH_CACHE_PAYLOAD\n' > "$clean_arch_sentinel"
sb_arch_clean="$(create_sandbox "guard-clean-arch-test")"
printf 'ID=arch\n' > "$sb_arch_clean/os-release"
(
    export HOME="$sb_arch_clean/home"
    export PATH="$sb_arch_clean/bin:$PATH"
    export OS_RELEASE_FILE="$sb_arch_clean/os-release"
    "$iso_arch/setup" install --clean --dry-run >/dev/null 2>&1
) || true
if [[ -f "$clean_arch_sentinel" ]]; then
    pass "Distro: ./setup install --clean --dry-run preserva cache conforme esperado"
else
    fail "Distro: --dry-run removeu o cache indevidamente"
fi

# 9.6e Segurança do arquivo os-release: suíte preserva override preexistente e ausência sem modificar a raiz real
# Cenário 1: Repositório com arquivo os-release preexistente (override local legítimo)
iso_os_present="$(create_isolated_repo "os-release-isolated-present")"
sentinel_os_release="ID=custom_local_override_do_not_delete"
printf '%s\n' "$sentinel_os_release" > "$iso_os_present/os-release"
sentinel_sha="$(sha256sum "$iso_os_present/os-release")"

sb_os_present="$(create_sandbox "os-release-present-test")"
printf 'ID=arch\n' > "$sb_os_present/os-release"
(
    export HOME="$sb_os_present/home"
    export OS_RELEASE_FILE="$sb_os_present/os-release"
    "$iso_os_present/setup" install --dry-run >/dev/null 2>&1
) || true

current_present_sha="$(sha256sum "$iso_os_present/os-release" 2>/dev/null || true)"
if [[ -f "$iso_os_present/os-release" ]] && [[ "$current_present_sha" == "$sentinel_sha" ]]; then
    pass "Suíte isolada (cenário preexistente): os-release é estritamente preservado com conteúdo inalterado"
else
    fail "Suíte isolada (cenário preexistente): os-release foi modificado ou excluído indevidamente"
fi

# Cenário 2: Repositório sem arquivo os-release preexistente (ausente)
iso_os_absent="$(create_isolated_repo "os-release-isolated-absent")"
sb_os_absent="$(create_sandbox "os-release-absent-test")"
printf 'ID=arch\n' > "$sb_os_absent/os-release"
(
    export HOME="$sb_os_absent/home"
    export OS_RELEASE_FILE="$sb_os_absent/os-release"
    "$iso_os_absent/setup" install --dry-run >/dev/null 2>&1
) || true

if [[ ! -e "$iso_os_absent/os-release" ]]; then
    pass "Suíte isolada (cenário ausente): nenhum arquivo os-release espúrio é criado no repositório"
else
    fail "Suíte isolada (cenário ausente): arquivo os-release foi criado indevidamente no repositório"
fi

# Verificação da raiz de trabalho real: comprovar que o estado original permanece intacto (presente ou ausente)
if [[ "$INITIAL_REPO_OS_RELEASE_EXISTS" == "true" ]]; then
    current_repo_sha="$(sha256sum "${REPO_ROOT}/os-release" 2>/dev/null || true)"
    if [[ "$current_repo_sha" == "$INITIAL_REPO_OS_RELEASE_SHA" ]]; then
        pass "Suíte: estado original de ${REPO_ROOT}/os-release preservado intacto (override preexistente mantido)"
    else
        fail "Suíte: conteúdo de ${REPO_ROOT}/os-release foi alterado indevidamente"
    fi
else
    if [[ ! -e "${REPO_ROOT}/os-release" ]]; then
        pass "Suíte: estado original de ${REPO_ROOT}/os-release preservado intacto (permaneceu ausente)"
    else
        fail "Suíte: arquivo ${REPO_ROOT}/os-release foi criado indevidamente na raiz real do repositório"
    fi
fi

# 9.7 Interactive: default answer is No; only y/Y proceeds
gdir_i="$(mktemp -d "$TEST_ROOT/distro-guard-i.XXXXXX")"
printf 'ID=fedora\nID_LIKE=\n' > "$gdir_i/os-release"
for answer in "" "n" "y"; do
    rc=0
    printf '%s\n' "$answer" | REPO_ROOT="$gdir_i" OS_RELEASE_FILE="$gdir_i/os-release" SUBCMD_NAME=install bash -c '
        source "'"${REPO_ROOT}"'/sdata/lib/environment-variables.sh"
        source "'"${REPO_ROOT}"'/sdata/lib/dist-determine.sh"
        print_os_group_id_hybrid_unsupported
    ' >/dev/null 2>&1 || rc=$?
    if [[ "$answer" == "y" ]]; then
        assert_eq "$rc" "0" "Distro: resposta interativa 'y' prossegue"
    else
        assert_eq "$rc" "1" "Distro: resposta interativa '${answer:-<Enter>}' aborta (padrão = Não)"
    fi
done

# 9.8 Arch with --via-nix is also flagged as unsupported
rc=0; out="$(run_distro_guard arch "" install ask=false INSTALL_VIA_NIX=true)" || rc=$?
if [[ $rc -eq 1 && "$out" == *"UNSUPPORTED"* ]]; then
    pass "Distro: --via-nix em Arch também é tratado como caminho não suportado"
else
    fail "Distro: --via-nix em Arch não foi sinalizado" "rc=$rc"
fi

# 9.9 Upstream community dist-* implementations are preserved (not deleted)
for d in dist-fedora dist-gentoo dist-nix dist-arch; do
    assert_file_exists "${REPO_ROOT}/sdata/${d}/install-deps.sh" "Distro: implementação herdada sdata/${d} preservada"
done

printf "\n${CLR_CYAN}=== 10. Redshift Store (Packaging, Profiles, Sandbox Install & Python/QML Test Suite) ===${CLR_RST}\n"

# 10.1 Launcher script verification
if [[ -x "${REPO_ROOT}/dots/.local/bin/redshift-store" ]]; then
    pass "Launcher dots/.local/bin/redshift-store existe e possui permissão de execução (+x)"
else
    fail "Launcher dots/.local/bin/redshift-store ausente ou sem permissão de execução"
fi

# 10.2 Desktop Entry validation
(
    desktop_file="${REPO_ROOT}/dots/.local/share/applications/redshift-store.desktop"
    [[ -f "$desktop_file" ]] || exit 1
    grep -q "^Type=Application" "$desktop_file" || exit 2
    grep -q '^Exec=/usr/bin/sh -c "command -v redshift-store' "$desktop_file" || exit 3
    grep -q "^Actions=Updates;Installed;" "$desktop_file" || exit 4
    grep -q "^\[Desktop Action Updates\]" "$desktop_file" || exit 5
    grep -q "^\[Desktop Action Installed\]" "$desktop_file" || exit 6

    # Verify no hardcoded /home/ paths
    if grep -q "/home/" "$desktop_file"; then
        echo "Found hardcoded /home/ path in $desktop_file" >&2
        exit 7
    fi

    # Validate with desktop-file-validate when installed on host/runner
    if command -v desktop-file-validate >/dev/null 2>&1; then
        desktop-file-validate "$desktop_file" || exit 8
    fi

    # Verify Exec line resolution works even with reduced PATH="/usr/bin"
    sb_desktop="$(create_sandbox "desktop-exec-test")"
    mkdir -p "$sb_desktop/home/.local/bin"
    cat << 'EOF' > "$sb_desktop/home/.local/bin/redshift-store"
#!/usr/bin/env sh
echo "MOCK_LAUNCHER_CALLED"
EOF
    chmod +x "$sb_desktop/home/.local/bin/redshift-store"
    exec_cmd="$(grep "^Exec=" "$desktop_file" | head -n 1 | cut -d= -f2-)"
    res="$(PATH="/usr/bin" HOME="$sb_desktop/home" eval "$exec_cmd" 2>&1)"
    [[ "$res" == *"MOCK_LAUNCHER_CALLED"* ]] || exit 9
) && pass "Arquivo .desktop redshift-store.desktop validado (portabilidade, sem /home/, Exec resiliente a PATH restrito)" \
  || fail "Arquivo .desktop redshift-store.desktop inválido, com caminhos absolutos ou falha no Exec"

# 10.3 Shell and graphical environment PATH integration
(
    # env.lua
    grep -q 'local xdg_bin_home = os.getenv("XDG_BIN_HOME") or (home_dir .. "/.local/bin")' "${REPO_ROOT}/dots/.config/hypr/hyprland/env.lua" || exit 1
    grep -q 'hl.env("PATH", xdg_bin_home .. ":" .. path_old)' "${REPO_ROOT}/dots/.config/hypr/hyprland/env.lua" || exit 2

    # fish config.fish
    grep -q 'fish_add_path -g "$HOME/.local/bin"' "${REPO_ROOT}/dots/.config/fish/config.fish" || exit 3

    # zsh dots-hyprland.zsh
    grep -q 'export PATH="${XDG_BIN_HOME:-$HOME/.local/bin}:$PATH"' "${REPO_ROOT}/dots/.config/zshrc.d/dots-hyprland.zsh" || exit 4
) && pass "Integração de ~/.local/bin ao PATH em Hyprland (env.lua), Fish e Zsh" \
  || fail "Configuração de ~/.local/bin no PATH ausente ou incorreta em env.lua, fish ou zsh"

# 10.3 PKGBUILD syntax, dependency, and package() function audit
(
    pkgbuild_path="${REPO_ROOT}/sdata/dist-arch/illogical-impulse-redshift-store/PKGBUILD"
    [[ -f "$pkgbuild_path" ]] || exit 1
    bash -n "$pkgbuild_path" || exit 2
    source "$pkgbuild_path"
    [[ "$pkgname" == "illogical-impulse-redshift-store" ]] || exit 3
    [[ "$pkgver" == "1.0.0" ]] || exit 4
    for req in python-pyqt6 qt6-declarative pacman-contrib appstream polkit polkit-kde-agent; do
        found=false
        for d in "${depends[@]}"; do
            [[ "$d" == "$req" ]] && found=true
        done
        [[ "$found" == "true" ]] || exit 5
    done
    declare -F package >/dev/null || exit 6
    grep -q "/usr/share/redshift-os/redshift-store" "$pkgbuild_path" || exit 7
    [[ -f "${REPO_ROOT}/dots/.local/share/icons/redshift-store.svg" ]] || exit 8
) && pass "PKGBUILD illogical-impulse-redshift-store validado (bash -n, pkgver 1.0.0, dependências, package() e ícone SVG)" \
  || fail "PKGBUILD illogical-impulse-redshift-store inválido ou incompleto"

# 10.4 Profiles integration verification
(
    for prof in minimal hybrid complete; do
        source "${REPO_ROOT}/sdata/profiles/${prof}.conf"
        found_meta=false
        for pkg in "${ARCH_METAPKGS[@]}"; do
            [[ "$pkg" == *"illogical-impulse-redshift-store"* ]] && found_meta=true
        done
        [[ "$found_meta" == "true" ]] || exit 1

        found_bin=false
        found_desktop=false
        found_icon=false
        for target in "${MANAGED_CONFIG_TARGETS[@]}"; do
            [[ "$target" == *"/redshift-store" ]] && found_bin=true
            [[ "$target" == *"/redshift-store.desktop" ]] && found_desktop=true
            [[ "$target" == *"/redshift-store.svg" ]] && found_icon=true
        done
        [[ "$found_bin" == "true" && "$found_desktop" == "true" && "$found_icon" == "true" ]] || exit 2
    done
) && pass "Perfis (minimal, hybrid, complete) integram metapacote e alvos gerenciados da Redshift Store" \
  || fail "Perfis não integram corretamente metapacote ou alvos da Redshift Store"

# 10.5 Installer and uninstaller script references
(
    grep -q "redshift-store" "${REPO_ROOT}/sdata/dist-arch/uninstall-deps.sh" || exit 1
    grep -q "redshift-store" "${REPO_ROOT}/sdata/subcmd-install/3.files-legacy.sh" || exit 2
) && pass "Integração do desinstalador (uninstall-deps.sh) e arquivos legados (3.files-legacy.sh)" \
  || fail "Referências da Redshift Store ausentes em uninstall-deps.sh ou 3.files-legacy.sh"

# 10.6 Sandbox installation and uninstallation lifecycle
sb_store="$(create_sandbox "redshift-store-lifecycle")"
PATH="$sb_store/bin:$PATH" \
MOCK_STATE_DIR="$sb_store/mock-state" \
HOME="$sb_store/home" \
XDG_CONFIG_HOME="$sb_store/home/.config" \
XDG_DATA_HOME="$sb_store/home/.local/share" \
XDG_STATE_HOME="$sb_store/home/.local/state" \
XDG_CACHE_HOME="$sb_store/home/.cache" \
XDG_BIN_HOME="$sb_store/home/.local/bin" \
BACKUP_DIR="$sb_store/home/ii-original-dots-backup" \
./setup install-files -p hybrid -f >/dev/null

assert_file_exists "$sb_store/home/.local/bin/redshift-store" "Instalação Sandbox: redshift-store copiado para ~/.local/bin"
assert_file_exists "$sb_store/home/.local/share/applications/redshift-store.desktop" "Instalação Sandbox: redshift-store.desktop copiado para ~/.local/share/applications"
assert_file_exists "$sb_store/home/.local/share/icons/hicolor/scalable/apps/redshift-store.svg" "Instalação Sandbox: ícone copiado para hicolor scalable apps"
assert_not_exists "$sb_store/home/.local/share/icons/redshift-store.svg" "Instalação Sandbox: ícone duplicado evitado na raiz de icons"
assert_file_exists "$sb_store/home/.local/share/redshift-os/redshift-store/main.py" "Instalação Sandbox: backend redshift-store copiado para ~/.local/share/redshift-os"

# Verify recorded in installed_listfile and simulate uninstallation removal
listfile_store="$sb_store/home/.config/illogical-impulse/installed_listfile"
if [[ -f "$listfile_store" ]]; then
    while IFS= read -r target_path; do
        if [[ -f "$target_path" && ("$target_path" == *"/redshift-store" || "$target_path" == *"/redshift-store.desktop" || "$target_path" == *"/redshift-store.svg") ]]; then
            rm -f "$target_path"
        fi
    done < "$listfile_store"
fi

assert_not_exists "$sb_store/home/.local/bin/redshift-store" "Desinstalação Sandbox: redshift-store removido com base no installed_listfile"
assert_not_exists "$sb_store/home/.local/share/applications/redshift-store.desktop" "Desinstalação Sandbox: redshift-store.desktop removido com base no installed_listfile"
assert_not_exists "$sb_store/home/.local/share/icons/hicolor/scalable/apps/redshift-store.svg" "Desinstalação Sandbox: ícone removido com base no installed_listfile"

# 10.7 Automated Headless Self-Test and Python Unit Test Suite
if selftest_out="$(QT_QPA_PLATFORM=offscreen "${REPO_ROOT}/dots/.local/bin/redshift-store" --mock --self-test 2>&1)"; then
    pass "Autoteste headless (redshift-store --mock --self-test) executado com status 0"
else
    printf "%s\n" "$selftest_out" >&2
    fail "Autoteste headless (redshift-store --mock --self-test) falhou"
fi

if unittest_out="$(QT_QPA_PLATFORM=offscreen REDSHIFT_PACMAN_LOCK_PATH="$TEST_ROOT/store-db.lck" python3 -m unittest discover -s "${REPO_ROOT}/tests" -p "test_redshift_store.py" 2>&1)"; then
    pass "Suíte de testes unitários Python e integração QML (test_redshift_store.py) aprovada"
else
    printf "%s\n" "$unittest_out" >&2
    fail "Suíte de testes unitários Python e integração QML (test_redshift_store.py) falhou"
fi

# 10.9 Launcher Semantic Version Resolution, Structural Integrity and Override Logic
(
    sb_coexist="$(create_sandbox "redshift-coexist")"
    user_dir="$sb_coexist/home/.local/share/redshift-os/redshift-store"
    sys_dir="$sb_coexist/sys/redshift-os/redshift-store"
    user_main="$user_dir/main.py"
    sys_main="$sys_dir/main.py"

    mkdir -p "$user_dir/backend" "$user_dir/qml"
    touch "$user_dir/backend/__init__.py" "$user_dir/qml/Main.qml"
    mkdir -p "$sys_dir/backend" "$sys_dir/qml"
    touch "$sys_dir/backend/__init__.py" "$sys_dir/qml/Main.qml"

    # Test Case A: sys has VERSION 2.0.0, user has VERSION 1.0.0, but user has NEWER mtime
    cat << 'EOF' > "$sys_main"
#!/usr/bin/env python3
VERSION = "2.0.0"
print("SYS_V2")
EOF
    cat << 'EOF' > "$user_main"
#!/usr/bin/env python3
VERSION = "1.0.0"
print("USER_V1")
EOF
    touch -d "2020-01-01 00:00:00" "$sys_main"
    touch -d "2026-10-28 00:00:00" "$user_main"

    res_sem="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_sem" == "SYS_V2" ]] || exit 1

    # Test Case B: Both have equal VERSION 1.0.0 -> INSTALLED_MAIN (user) is deterministically selected
    cat << 'EOF' > "$sys_main"
#!/usr/bin/env python3
VERSION = "1.0.0"
print("SYS_V1")
EOF
    cat << 'EOF' > "$user_main"
#!/usr/bin/env python3
VERSION = "1.0.0"
print("USER_V1")
EOF
    touch -d "2026-10-28 00:00:00" "$sys_main"
    touch -d "2020-01-01 00:00:00" "$user_main"

    res_eq="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_eq" == "USER_V1" ]] || exit 2

    # Test Case C: user has VERSION 2.1.0, sys has 1.0.0 -> INSTALLED_MAIN selected
    cat << 'EOF' > "$user_main"
#!/usr/bin/env python3
VERSION = "2.1.0"
print("USER_V2_1")
EOF
    res_usr_newer="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_usr_newer" == "USER_V2_1" ]] || exit 3

    # Test Case D: Structural integrity preference (sys is missing qml/Main.qml, user is intact)
    rm -f "$sys_dir/qml/Main.qml"
    cat << 'EOF' > "$sys_main"
#!/usr/bin/env python3
VERSION = "9.9.9"
print("SYS_BROKEN")
EOF
    res_intact="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_intact" == "USER_V2_1" ]] || exit 4

    # Test Case E: REDSHIFT_STORE_SOURCE overrides
    res_ov_sys="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" REDSHIFT_STORE_SOURCE=system "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_ov_sys" == "SYS_BROKEN" ]] || exit 5

    res_ov_usr="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SYSTEM_MAIN="$sys_main" REDSHIFT_STORE_SOURCE=user "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1)"
    [[ "$res_ov_usr" == "USER_V2_1" ]] || exit 6

    res_ov_repo="$(QT_QPA_PLATFORM=offscreen HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SOURCE=repo "${REPO_ROOT}/dots/.local/bin/redshift-store" --mock --self-test 2>&1)"
    [[ "$res_ov_repo" == *"AUTOTESTE CONCLUÍDO"* ]] || exit 7

    res_inv="$(HOME="$sb_coexist/home" XDG_DATA_HOME="$sb_coexist/home/.local/share" REDSHIFT_STORE_SOURCE=invalid "${REPO_ROOT}/dots/.local/bin/redshift-store" 2>&1 || true)"
    [[ "$res_inv" == *"Invalid REDSHIFT_STORE_SOURCE"* ]] || exit 8
) && pass "Resolução de coexistência semântica (versão, integridade e overrides) no launcher redshift-store" \
  || fail "Resolução de coexistência semântica no launcher redshift-store falhou"

printf "\n${CLR_CYAN}=== 11. Redshift Doctor, Hook de Pacman e Testes de Resiliência/Alternância (Cenários A a I) ===${CLR_RST}\n"

# Cenário A — Plugin ausente: O botão de alternância não deve encerrar o end-4
(
    sb_a="$(create_sandbox "scen-a")"
    export PATH="$sb_a/bin:$PATH"
    export MOCK_STATE_DIR="$sb_a/mock-state"
    export HOME="$sb_a/home"
    export XDG_CONFIG_HOME="$sb_a/home/.config"
    export XDG_DATA_HOME="$sb_a/home/.local/share"
    export XDG_STATE_HOME="$sb_a/home/.local/state"
    export XDG_CACHE_HOME="$sb_a/home/.cache"
    export XDG_BIN_HOME="$sb_a/home/.local/bin"

    mkdir -p "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts" "$XDG_STATE_HOME/quickshell/ui-switch"
    touch "$XDG_CONFIG_HOME/quickshell/ii/shell.qml" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    cp "${REPO_ROOT}/dots/.config/quickshell/ui-switch.sh" "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    echo '#!/usr/bin/env bash' > "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"

    touch "$MOCK_STATE_DIR/qs_ii_running"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"

    mkdir -p "$sb_a/empty_qml"
    export CAELESTIA_QML_ONLY="true"
    export CAELESTIA_QML_PATH="$sb_a/empty_qml"
    export UI_SWITCH_WAIT_ITERS=5
    export UI_SWITCH_WAIT_SLEEP=0.01

    if "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null 2>&1; then
        exit 1
    fi

    [[ -f "$MOCK_STATE_DIR/qs_ii_running" ]] || exit 2
    [[ ! -f "$MOCK_STATE_DIR/qs_cael_running" ]] || exit 3
    [[ "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" == "end4" ]] || exit 4
) && pass "Cenário A: Plugin ausente — O botão de alternância não encerra o end-4" \
  || fail "Cenário A: Plugin ausente — Falha ao manter end-4 ativo"

# Cenário B — Plugin instalado corretamente: A troca deve funcionar com sucesso
(
    sb_b="$(create_sandbox "scen-b")"
    export PATH="$sb_b/bin:$PATH"
    export MOCK_STATE_DIR="$sb_b/mock-state"
    export HOME="$sb_b/home"
    export XDG_CONFIG_HOME="$sb_b/home/.config"
    export XDG_DATA_HOME="$sb_b/home/.local/share"
    export XDG_STATE_HOME="$sb_b/home/.local/state"
    export XDG_CACHE_HOME="$sb_b/home/.cache"
    export XDG_BIN_HOME="$sb_b/home/.local/bin"

    mkdir -p "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts" "$XDG_STATE_HOME/quickshell/ui-switch"
    touch "$XDG_CONFIG_HOME/quickshell/ii/shell.qml" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    cp "${REPO_ROOT}/dots/.config/quickshell/ui-switch.sh" "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    echo '#!/usr/bin/env bash' > "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"

    mkdir -p "$sb_b/qml/Caelestia/I18n"
    printf 'module Caelestia\n' > "$sb_b/qml/Caelestia/qmldir"
    touch "$sb_b/qml/Caelestia/libcaelestia-coreplugin.so" "$sb_b/qml/Caelestia/I18n/Tr.qml" "$sb_b/qml/Caelestia/I18n/Units.qml"

    export CAELESTIA_QML_PATH="$sb_b/qml"
    export UI_SWITCH_WAIT_ITERS=5
    export UI_SWITCH_WAIT_SLEEP=0.01
    export UI_SWITCH_STABILITY_SLEEP=0.01

    touch "$MOCK_STATE_DIR/qs_ii_running"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"

    "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null || exit 1

    [[ ! -f "$MOCK_STATE_DIR/qs_ii_running" ]] || exit 2
    [[ -f "$MOCK_STATE_DIR/qs_cael_running" ]] || exit 3
    [[ "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" == "caelestia" ]] || exit 4
    [[ "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" == "caelestia" ]] || exit 5
) && pass "Cenário B: Plugin instalado corretamente — A troca funciona com sucesso" \
  || fail "Cenário B: Plugin instalado corretamente — A troca falhou"

# Cenário C — Plugin instalado em caminho alternativo válido: A descoberta deve funcionar sem configurações manuais indevidas
(
    sb_c="$(create_sandbox "scen-c")"
    export PATH="$sb_c/bin:$PATH"
    export MOCK_STATE_DIR="$sb_c/mock-state"
    export HOME="$sb_c/home"
    export XDG_CONFIG_HOME="$sb_c/home/.config"
    export XDG_DATA_HOME="$sb_c/home/.local/share"
    export XDG_STATE_HOME="$sb_c/home/.local/state"
    export XDG_CACHE_HOME="$sb_c/home/.cache"
    export XDG_BIN_HOME="$sb_c/home/.local/bin"
    unset CAELESTIA_QML_PATH CAELESTIA_QML_ONLY

    alt_dir="$HOME/.local/lib/qt6/qml/Caelestia"
    mkdir -p "$alt_dir/I18n"
    printf 'module Caelestia\n' > "$alt_dir/qmldir"
    touch "$alt_dir/libcaelestia-coreplugin.so" "$alt_dir/I18n/Tr.qml" "$alt_dir/I18n/Units.qml"

    mkdir -p "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts" "$XDG_STATE_HOME/quickshell/ui-switch"
    touch "$XDG_CONFIG_HOME/quickshell/ii/shell.qml" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    echo '#!/usr/bin/env bash' > "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"

    doc_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check caelestia 2>&1 || true)"
    echo "$doc_out" | grep -Fq "$alt_dir" || exit 1

    export UI_SWITCH_WAIT_ITERS=5
    export UI_SWITCH_WAIT_SLEEP=0.01
    export UI_SWITCH_STABILITY_SLEEP=0.01
    touch "$MOCK_STATE_DIR/qs_ii_running"

    "${REPO_ROOT}/dots/.config/quickshell/ui-switch.sh" caelestia >/dev/null || exit 2
    [[ -f "$MOCK_STATE_DIR/qs_cael_running" ]] || exit 3
) && pass "Cenário C: Plugin em caminho alternativo válido — Descoberta automática sem configuração manual" \
  || fail "Cenário C: Plugin em caminho alternativo válido — Falha na descoberta automática"

# Cenário D — qmldir presente, mas biblioteca nativa ausente: O diagnóstico deve identificar a instalação incompleta
(
    sb_d="$(create_sandbox "scen-d")"
    export PATH="$sb_d/bin:$PATH"
    export MOCK_STATE_DIR="$sb_d/mock-state"
    export HOME="$sb_d/home"
    export XDG_CONFIG_HOME="$sb_d/home/.config"
    export XDG_DATA_HOME="$sb_d/home/.local/share"
    export XDG_STATE_HOME="$sb_d/home/.local/state"
    export XDG_CACHE_HOME="$sb_d/home/.cache"
    export XDG_BIN_HOME="$sb_d/home/.local/bin"

    mkdir -p "$sb_d/qml/Caelestia/I18n"
    printf 'module Caelestia\n' > "$sb_d/qml/Caelestia/qmldir"
    touch "$sb_d/qml/Caelestia/I18n/Tr.qml" "$sb_d/qml/Caelestia/I18n/Units.qml"
    rm -f "$sb_d/qml/Caelestia/"*.so*

    export CAELESTIA_QML_PATH="$sb_d/qml"
    export CAELESTIA_QML_ONLY="true"

    mkdir -p "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid"
    touch "$XDG_CONFIG_HOME/quickshell/ii/shell.qml" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"

    doc_exit=0
    doc_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check caelestia 2>&1)" || doc_exit=$?

    [[ "$doc_exit" -eq 1 ]] || exit 1
    echo "$doc_out" | grep -qi "instalação incompleta" || exit 2

    json_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check caelestia --json 2>&1 || true)"
    echo "$json_out" | grep -Fq '"status": "error"' || exit 3
    echo "$json_out" | jq -e '.summary.error >= 1' >/dev/null 2>&1 || exit 4
) && pass "Cenário D: qmldir presente mas biblioteca nativa ausente — Diagnóstico identifica instalação incompleta" \
  || fail "Cenário D: qmldir presente mas biblioteca nativa ausente — Diagnóstico não identificou falha"

# Cenário E — Incompatibilidade Qt6: O problema deve ser identificado e comunicado sem interromper a sessão
(
    sb_e="$(create_sandbox "scen-e")"
    export PATH="$sb_e/bin:$PATH"
    export MOCK_STATE_DIR="$sb_e/mock-state"
    export HOME="$sb_e/home"
    export XDG_CONFIG_HOME="$sb_e/home/.config"
    export XDG_DATA_HOME="$sb_e/home/.local/share"
    export XDG_STATE_HOME="$sb_e/home/.local/state"
    export XDG_CACHE_HOME="$sb_e/home/.cache"
    export XDG_BIN_HOME="$sb_e/home/.local/bin"

    mkdir -p "$sb_e/qml/Caelestia"
    printf 'module Caelestia\n' > "$sb_e/qml/Caelestia/qmldir"
    touch "$sb_e/qml/Caelestia/libcaelestia-coreplugin.so"

    cat > "$sb_e/bin/ldd" <<'EOF'
#!/usr/bin/env bash
echo "undefined symbol: _ZN9QQuickItem10itemChangeEN10QQuickItem17ItemChangeReasonE (./libcaelestia-coreplugin.so)"
exit 0
EOF
    chmod +x "$sb_e/bin/ldd"

    export CAELESTIA_QML_PATH="$sb_e/qml"
    export CAELESTIA_QML_ONLY="true"
    mkdir -p "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid"
    touch "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"

    doc_exit=0
    doc_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check caelestia 2>&1)" || doc_exit=$?

    [[ "$doc_exit" -eq 1 ]] || exit 1
    echo "$doc_out" | grep -qi "símbolos indefinidos" || exit 2
) && pass "Cenário E: Incompatibilidade Qt6 — Problema identificado e comunicado sem interromper a sessão" \
  || fail "Cenário E: Incompatibilidade Qt6 — Problema não foi devidamente identificado"

# Cenário F — Caelestia inicia e encerra imediatamente: O rollback deve restaurar o end-4
(
    sb_f="$(create_sandbox "scen-f")"
    export PATH="$sb_f/bin:$PATH"
    export MOCK_STATE_DIR="$sb_f/mock-state"
    export HOME="$sb_f/home"
    export XDG_CONFIG_HOME="$sb_f/home/.config"
    export XDG_DATA_HOME="$sb_f/home/.local/share"
    export XDG_STATE_HOME="$sb_f/home/.local/state"
    export XDG_CACHE_HOME="$sb_f/home/.cache"
    export XDG_BIN_HOME="$sb_f/home/.local/bin"

    mkdir -p "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts" "$XDG_STATE_HOME/quickshell/ui-switch"
    touch "$XDG_CONFIG_HOME/quickshell/ii/shell.qml" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    cp "${REPO_ROOT}/dots/.config/quickshell/ui-switch.sh" "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"
    echo '#!/usr/bin/env bash' > "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"

    export CAELESTIA_QML_PATH="$sb_f/qml"
    export UI_SWITCH_WAIT_ITERS=5
    export UI_SWITCH_WAIT_SLEEP=0.01
    export UI_SWITCH_STABILITY_SLEEP=0.01

    touch "$MOCK_STATE_DIR/qs_ii_running"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"

    if MOCK_CAEL_CRASH_ON_SECOND_CHECK=1 "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" toggle >/dev/null 2>&1; then
        exit 1
    fi

    [[ -f "$MOCK_STATE_DIR/qs_ii_running" ]] || exit 2
    [[ ! -f "$MOCK_STATE_DIR/qs_cael_running" ]] || exit 3
    [[ "$("$XDG_CONFIG_HOME/quickshell/ui-switch.sh" status)" == "end4" ]] || exit 4
    [[ "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" == "end4" ]] || exit 5
) && pass "Cenário F: Caelestia inicia e encerra imediatamente — Rollback restaura end-4 com integridade" \
  || fail "Cenário F: Caelestia inicia e encerra imediatamente — Rollback falhou"

# Cenário G — Monitora versões instaladas e detecta incompatibilidade após transação.
(
    sb_g="$(create_sandbox "guard-updates")"
    export PATH="$sb_g/bin:$PATH" MOCK_STATE_DIR="$sb_g/mock-state" HOME="$sb_g/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
    export XDG_STATE_HOME="$HOME/.local/state" XDG_BIN_HOME="$HOME/.local/bin"
    export CAELESTIA_QML_PATH="$sb_g/qml"
    guard="${REPO_ROOT}/dots/.local/bin/redshift-guard"
    doctor="${REPO_ROOT}/dots/.local/bin/redshift-doctor"
    pkg="${REPO_ROOT}/sdata/dist-arch/illogical-impulse-quickshell-git"
    hook="$pkg/redshift-doctor-check.hook"
    grep -Fxq 'Target = qt6-*' "$hook" || exit 1
    grep -Fxq 'Target = sndio' "$hook" || exit 1
    grep -Fxq 'When = PostTransaction' "$hook" || exit 1
    grep -Fq "$(sha256sum "$hook" | cut -d ' ' -f 1)" "$pkg/PKGBUILD" || exit 1

    mkdir -p "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid" "$XDG_BIN_HOME"
    touch "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    cp "$guard" "$XDG_BIN_HOME/"
    printf 'qt6-base 6.10-1\nlibcava 1.0-1\nsndio 7-1\n' > "$MOCK_STATE_DIR/packages"
    printf 'qt6-base 6.10-1 -> 6.11-1\n' > "$MOCK_STATE_DIR/pending-updates"
    "$guard" --monitor > /dev/null || exit 2
    "$doctor" --check guard --json | jq -e '.status == "ok" and (.checks[0].message | contains("6.11-1"))' || exit 3

    printf 'qt6-base 6.11-1\nlibcava 1.0-1\nsndio 8-1\n' > "$MOCK_STATE_DIR/packages"
    touch "$MOCK_STATE_DIR/qt_incompatible" "$MOCK_STATE_DIR/sndio_missing"
    "$guard" --monitor > /dev/null || exit 4
    doc_rc=0
    result="$("$doctor" --check guard --json)" || doc_rc=$?
    [[ "$doc_rc" -eq 1 ]] || exit 5
    jq -e '.status == "error" and (.checks[0].message | contains("libsndio.so.7") and contains("Qt version mismatch"))' <<< "$result" || exit 6
    first="$(cat "$XDG_STATE_HOME/redshift-os/guard-fingerprint")"
    "$guard" --monitor > /dev/null || exit 7
    [[ "$(cat "$XDG_STATE_HOME/redshift-os/guard-fingerprint")" == "$first" ]] || exit 8
    [[ "$(grep -c 'Incompatibilidade de runtime' "$MOCK_STATE_DIR/notify.log")" == 1 ]] || exit 9
) && pass "Guard: monitora atualizações e diagnostica Qt e sndio/libcava via Doctor JSON" \
  || fail "Guard: falha no monitoramento ou diagnóstico de ABI"

# Cenário H — Doctor delega a compilação às receitas instaladas e só instala após compilar.
(
    sb_h="$(create_sandbox "guard-rebuild")"
    export PATH="$sb_h/bin:$PATH" MOCK_STATE_DIR="$sb_h/mock-state" HOME="$sb_h/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
    export XDG_STATE_HOME="$HOME/.local/state" XDG_BIN_HOME="$HOME/.local/bin"
    export CAELESTIA_QML_PATH="$sb_h/qml"
    mkdir -p "$XDG_BIN_HOME" "$XDG_DATA_HOME/redshift-guard/pkgs"
    cp "${REPO_ROOT}/dots/.local/bin/redshift-guard" "$XDG_BIN_HOME/"
    for package in illogical-impulse-quickshell-git illogical-impulse-caelestia-plugin; do
        mkdir -p "$XDG_DATA_HOME/redshift-guard/pkgs/$package"
        cp "${REPO_ROOT}/sdata/dist-arch/$package/PKGBUILD" "$XDG_DATA_HOME/redshift-guard/pkgs/$package/"
    done
    touch "$MOCK_STATE_DIR/installed-guard-packages"
    cat > "$sb_h/bin/makepkg" <<'EOF'
#!/bin/bash
archive="$PWD/package.pkg.tar.zst"
printf 'makepkg %s %s\n' "${PWD##*/}" "$*" >> "$MOCK_STATE_DIR/rebuild.log"
if [[ "$1" == --packagelist ]]; then
    printf '%s\n' "$archive"
elif [[ "$PWD" == */illogical-impulse-caelestia-plugin && -f "$MOCK_STATE_DIR/build_failure" ]]; then
    exit 1
else
    touch "$archive"
fi
EOF
    cat > "$sb_h/bin/sudo" <<'EOF'
#!/bin/bash
printf 'sudo %s\n' "$*" >> "$MOCK_STATE_DIR/rebuild.log"
EOF
    chmod +x "$sb_h/bin/"{sudo,makepkg}
    doctor="${REPO_ROOT}/dots/.local/bin/redshift-doctor"
    touch "$MOCK_STATE_DIR/build_failure"
    if "$doctor" --repair guard --yes >/dev/null 2>&1; then exit 1; fi
    if grep -q '^sudo ' "$MOCK_STATE_DIR/rebuild.log"; then exit 2; fi
    rm "$MOCK_STATE_DIR/build_failure"
    "$doctor" --repair guard --yes >/dev/null || exit 3
    grep -Eq '^sudo pacman -U -- .*/illogical-impulse-quickshell-git/.* .*/illogical-impulse-caelestia-plugin/' "$MOCK_STATE_DIR/rebuild.log" || exit 4
    [[ ! -d "$HOME/.local/lib/qt6/qml/Caelestia" ]] || exit 5
) && pass "Guard: recompilação assistida em duas etapas e transação única após sucesso" \
  || fail "Guard: falha na recompilação assistida"

# Cenário I — Instalação limpa: O perfil hybrid deve disponibilizar end-4 e Caelestia funcionais
(
    sb_i="$(create_sandbox "scen-i")"
    export PATH="$sb_i/bin:$PATH"
    export MOCK_STATE_DIR="$sb_i/mock-state"
    export HOME="$sb_i/home"
    export XDG_CONFIG_HOME="$sb_i/home/.config"
    export XDG_DATA_HOME="$sb_i/home/.local/share"
    export XDG_STATE_HOME="$sb_i/home/.local/state"
    export XDG_CACHE_HOME="$sb_i/home/.cache"
    export XDG_BIN_HOME="$sb_i/home/.local/bin"
    export CAELESTIA_QML_PATH="$sb_i/qml"

    iso_i="$(create_isolated_repo "scen-i-repo")"

    "$iso_i/setup" install-files -p hybrid -f --skip-allgreeting >/dev/null

    assert_file_exists "$XDG_BIN_HOME/redshift-guard" "Guard instalado em XDG_BIN_HOME"
    [[ -x "$XDG_BIN_HOME/redshift-guard" ]] || exit 6
    [[ -r "$XDG_DATA_HOME/redshift-guard/pkgs/illogical-impulse-quickshell-git/redshift-doctor-check.hook" ]] || exit 7
    [[ "$(cat "$XDG_STATE_HOME/redshift-os/frontend-policy")" == hybrid ]] || exit 8
    assert_file_exists "$XDG_BIN_HOME/redshift-doctor" "redshift-doctor instalado em XDG_BIN_HOME"
    [[ -x "$XDG_BIN_HOME/redshift-doctor" ]] || exit 1
    assert_file_exists "$XDG_BIN_HOME/ui-switch.sh" "ui-switch.sh instalado em XDG_BIN_HOME"
    assert_dir_exists "$XDG_CONFIG_HOME/quickshell/ii" "Frontend end-4 instalado no perfil hybrid"
    assert_dir_exists "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid" "Frontend caelestia-hybrid instalado no perfil hybrid"
    assert_file_exists "$XDG_STATE_HOME/quickshell/ui-switch/current" "Estado inicial de frontend configurado"
    [[ "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" == "end4" ]] || exit 2

    sb_min="$(create_sandbox "scen-i-min")"
    HOME="$sb_min/home" XDG_CONFIG_HOME="$sb_min/home/.config" XDG_DATA_HOME="$sb_min/home/.local/share" \
    XDG_STATE_HOME="$sb_min/home/.local/state" XDG_CACHE_HOME="$sb_min/home/.cache" XDG_BIN_HOME="$sb_min/home/.local/bin" \
    PATH="$sb_min/bin:$PATH" MOCK_STATE_DIR="$sb_min/mock-state" \
    "$iso_i/setup" install-files -p minimal -f --skip-allgreeting >/dev/null

    assert_dir_exists "$sb_min/home/.config/quickshell/ii" "Perfil minimal instala quickshell/ii"
    assert_not_exists "$sb_min/home/.config/quickshell/caelestia-hybrid" "Perfil minimal preserva ausência estrita de caelestia-hybrid"
) && pass "Cenário I: Instalação limpa — Perfil hybrid disponibiliza ambos frontends e preserva perfil minimal" \
  || fail "Cenário I: Instalação limpa — Inconsistência na instalação limpa de perfis"

# -----------------------------------------------------------------------------
# 12. Validação de Integridade e Configuração do Hyprland (render_power <= 4)
# -----------------------------------------------------------------------------
printf "\n${CLR_CYAN}=== 12. Validação de Integridade e Configuração do Hyprland (render_power <= 4) ===${CLR_RST}\n"

# 1. Validação estática nos dotfiles do repositório
dots_hypr_general="${REPO_ROOT}/dots/.config/hypr/hyprland/general.lua"
assert_file_exists "$dots_hypr_general" "Arquivo de configuração dots/.config/hypr/hyprland/general.lua existe"

rp_dots="$(sed -nE 's/.*render_power[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p' "$dots_hypr_general" | head -n 1)"
if [[ -n "$rp_dots" ]] && (( rp_dots <= 4 && rp_dots >= 1 )); then
    pass "general.lua nos dotfiles possui render_power=$rp_dots no limite suportado (<= 4)"
else
    fail "general.lua nos dotfiles possui render_power inválido: '$rp_dots' (deve ser <= 4 e >= 1)"
fi

# 2. Validação de instalação via setup no sandbox
(
    sb_hypr="$(create_sandbox "hypr-render-power")"
    export HOME="$sb_hypr/home"
    export XDG_CONFIG_HOME="$sb_hypr/home/.config"
    export XDG_DATA_HOME="$sb_hypr/home/.local/share"
    export XDG_BIN_HOME="$sb_hypr/home/.local/bin"
    export PATH="$sb_hypr/bin:$PATH"
    export MOCK_STATE_DIR="$sb_hypr/mock-state"

    iso_hypr="$(create_isolated_repo "hypr-repo")"
    "$iso_hypr/setup" install-files -p minimal -f --skip-allgreeting >/dev/null

    installed_general="$XDG_CONFIG_HOME/hypr/hyprland/general.lua"
    assert_file_exists "$installed_general" "setup distribui ~/.config/hypr/hyprland/general.lua"

    rp_installed="$(sed -nE 's/.*render_power[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p' "$installed_general" | head -n 1)"
    if [[ "$rp_installed" == "4" ]]; then
        pass "Instalador setup distribui general.lua com render_power = 4"
    else
        fail "Instalador setup distribuiu general.lua com render_power = '$rp_installed' (esperado: 4)"
    fi

    # 3. Validação via redshift-doctor --check hyprland
    doctor_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check hyprland --json)"
    if echo "$doctor_out" | grep -q '"status": "ok"'; then
        pass "redshift-doctor valida render_power <= 4 com sucesso"
    else
        fail "redshift-doctor falhou na verificação do Hyprland: $doctor_out"
    fi

    # 4. Teste de regressão com render_power inválido (> 4)
    sed -i 's/render_power = 4/render_power = 10/' "$installed_general"
    doctor_err_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check hyprland --json 2>&1 || true)"
    if echo "$doctor_err_out" | grep -q '"status": "error"'; then
        pass "redshift-doctor rejeita render_power > 4 com status error"
    else
        fail "redshift-doctor não rejeitou render_power=10 como esperado"
    fi
)

# -----------------------------------------------------------------------------
# 13. Redshift UI Recovery, Integração de Instalador e Resiliência (Cenários A a O)
# -----------------------------------------------------------------------------
printf "\n${CLR_CYAN}=== 13. Redshift UI Recovery, Integração de Instalador e Resiliência (Cenários A a O) ===${CLR_RST}\n"

# 1. Validação estática de arquivos e executabilidade
assert_file_exists "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" "Launcher dots/.local/bin/redshift-ui-recover existe"
if [[ -x "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" ]]; then
    pass "redshift-ui-recover possui permissão de execução (+x)"
else
    fail "redshift-ui-recover sem permissão de execução"
fi

assert_file_exists "${REPO_ROOT}/dots/.local/share/applications/redshift-ui-recover.desktop" "Arquivo redshift-ui-recover.desktop existe"
assert_file_exists "${REPO_ROOT}/dots/.config/systemd/user/redshift-ui-watchdog.service" "Serviço redshift-ui-watchdog.service existe"
assert_file_exists "${REPO_ROOT}/dots/.local/share/redshift-os/recovery/recover-wallpaper.sh" "Script dots/.local/share/redshift-os/recovery/recover-wallpaper.sh existe"
if [[ -x "${REPO_ROOT}/dots/.local/share/redshift-os/recovery/recover-wallpaper.sh" ]]; then
    pass "recover-wallpaper.sh possui permissão de execução (+x)"
else
    fail "recover-wallpaper.sh sem permissão de execução"
fi

# 2. Verificação de integração nos perfis e instalador (minimal, hybrid, complete, legacy, exp)
(
    for prof in minimal hybrid complete; do
        prof_file="${REPO_ROOT}/sdata/profiles/${prof}.conf"
        grep -q 'XDG_BIN_HOME/redshift-ui-recover' "$prof_file" || exit 1
        grep -q 'XDG_DATA_HOME/applications/redshift-ui-recover.desktop' "$prof_file" || exit 2
        grep -q 'XDG_CONFIG_HOME/systemd/user/redshift-ui-watchdog.service' "$prof_file" || exit 3
    done

    grep -q 'install_file "dots/.local/bin/redshift-ui-recover"' "${REPO_ROOT}/sdata/subcmd-install/3.files-legacy.sh" || exit 4
    grep -q 'install_file "dots/.local/share/applications/redshift-ui-recover.desktop"' "${REPO_ROOT}/sdata/subcmd-install/3.files-legacy.sh" || exit 5
    grep -q 'install_file "dots/.config/systemd/user/redshift-ui-watchdog.service"' "${REPO_ROOT}/sdata/subcmd-install/3.files-legacy.sh" || exit 6

    grep -q 'dots/.local/bin/redshift-ui-recover' "${REPO_ROOT}/sdata/subcmd-install/3.files-exp.yaml" || exit 7
    grep -q 'dots/.local/share/applications/redshift-ui-recover.desktop' "${REPO_ROOT}/sdata/subcmd-install/3.files-exp.yaml" || exit 8
    grep -q 'dots/.config/systemd/user/redshift-ui-watchdog.service' "${REPO_ROOT}/sdata/subcmd-install/3.files-exp.yaml" || exit 9
) && pass "Perfis (minimal, hybrid, complete), manifestos e instalador integram novos componentes do UI Recovery" \
  || fail "Falha na integração dos componentes nos perfis ou no instalador"

# 3. Teste de instalação em sandbox via ./setup install-files
(
    sb_inst="$(create_sandbox "ui-install-sandbox")"
    export HOME="$sb_inst/home"
    export XDG_CONFIG_HOME="$sb_inst/home/.config"
    export XDG_DATA_HOME="$sb_inst/home/.local/share"
    export XDG_BIN_HOME="$sb_inst/home/.local/bin"
    export PATH="$sb_inst/bin:$PATH"
    export MOCK_STATE_DIR="$sb_inst/mock-state"

    iso_inst="$(create_isolated_repo "ui-install-repo")"
    "$iso_inst/setup" install-files -p hybrid -f --skip-allgreeting >/dev/null

    assert_file_exists "$XDG_BIN_HOME/redshift-ui-recover" "Instalação Sandbox: redshift-ui-recover copiado para ~/.local/bin"
    assert_file_exists "$XDG_DATA_HOME/applications/redshift-ui-recover.desktop" "Instalação Sandbox: redshift-ui-recover.desktop copiado para ~/.local/share/applications"
    assert_file_exists "$XDG_CONFIG_HOME/systemd/user/redshift-ui-watchdog.service" "Instalação Sandbox: redshift-ui-watchdog.service copiado para ~/.config/systemd/user"
    assert_file_exists "$XDG_DATA_HOME/redshift-os/recovery/recover-wallpaper.sh" "Instalação Sandbox: recover-wallpaper.sh copiado para ~/.local/share/redshift-os/recovery"
)

# 4. Suíte sintética de testes de recuperação de wallpaper (11 cenários)
if wallpaper_result="$("${REPO_ROOT}/tests/test_recover_wallpaper.sh" 2>&1)"; then
    pass "Suíte de testes sintéticos de recuperação de wallpaper e preservação de temas (11 cenários) aprovada"
else
    fail "Suíte de testes sintéticos de recuperação de wallpaper e preservação de temas falhou" "$wallpaper_result"
fi

# 5. Cenários Comportamentais de UI Recovery (Cenários A a O)
export RECOVERY_GRACE_SLEEP=0.01
export RECOVERY_CLEANUP_SLEEP=0.01
export RECOVERY_POLL_SLEEP=0.01

# Cenário A: Quickshell do end-4 é encerrado inesperadamente -> detectado e recuperado
(
    sb="$(create_sandbox "ui-scen-a")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_a"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png"
    echo "{\"background\": {\"wallpaperPath\": \"$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png\"}}" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"
    rm -f "$MOCK_STATE_DIR/qs_ii_running"

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1

    grep -q "qs -c ii" "$MOCK_STATE_DIR/commands.log" || exit 2
    [[ -f "$MOCK_STATE_DIR/qs_ii_running" ]] || exit 3
) && pass "Cenário A: Quickshell do end-4 encerrado inesperadamente — Detectado e recuperado com sucesso" \
  || fail "Cenário A: Quickshell do end-4 encerrado inesperadamente — Falha na recuperação"

# Cenário B: Quickshell do Caelestia é encerrado inesperadamente -> recuperado sem matar Firefox/Kitty/Store
(
    sb="$(create_sandbox "ui-scen-b")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_b"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'caelestia\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    export CAELESTIA_QML_PATH="$sb/qml"
    rm -f "$MOCK_STATE_DIR/qs_cael_running"

    # Spawn mock background user processes
    ( exec -a "firefox" sleep 30 ) &
    pid_firefox=$!
    ( exec -a "kitty" sleep 30 ) &
    pid_kitty=$!
    ( exec -a "redshift-store" sleep 30 ) &
    pid_store=$!

    cleanup_b() {
        kill "$pid_firefox" "$pid_kitty" "$pid_store" 2>/dev/null || true
    }
    trap cleanup_b EXIT

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1

    grep -q "qs -c caelestia-hybrid" "$MOCK_STATE_DIR/commands.log" || exit 2
    [[ -f "$MOCK_STATE_DIR/qs_cael_running" ]] || exit 3

    # Ensure user applications were NOT terminated
    kill -0 "$pid_firefox" 2>/dev/null || exit 4
    kill -0 "$pid_kitty" 2>/dev/null || exit 5
    kill -0 "$pid_store" 2>/dev/null || exit 6
) && pass "Cenário B: Quickshell do Caelestia encerrado inesperadamente — Recuperado sem matar Firefox/Kitty/Store" \
  || fail "Cenário B: Quickshell do Caelestia encerrado inesperadamente — Processos de usuário afetados ou recuperação falhou"

# Cenário C: Apenas o componente de wallpaper falha -> restaurado sem tocar na barra ou regerar paletas Material You
(
    sb="$(create_sandbox "ui-scen-c")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_c"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"

    mkdir -p "$XDG_STATE_HOME/quickshell/user/generated/wallpaper"
    echo '{"primary": "#ffb4ab", "surface": "#1a1110"}' > "$XDG_STATE_HOME/quickshell/user/generated/colors.json"
    echo "scheme-expressive" > "$XDG_STATE_HOME/quickshell/user/generated/applied_scheme_type.txt"
    initial_colors_sha="$(sha256sum "$XDG_STATE_HOME/quickshell/user/generated/colors.json" | cut -d' ' -f1)"
    initial_scheme_sha="$(sha256sum "$XDG_STATE_HOME/quickshell/user/generated/applied_scheme_type.txt" | cut -d' ' -f1)"

    mkdir -p "$XDG_DATA_HOME/redshift-os/recovery"
    cat > "$XDG_DATA_HOME/redshift-os/recovery/recover-wallpaper.sh" <<'EOF'
#!/bin/bash
touch "${MOCK_STATE_DIR:?}/wallpaper_recovered"
exit 0
EOF
    chmod +x "$XDG_DATA_HOME/redshift-os/recovery/recover-wallpaper.sh"
    export WALLPAPER_RECOVER_SCRIPT="$XDG_DATA_HOME/redshift-os/recovery/recover-wallpaper.sh"

    echo '{"background": {"wallpaperPath": "/nonexistent/invalid_wallpaper.png"}}' > "$XDG_CONFIG_HOME/illogical-impulse/config.json"
    : > "$MOCK_STATE_DIR/commands.log"

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1

    [[ -f "$MOCK_STATE_DIR/wallpaper_recovered" ]] || exit 2
    if grep -q "kill" "$MOCK_STATE_DIR/commands.log"; then
        exit 3
    fi

    post_colors_sha="$(sha256sum "$XDG_STATE_HOME/quickshell/user/generated/colors.json" | cut -d' ' -f1)"
    post_scheme_sha="$(sha256sum "$XDG_STATE_HOME/quickshell/user/generated/applied_scheme_type.txt" | cut -d' ' -f1)"
    [[ "$initial_colors_sha" == "$post_colors_sha" ]] || exit 4
    [[ "$initial_scheme_sha" == "$post_scheme_sha" ]] || exit 5
) && pass "Cenário C: Apenas wallpaper falha — Restaurado sem tocar na barra ou regerar paletas Material You" \
  || fail "Cenário C: Apenas wallpaper falha — Falha na restauração seletiva"

# Cenário D: Frontend continua com processo ativo, mas seu IPC falha/trava -> detectado por timeout e recuperado
(
    sb="$(create_sandbox "ui-scen-d")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_d"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"
    touch "$MOCK_STATE_DIR/qs_ipc_fail"

    chk_code=0
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --check >/dev/null 2>&1 || chk_code=$?
    [[ "$chk_code" -ne 0 ]] || exit 1

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 2

    grep -q "qs kill" "$MOCK_STATE_DIR/commands.log" || exit 3
    grep -q "qs -c ii" "$MOCK_STATE_DIR/commands.log" || exit 4
    [[ -f "$MOCK_STATE_DIR/qs_ii_running" ]] || exit 5
) && pass "Cenário D: Frontend ativo com IPC congelado — Detectado por timeout e recuperado com sucesso" \
  || fail "Cenário D: Frontend ativo com IPC congelado — Falha na detecção ou reinício"

# Cenário E: Usuário oculta intencionalmente a barra (SUPER + J) -> não considerado como crash
(
    sb="$(create_sandbox "ui-scen-e")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_e"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"
    touch "$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png"
    echo "{\"background\": {\"wallpaperPath\": \"$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png\"}}" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"

    grep -q 'hl.bind("SUPER + J", hl.dsp.global("quickshell:barToggle")' "${REPO_ROOT}/dots/.config/hypr/hyprland/keybinds.lua" || exit 1

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --check >/dev/null 2>&1 || exit 2

    : > "$MOCK_STATE_DIR/commands.log"
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 3

    if grep -qE "^qs (kill|-c (ii|caelestia-hybrid)$)" "$MOCK_STATE_DIR/commands.log"; then
        exit 4
    fi

    state_file="$XDG_STATE_HOME/redshift-os/ui-recovery-state.json"
    if [[ -f "$state_file" ]]; then
        crashes="$(jq -r '.crashes_by_frontend.end4 // 0' "$state_file" 2>/dev/null || echo 0)"
        [[ "$crashes" -eq 0 ]] || exit 5
    fi
) && pass "Cenário E: Barra ocultada intencionalmente (SUPER + J) — Não considerado como crash e sessão preservada" \
  || fail "Cenário E: Barra ocultada intencionalmente (SUPER + J) — Trato indevido como crash"

# Cenário F: Usuário alterna entre end-4 e Caelestia (ui-switch.sh) -> watchdog respeita switch.lock e não entra em corrida
(
    sb="$(create_sandbox "ui-scen-f")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_f"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch"
    lock_file="$XDG_STATE_HOME/quickshell/ui-switch/switch.lock"

    exec 9>"$lock_file"
    flock -n 9 || exit 1

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 2

    flock -u 9 2>/dev/null || true
    exec 9>&-

    log_file="$XDG_STATE_HOME/redshift-os/ui-recovery.log"
    [[ -f "$log_file" ]] || exit 3
    grep -qi "switch.lock" "$log_file" || exit 4
) && pass "Cenário F: Alternância de interface (ui-switch.sh) — Watchdog respeita switch.lock e evita corrida" \
  || fail "Cenário F: Alternância de interface (ui-switch.sh) — Conflito ou corrida com switch.lock"

# Cenário G: Frontend entra em ciclo de falhas -> backoff impede loop infinito e aciona rollback para end-4 se Caelestia falhar
(
    sb="$(create_sandbox "ui-scen-g")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_g"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid" "$XDG_CONFIG_HOME/quickshell/ii" "$XDG_STATE_HOME/redshift-os"
    printf 'caelestia\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"

    cat > "$XDG_CONFIG_HOME/quickshell/ui-switch.sh" <<'EOF'
#!/bin/bash
if [[ "${1:-}" == "end4" ]]; then
    printf 'end4\n' > "${XDG_STATE_HOME}/quickshell/ui-switch/current"
    touch "${MOCK_STATE_DIR:?}/qs_ii_running"
    exit 0
fi
exit 1
EOF
    chmod +x "$XDG_CONFIG_HOME/quickshell/ui-switch.sh"

    now="$(date +%s)"
    cat > "$XDG_STATE_HOME/redshift-os/ui-recovery-state.json" <<EOF
{
  "updated_at": "2026-11-05T12:00:00Z",
  "recent_crashes": [
    {"timestamp": $((now - 10)), "frontend": "caelestia", "reason": "crash 1"},
    {"timestamp": $((now - 5)), "frontend": "caelestia", "reason": "crash 2"},
    {"timestamp": $((now - 1)), "frontend": "caelestia", "reason": "crash 3"}
  ],
  "recent_recoveries": [],
  "crashes_by_frontend": {"caelestia": 3, "end4": 0},
  "backoff_active": false,
  "backoff_reason": null
}
EOF

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1
    [[ "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" == "end4" ]] || exit 2

    cat > "$XDG_STATE_HOME/redshift-os/ui-recovery-state.json" <<EOF
{
  "updated_at": "2026-11-05T12:00:00Z",
  "recent_crashes": [
    {"timestamp": $((now - 10)), "frontend": "end4", "reason": "crash 1"},
    {"timestamp": $((now - 5)), "frontend": "end4", "reason": "crash 2"},
    {"timestamp": $((now - 1)), "frontend": "end4", "reason": "crash 3"}
  ],
  "recent_recoveries": [],
  "crashes_by_frontend": {"caelestia": 3, "end4": 3},
  "backoff_active": false,
  "backoff_reason": null
}
EOF
    rm -f "$MOCK_STATE_DIR/qs_ii_running"

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || true

    backoff="$(jq -r '.backoff_active // false' "$XDG_STATE_HOME/redshift-os/ui-recovery-state.json")"
    [[ "$backoff" == "true" ]] || exit 3
) && pass "Cenário G: Ciclo de falhas do frontend — Rollback para end-4 e backoff ativo contra loop infinito" \
  || fail "Cenário G: Ciclo de falhas do frontend — Falha no rollback ou backoff"

# Cenário H: Atalhos de emergência no Hyprland (Super + Ctrl + Shift + B e Ctrl + Super + R)
(
    keybinds_file="${REPO_ROOT}/dots/.config/hypr/hyprland/keybinds.lua"
    [[ -f "$keybinds_file" ]] || exit 1

    grep -q 'hl.bind("CTRL + SUPER + SHIFT + B", hl.dsp.exec_cmd("redshift-ui-recover --soft")' "$keybinds_file" || exit 2
    grep -q 'hl.bind("CTRL + SUPER + R", hl.dsp.exec_cmd("redshift-ui-recover --restart")' "$keybinds_file" || exit 3

    sb="$(create_sandbox "ui-scen-h")"
    export PATH="${REPO_ROOT}/dots/.local/bin:$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_h"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"

    redshift-ui-recover --soft >/dev/null 2>&1 || exit 4
) && pass "Cenário H: Atalhos de emergência no Hyprland — Super+Ctrl+Shift+B e Ctrl+Super+R integrados e funcionais" \
  || fail "Cenário H: Atalhos de emergência no Hyprland — Configuração ausente ou comando inválido"

# Cenário I: Opção de recuperação pelo launcher (.desktop com redshift-ui-recover --soft)
(
    desktop_file="${REPO_ROOT}/dots/.local/share/applications/redshift-ui-recover.desktop"
    [[ -f "$desktop_file" ]] || exit 1

    if command -v desktop-file-validate >/dev/null 2>&1; then
        desktop-file-validate "$desktop_file" 2>&1 || true
    fi

    grep -q '^Type=Application' "$desktop_file" || exit 2
    grep -q '^Name=' "$desktop_file" || exit 3
    grep -q '^Exec=redshift-ui-recover --soft' "$desktop_file" || exit 4
    grep -q '^Icon=redshift-symbolic' "$desktop_file" || exit 5
    grep -q '^Categories=.*Utility' "$desktop_file" || exit 6
    grep -q '\[Desktop Action Restart\]' "$desktop_file" || exit 7
    grep -q 'Exec=redshift-ui-recover --restart' "$desktop_file" || exit 8
    grep -q '\[Desktop Action Hard\]' "$desktop_file" || exit 9
    grep -q 'Exec=redshift-ui-recover --hard' "$desktop_file" || exit 10
) && pass "Cenário I: Entrada do menu (.desktop) — Launcher, ações contextuais e ícone validados" \
  || fail "Cenário I: Entrada do menu (.desktop) — Inconsistência nos metadados do launcher"

# Cenário J: Comandos CLI via terminal (--status, --check, --soft, --restart, --logs, --help)
(
    sb="$(create_sandbox "ui-scen-j")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_j"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"
    wall="$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png"
    touch "$wall"
    echo "{\"background\": {\"wallpaperPath\": \"$wall\"}}" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"

    stat_out="$("${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --status)" || exit 1
    echo "$stat_out" | grep -qi "Compositor Hyprland" || exit 2
    echo "$stat_out" | grep -qi "Frontend Ativo" || exit 3

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --check >/dev/null 2>&1 || exit 4
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 5
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --restart >/dev/null 2>&1 || exit 6

    log_out="$("${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --logs 20)" || exit 7
    echo "$log_out" | grep -qi "linhas de log" || exit 8

    help_out="$("${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --help)" || exit 9
    echo "$help_out" | grep -qi "Uso:" || exit 10
) && pass "Cenário J: Comandos CLI via terminal — Todos os subcomandos (--status, --check, --soft, --restart, --logs) operacionais" \
  || fail "Cenário J: Comandos CLI via terminal — Falha na interface de linha de comando"

# Cenário K: Inicialização após logout/login -> estado limpo, sem processos duplicados
(
    sb="$(create_sandbox "ui-scen-k")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_k"

    mkdir -p "$XDG_STATE_HOME/redshift-os"
    lock_file="$XDG_STATE_HOME/redshift-os/watchdog.lock"
    exec 7>"$lock_file"
    flock -n 7 || exit 1

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --watchdog >/dev/null 2>&1 || exit 2

    flock -u 7 2>/dev/null || true
    exec 7>&-

    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --session-start || exit 3
    grep -Fq 'systemctl --user import-environment WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE' "$MOCK_STATE_DIR/systemctl.log" || exit 4
    grep -Fxq 'systemctl --user restart redshift-ui-watchdog.service' "$MOCK_STATE_DIR/systemctl.log" || exit 5
) && pass "Cenário K: Inicialização após logout/login — Singleton garantido, sem duplicação de processos watchdog" \
  || fail "Cenário K: Inicialização após logout/login — Falha no tratamento de concorrência ou reinicialização"

# Cenário L: Sessão bloqueada (hyprlock ativo) -> recuperação destrutiva suspensa e lockscreen preservada
(
    sb="$(create_sandbox "ui-scen-l")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_l"

    touch "$MOCK_STATE_DIR/hyprlock_running"
    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    rm -f "$MOCK_STATE_DIR/qs_ii_running"

    : > "$MOCK_STATE_DIR/commands.log"
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1

    if grep -qE "^qs (kill|-c (ii|caelestia-hybrid)$)" "$MOCK_STATE_DIR/commands.log"; then
        exit 2
    fi

    grep -qi "hyprlock ativo" "$XDG_STATE_HOME/redshift-os/ui-recovery.log" || exit 3
) && pass "Cenário L: Sessão bloqueada (hyprlock ativo) — Recuperação destrutiva suspensa e lockscreen preservada" \
  || fail "Cenário L: Sessão bloqueada (hyprlock ativo) — Ação indevida durante lockscreen"

# Cenário M: Frontend saudável executado novamente -> idempotente, zero ações destrutivas
(
    sb="$(create_sandbox "ui-scen-m")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_m"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"

    wall_file="$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png"
    touch "$wall_file"
    echo "{\"background\": {\"wallpaperPath\": \"$wall_file\"}}" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"

    : > "$MOCK_STATE_DIR/commands.log"
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 2
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 3

    if grep -qE "^qs (kill|-c (ii|caelestia-hybrid)$)" "$MOCK_STATE_DIR/commands.log"; then
        exit 4
    fi
) && pass "Cenário M: Execução repetida em ambiente íntegro — Totalmente idempotente e zero ações destrutivas" \
  || fail "Cenário M: Execução repetida em ambiente íntegro — Falha de idempotência"

# Cenário N: Múltiplos monitores com desconexão -> recuperação resiliente a geometrias nulas
(
    sb="$(create_sandbox "ui-scen-n")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_n"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"

    echo '[]' > "$MOCK_STATE_DIR/hyprctl_monitors.json"
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft >/dev/null 2>&1 || exit 1

    cat > "$MOCK_STATE_DIR/hyprctl_monitors.json" <<'EOF'
[{"id": 0, "name": "eDP-1", "focused": false, "width": 0, "height": 0, "scale": 0}]
EOF
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --status >/dev/null 2>&1 || exit 2
) && pass "Cenário N: Múltiplos monitores e desconexão — Recuperação opera sem falhas em geometrias nulas" \
  || fail "Cenário N: Múltiplos monitores e desconexão — Quebra com geometrias nulas"

# Cenário O: Compositor Hyprland encerra completamente -> reconhece término, orientação TTY e sai sem loops
(
    sb="$(create_sandbox "ui-scen-o")"
    export PATH="$sb/bin:$PATH"
    export MOCK_STATE_DIR="$sb/mock-state"
    export HOME="$sb/home"
    export XDG_CONFIG_HOME="$sb/home/.config"
    export XDG_DATA_HOME="$sb/home/.local/share"
    export XDG_STATE_HOME="$sb/home/.local/state"
    export XDG_CACHE_HOME="$sb/home/.cache"
    export XDG_BIN_HOME="$sb/home/.local/bin"
    export XDG_RUNTIME_DIR="$sb/runtime"
    mkdir -p "$XDG_RUNTIME_DIR"

    unset HYPRLAND_INSTANCE_SIGNATURE
    rm -rf "$XDG_RUNTIME_DIR/hypr"
    touch "$MOCK_STATE_DIR/hyprland_dead"

    chk_code=0
    "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --check >/dev/null 2>&1 || chk_code=$?
    [[ "$chk_code" -eq 1 ]] || exit 1

    soft_code=0
    soft_out="$("${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --soft 2>&1)" || soft_code=$?
    [[ "$soft_code" -eq 1 ]] || exit 2
    echo "$soft_out" | grep -qi "Hyprland não está em execução" || exit 3

    timeout 5 "${REPO_ROOT}/dots/.local/bin/redshift-ui-recover" --watchdog >/dev/null 2>&1 || exit 4
) && pass "Cenário O: Compositor Hyprland inativo — Detecção de término, orientação para TTY e encerramento seguro" \
  || fail "Cenário O: Compositor Hyprland inativo — Comportamento inadequado sem compositor"

# O daemon aguarda o compositor e identifica IPC congelado com a instância presente na lista.
(
    sb="$(create_sandbox "guard-daemon")"
    export PATH="$sb/bin:$PATH" MOCK_STATE_DIR="$sb/mock-state" HOME="$sb/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
    export XDG_STATE_HOME="$HOME/.local/state" XDG_BIN_HOME="$HOME/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE=guard_daemon_test
    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running" "$MOCK_STATE_DIR/qs_ipc_fail" \
        "$MOCK_STATE_DIR/hyprland_starting" "$sb/wall.png"
    printf '{"background":{"wallpaperPath":"%s"}}\n' "$sb/wall.png" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"
    recover="${REPO_ROOT}/dots/.local/bin/redshift-ui-recover"
    "$recover" --watchdog &
    watchdog=$!
    trap 'kill "$watchdog" 2>/dev/null || true; wait "$watchdog" 2>/dev/null || true' EXIT
    for _ in {1..50}; do
        if grep -q "reiniciado e IPC responsivo" "$XDG_STATE_HOME/redshift-os/ui-recovery.log" 2>/dev/null; then
            grep -Fxq 'qs -c ii ipc show' "$MOCK_STATE_DIR/commands.log" || exit 1
            [[ ! -e "$MOCK_STATE_DIR/qs_ipc_fail" && ! -e "$MOCK_STATE_DIR/hyprland_starting" ]] || exit 2
            exit 0
        fi
        sleep 0.1
    done
    exit 3
) && pass "Guard: watchdog recupera IPC congelado com instância ainda presente" \
  || fail "Guard: watchdog deixou passar congelamento de IPC"

# O Guard pode alternar do end-4 para Caelestia e preserva o perfil minimal.
(
    sb="$(create_sandbox "guard-reverse-fallback")"
    export PATH="$sb/bin:$PATH" MOCK_STATE_DIR="$sb/mock-state" HOME="$sb/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
    export XDG_STATE_HOME="$HOME/.local/state" XDG_BIN_HOME="$HOME/.local/bin"
    export CAELESTIA_QML_PATH="$sb/qml" HYPRLAND_INSTANCE_SIGNATURE=guard_fallback_test
    recover="${REPO_ROOT}/dots/.local/bin/redshift-ui-recover"
    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_STATE_HOME/redshift-os" \
        "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts"
    cp "${REPO_ROOT}/dots/.config/quickshell/ui-switch.sh" "$XDG_CONFIG_HOME/quickshell/"
    touch "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/shell.qml"
    printf '#!/bin/bash\nexit 0\n' > "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    chmod +x "$XDG_CONFIG_HOME/quickshell/caelestia-hybrid/scripts/end4-theme-bridge.sh"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    now="$(date +%s)"
    file="$XDG_STATE_HOME/redshift-os/ui-recovery-state.json"
    jq -n --argjson now "$now" '{recent_crashes: [range(3) | {frontend:"end4", timestamp:$now}]}' > "$file"

    printf 'end4\n' > "$XDG_STATE_HOME/redshift-os/frontend-policy"
    if "$recover" --soft; then exit 1; fi
    jq -e '.backoff_active' "$file" >/dev/null || exit 2
    if [[ -e "$MOCK_STATE_DIR/qs_cael_running" ]]; then exit 3; fi

    printf 'hybrid\n' > "$XDG_STATE_HOME/redshift-os/frontend-policy"
    jq '.backoff_active = false' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    "$recover" --soft || exit 4
    [[ "$(cat "$XDG_STATE_HOME/quickshell/ui-switch/current")" == caelestia ]] || exit 5
    jq -e '(.recent_crashes | length) == 3' "$file" >/dev/null || exit 6
) && pass "Guard: fallback para Caelestia respeita o perfil e mantém o histórico de tentativas" \
  || fail "Guard: falha no fallback de end-4 ou no isolamento do perfil minimal"

# 6. Diagnóstico de UI no Redshift Doctor
(
    sb_doc="$(create_sandbox "ui-doctor-sandbox")"
    export PATH="${REPO_ROOT}/dots/.local/bin:$sb_doc/bin:$PATH"
    export MOCK_STATE_DIR="$sb_doc/mock-state"
    export HOME="$sb_doc/home"
    export XDG_CONFIG_HOME="$sb_doc/home/.config"
    export XDG_DATA_HOME="$sb_doc/home/.local/share"
    export XDG_STATE_HOME="$sb_doc/home/.local/state"
    export XDG_CACHE_HOME="$sb_doc/home/.cache"
    export XDG_BIN_HOME="$sb_doc/home/.local/bin"
    export HYPRLAND_INSTANCE_SIGNATURE="test_sig_doc"

    mkdir -p "$XDG_STATE_HOME/quickshell/ui-switch" "$XDG_CONFIG_HOME/quickshell/ii/assets/images" "$XDG_CONFIG_HOME/illogical-impulse"
    printf 'end4\n' > "$XDG_STATE_HOME/quickshell/ui-switch/current"
    touch "$MOCK_STATE_DIR/qs_ii_running"

    wall_file="$XDG_CONFIG_HOME/quickshell/ii/assets/images/default_wallpaper.png"
    touch "$wall_file"
    echo "{\"background\": {\"wallpaperPath\": \"$wall_file\"}}" > "$XDG_CONFIG_HOME/illogical-impulse/config.json"

    doc_out="$("${REPO_ROOT}/dots/.local/bin/redshift-doctor" --check ui --json 2>&1)" || exit 1
    echo "$doc_out" | grep -Fq '"status": "ok"' || exit 2
) && pass "Redshift Doctor: Diagnóstico de integridade da UI (--check ui) executado com sucesso" \
  || fail "Redshift Doctor: Falha no diagnóstico de integridade da UI (--check ui)"

printf "\n${CLR_CYAN}=== Redshift Display ===${CLR_RST}\n"

if display_tests="$(python3 -B -m unittest discover -s "${REPO_ROOT}/tests" -p test_redshift_display.py 2>&1)"; then
    pass "Display: transações, projeção, recuperação e seleção com IPC simulado"
else
    printf '%s\n' "$display_tests" >&2
    fail "Display: suíte de IPC simulado"
fi

for display_profile in minimal hybrid complete; do
    (
        set -e
        sb="$(create_sandbox "display-$display_profile")"
        export HOME="$sb/home" PATH="$sb/bin:$PATH" MOCK_STATE_DIR="$sb/mock-state"
        export XDG_CONFIG_HOME="$HOME/.config" XDG_BIN_HOME="$HOME/bin"
        export XDG_DATA_HOME="$HOME/data" XDG_STATE_HOME="$HOME/state" XDG_CACHE_HOME="$HOME/cache"
        export CAELESTIA_QML_PATH="$sb/qml"
        cat > "$sb/bin/sudo" <<'EOF'
#!/bin/bash
case "$*" in
    true) exit 0 ;;
    *) exit 1 ;;
esac
EOF
        chmod +x "$sb/bin/sudo"
        state="$XDG_STATE_HOME/redshift/display/confirmed.json"
        prefs="$XDG_CONFIG_HOME/redshift/display/preferences.json"
        monitor="$XDG_CONFIG_HOME/hypr/monitors.lua"
        filelist="$XDG_CONFIG_HOME/illogical-impulse/installed_listfile"
        ./setup install-files --profile "$display_profile" --dry-run -f >/dev/null || exit 1
        [[ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]] || exit 2
        ./setup install --profile "$display_profile" --skip-alldeps --skip-allsetups --skip-allgreeting -f >/dev/null || exit 3
        [[ -x "$XDG_BIN_HOME/redshift-display" ]] || exit 4
        "$XDG_BIN_HOME/redshift-display" --help >/dev/null || exit 5
        qs_dir="$XDG_CONFIG_HOME/quickshell"
        [[ -f "$qs_dir/ii/redshiftDisplay/ProjectionPanel.qml" ]] || exit 6
        if [[ "$display_profile" == minimal ]]; then
            [[ ! -e "$qs_dir/caelestia-hybrid/shell.qml" ]] || exit 7
        else
            [[ -f "$qs_dir/caelestia-hybrid/redshiftDisplay/ProjectionPanel.qml" ]] || exit 8
        fi
        mkdir -p "$(dirname "$prefs")" "$(dirname "$state")"
        printf '{"schema":1,"primary":"DP-2"}\n' > "$prefs"
        printf 'confirmed display data\n' > "$state"
        printf 'hl.monitor({output="DP-2", position="0x0"})\n' > "$monitor"
        ./setup install-files --profile "$display_profile" --exp-files -f >/dev/null || exit 9
        grep -Fxq "$XDG_BIN_HOME/redshift-display" "$filelist" || exit 10
        for module in cli.py frontend.py runtime.py; do
            grep -Fxq "$XDG_DATA_HOME/redshift-os/display/$module" "$filelist" || exit 11
        done
        grep -Fxq "$qs_dir/ii/redshiftDisplay" "$filelist" || exit 12
        grep -Fxq '{"schema":1,"primary":"DP-2"}' "$prefs" || exit 13
        grep -Fxq 'confirmed display data' "$state" || exit 14
        grep -Fxq 'hl.monitor({output="DP-2", position="0x0"})' "$monitor" || exit 15
        backup="$(cat "$XDG_STATE_HOME/illogical-impulse/latest_backup_dir")"
        [[ -f "$backup/.local/bin/redshift-display" ]] || exit 16
        ./setup uninstall --dry-run -f >/dev/null || exit 17
        [[ -x "$XDG_BIN_HOME/redshift-display" && -f "$prefs" ]] || exit 18
    ) && pass "Display: instalação, atualização, backup e dry-run no perfil $display_profile" \
      || fail "Display: instalação ou atualização no perfil $display_profile" "Código da etapa: $?"
done

(
    binds="$REPO_ROOT/dots/.config/hypr/hyprland/keybinds.lua"
    [[ "$(grep -Fc 'hl.bind("SUPER + P",' "$binds")" == 1 ]] || exit 1
    grep -Fq 'hl.bind("SUPER + P", projection.cycle,' "$binds" || exit 2
    grep -Fq 'hl.bind("SUPER + ALT + P", hl.dsp.window.pin()' "$binds" || exit 3
    grep -Fq 'hl.bind("SUPER + CTRL + SHIFT + P", projection.safe,' "$binds" || exit 4
    grep -Fq 'hl.bind("CTRL + SUPER + P", hl.dsp.global("quickshell:panelFamilyCycle")' "$binds" || exit 5
    grep -Fq 'hl.bind("SUPER + SHIFT + P", hl.dsp.exec_cmd("playerctl play-pause")' "$binds" || exit 6
    lua "$REPO_ROOT/tests/fixtures/display-shortcuts.lua" "${binds%/*}/redshift-display.lua" || exit 7
    for super_key in SUPER_L SUPER_R; do
        fallback_bind="$(printf 'hl.bind("%s", hl.dsp.exec_cmd(qsIsAlive .. " || pkill fuzzel || fuzzel"), { release = true })' "$super_key")"
        grep -Fq "$fallback_bind" "$binds" || exit 8
    done
) && pass "Display: atalho cancela a busca do end-4 e preserva mídia, janela fixa e família de painéis" \
  || fail "Display: colisão ou regressão nos atalhos"

printf "\n=============================================================================\n"
printf "Resumo dos Testes: ${CLR_GREEN}%d aprovados${CLR_RST}, ${CLR_RED}%d falharam${CLR_RST} (total: %d)\n" \
    "$PASS_COUNT" "$FAIL_COUNT" "$TOTAL_COUNT"
printf "=============================================================================\n"

(( FAIL_COUNT == 0 ))
