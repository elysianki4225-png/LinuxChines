#!/usr/bin/env bash
# =============================================================================
#  LinuxChines · Linux 中文输入法 + 显卡驱动「一键傻瓜式」安装 / 修复脚本
# -----------------------------------------------------------------------------
#  项目主页 : https://github.com/elysianki4225-png/LinuxChines
#  适用系统 : Linux Mint 21.x / 22.x（Cinnamon / MATE / XFCE）
#             Zorin OS 16 / 17 / 18.x（GNOME 定制，含 Lite 的 XFCE）
#             Ubuntu 22.04 / 24.04，以及其它基于 Ubuntu 的发行版
#  许可证   : MIT
#  版本     : 2.0.0
# -----------------------------------------------------------------------------
#  用法（任选其一）：
#     bash install-zh-ime.sh               交互式：先问你要装输入法还是显卡驱动
#     bash install-zh-ime.sh --ime         只装 / 修复中文输入法（原来的默认行为）
#     bash install-zh-ime.sh --gpu         只装 / 修复显卡驱动（N 卡 40/50 系、A 卡）
#     bash install-zh-ime.sh --repair      装完不能打字？一键自动修复输入法
#     bash install-zh-ime.sh --status      只体检（输入法 + 显卡），不修改任何东西
#     bash install-zh-ime.sh --uninstall   卸载本脚本对输入法所做的修改（恢复备份）
#     bash install-zh-ime.sh --help        查看全部参数
#
#  常用参数：
#     --yes            无人值守（全部使用推荐选项）
#     --dry-run        只演示，不真正改系统
#     --style windows  安装完成后自动设成 Windows 输入法习惯
#     --style default  保持 Linux 默认习惯
#     --dict           顺便安装 36MB 增强中文词库（默认询问）
#     --no-dict        不安装增强词库
#     --verbose        显示命令详细输出
# =============================================================================

# 说明：status_line / backup_file 等辅助函数不会失败，
# 因此 `A && B || C` 的短路写法在这里是安全的。
# shellcheck disable=SC2015,SC2009,SC2012
set -Eeuo pipefail
umask 022

# ------------------------------------------------------------------ 常量
readonly SCRIPT_VERSION="2.0.0"
readonly PROJECT_NAME="LinuxChines 中文输入法一键脚本"
readonly PROJECT_URL="https://github.com/elysianki4225-png/LinuxChines"
readonly STATE_DIR_NAME="linuxchines-ime"
readonly MARKER="# 该文件由 LinuxChines 脚本生成（$PROJECT_URL）"
readonly MARKER_BEGIN="# >>> LinuxChines 中文输入法 >>>"
readonly MARKER_END="# <<< LinuxChines 中文输入法 <<<"
readonly APT_LOCK_TIMEOUT=180
APT_SERIES=""

# ------------------------------------------------------------------ 运行状态
DRY_RUN=0
VERBOSE=0
ASSUME_YES=0
INTERACTIVE="auto"
STYLE_CHOICE=""          # windows | default | ask(安装完再问)
INSTALL_DICT=""          # yes | no | ask
FORCE=0                  # --force
NO_START=0               # 不尝试启动 fcitx5（CI / SSH 用）
NVIDIA_BRANCH=""         # --nvidia-branch N：强制指定驱动大版本
MODE_EXPLICIT=0          # 用户是否在命令行里明确指定了要做什么
SKIP_REBOOT_PROMPT=0     # --both 模式下先不弹重启，等两个都做完再问
MESA_UNDO=0              # --gpu-undo-mesa：撤销 kisak-mesa PPA

# ------------------------------------------------------------------ 用户 / 目标
EUID_IS_ROOT=0
TARGET_USER=""
TARGET_UID=""
TARGET_GID=""
TARGET_HOME=""
TARGET_GROUP=""

# ------------------------------------------------------------------ 探测结果（全局，由 detect_* 填充）
OS_ID=""
OS_NAME=""
OS_VERSION=""
OS_BASE=""
IS_MINT=0
IS_UBUNTU=0
IS_DEBIAN=0
IS_ZORIN=0
IS_POP=0
DISTRO_LABEL=""          # 给用户看的发行版名字（Mint / Zorin OS / Ubuntu …）
UBUNTU_CODENAME=""

ARCH=""
DESKTOP=""
SESSION_TYPE=""
DISTRO_OK=0

LOG_FILE=""
ERROR_SHOWN=0
CHOICE=1
IS_WINDOWS_STYLE=0

# =============================================================================
#  一、输出与交互
# =============================================================================

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'; C_CYAN=$'\033[36m'
else
    C_RESET=""; C_BOLD=""; C_DIM=""
    C_RED=""; C_GREEN=""; C_YELLOW=""
    C_BLUE=""; C_CYAN=""
fi

init_log() {
    local log_dir="${TMPDIR:-/tmp}"
    LOG_FILE="${log_dir}/linuxchines-ime-$(date +%Y%m%d-%H%M%S).log"
    : >"$LOG_FILE" 2>/dev/null || LOG_FILE=""
    if [[ -n $LOG_FILE ]]; then
        {
            echo "$PROJECT_NAME v$SCRIPT_VERSION"
            echo "时间: $(date -Is)"
            echo "命令行: $0 $*"
            echo "OS: $(uname -a)"
        } >>"$LOG_FILE" 2>/dev/null || true
    fi
}

log_line() {
    [[ -n $LOG_FILE ]] || return 0
    printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >>"$LOG_FILE" 2>/dev/null || true
}

say()  { printf '%s\n' "$*"; }
info() { printf '%s\n' "$*"; }
ok()   { printf '%s\n' "${C_GREEN}✔${C_RESET} $*"; }
warn() { printf '%s\n' "${C_YELLOW}⚠${C_RESET} $*"; }
err()  { printf '%s\n' "${C_RED}✘${C_RESET} $*" >&2; }
note() { printf '%s\n' "${C_DIM}$*${C_RESET}"; }

step() {
    local n="$1"; shift
    printf '\n%s\n' "${C_BOLD}${C_CYAN}[$n] $*${C_RESET}"
}

hr() { printf '%s\n' "--------------------------------------------------------------------"; }

die() {
    err "$*"
    if [[ -n $LOG_FILE ]]; then
        note "详细日志：$LOG_FILE"
    fi
    note "需要帮助？到 $PROJECT_URL/issues 反馈，并附上上面的日志。"
    exit 1
}

on_error() {
    local rc=$1 line=${2:-?}
    trap - ERR
    ((ERROR_SHOWN)) && exit "$rc"
    ERROR_SHOWN=1
    err "脚本在第 $line 行遇到错误（退出码 $rc）。"
    if [[ -n $LOG_FILE ]]; then
        note "详细日志：$LOG_FILE"
        note "最后几行日志："
        tail -n 15 "$LOG_FILE" 2>/dev/null | sed 's/^/    /' || true
    fi
    note "多数问题可以直接运行：bash $0 --repair"
    exit "$rc"
}
trap 'on_error $? $LINENO' ERR
trap 'log_line "收到中断信号，退出"' INT TERM

interactive_on() {
    case $INTERACTIVE in
        yes) return 0 ;;
        no)  return 1 ;;
    esac
    # 自动：终端可用，或能打开 /dev/tty（兼容 curl | bash 场景），且不是 --yes
    if ((ASSUME_YES)); then return 1; fi
    [[ -t 0 && -t 1 ]] && return 0
    [[ -r /dev/tty && -t 1 ]] && return 0
    return 1
}

# 保证 curl | bash 时也能从键盘读取输入
attach_tty_if_possible() {
    if [[ ! -t 0 ]] && (( ! ASSUME_YES )) && [[ -e /dev/tty ]]; then
        if ( : </dev/tty ) >/dev/null 2>&1; then
            exec </dev/tty
        fi
    fi
}

# 读取一行；读不到时返回默认值
ui_read() {
    local prompt="$1" default="${2:-}" ans=""
    if ! interactive_on; then printf '%s' "$default"; return 0; fi
    if ! read -r -p "$prompt" ans; then
        ans=""
    fi
    [[ -z $ans ]] && ans=$default
    printf '%s' "$ans"
}

ui_yesno() {
    # $1=问题 $2=默认(y/n)  -> 0=是 1=否
    local q="$1" def="${2:-y}" hint ans
    if [[ $def == y ]]; then hint="[Y/n]"; else hint="[y/N]"; fi
    if ! interactive_on; then
        # 非交互模式：显式 --yes 表示“全部都同意”；否则按默认值
        if ((ASSUME_YES)); then return 0; fi
        [[ $def == y ]]
        return $?
    fi
    while true; do
        ans=$(ui_read "$q $hint " "")
        case "$ans" in
            "") [[ $def == y ]]; return $? ;;
            y|Y|yes|YES|是|好|ok|OK) return 0 ;;
            n|N|no|NO|不|否|不是) return 1 ;;
            *) warn "请输入 y 或 n（直接回车表示默认）" ;;
        esac
    done
}

# ui_choice "问题" "选项1" "选项2" ...；结果写入 CHOICE
ui_choice() {
    local q="$1"; shift
    local -a opts=("$@")
    local i ans
    CHOICE=1
    if ! interactive_on; then return 0; fi
    say ""
    say "${C_BOLD}$q${C_RESET}"
    for i in "${!opts[@]}"; do
        printf '  %s%d)%s %s\n' "$C_CYAN" "$((i + 1))" "$C_RESET" "${opts[$i]}"
    done
    while true; do
        ans=$(ui_read "请选择 [1-${#opts[@]}]（回车=1）: " "1")
        if [[ $ans =~ ^[0-9]+$ ]] && ((ans >= 1 && ans <= ${#opts[@]})); then
            CHOICE=$ans
            return 0
        fi
        warn "请输入 1 到 ${#opts[@]} 之间的数字"
    done
}

# 日志 + 高亮执行命令
print_dry() {
    printf '   %s[dry-run]%s %s\n' "$C_DIM" "$C_RESET" "$*"
    log_line "DRY-RUN: $*"
}

# 以当前用户身份执行（记录日志、支持 dry-run）
run() {
    log_line "CMD: $*"
    if ((DRY_RUN)); then print_dry "$*"; return 0; fi
    if ((VERBOSE)); then
        local rc=0
        "$@" 2>&1 | tee -a "$LOG_FILE" || rc=$?
        return "$rc"
    fi
    "$@" >>"$LOG_FILE" 2>&1
}

# 以 root 身份执行
# shellcheck disable=SC2024
run_root() {
    log_line "ROOT: $*"
    if ((DRY_RUN)); then print_dry "sudo $*"; return 0; fi
    local rc=0
    if ((EUID_IS_ROOT)); then
        if ((VERBOSE)); then
            "$@" 2>&1 | tee -a "$LOG_FILE" || rc=$?
        else
            "$@" >>"$LOG_FILE" 2>&1 || rc=$?
        fi
    else
        if ((VERBOSE)); then
            sudo "$@" 2>&1 | tee -a "$LOG_FILE" || rc=$?
        else
            sudo "$@" >>"$LOG_FILE" 2>&1 || rc=$?
        fi
    fi
    return "$rc"
}

# 可捕获输出的执行版：stdout 留给调用者（用于 $(...) 读取命令输出）
run_capture() {
    log_line "CMD(capture): $*"
    if ((DRY_RUN)); then return 0; fi
    "$@" 2>>"$LOG_FILE"
}

run_root_capture() {
    log_line "ROOT(capture): $*"
    if ((DRY_RUN)); then return 0; fi
    if ((EUID_IS_ROOT)); then
        "$@" 2>>"$LOG_FILE"
    else
        sudo "$@" 2>>"$LOG_FILE"
    fi
}

run_as_target_capture() {
    log_line "USER(capture)[$TARGET_USER]: $*"
    if ((DRY_RUN)); then return 0; fi
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
        local -a envs=(
            "HOME=$TARGET_HOME"
            "USER=$TARGET_USER"
            "LOGNAME=$TARGET_USER"
            "PATH=$PATH"
            "XDG_RUNTIME_DIR=/run/user/$TARGET_UID"
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$TARGET_UID/bus"
        )
        [[ -n ${DISPLAY:-} ]] && envs+=("DISPLAY=$DISPLAY")
        [[ -f $TARGET_HOME/.Xauthority ]] && envs+=("XAUTHORITY=$TARGET_HOME/.Xauthority")
        sudo -u "$TARGET_USER" env "${envs[@]}" "$@" 2>>"$LOG_FILE"
    else
        "$@" 2>>"$LOG_FILE"
    fi
}

# 以“目标用户”身份执行（脚本被 sudo 启动时，用于桌面相关命令）
run_as_target() {
    log_line "USER[$TARGET_USER]: $*"
    if ((DRY_RUN)); then print_dry "$*"; return 0; fi
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
        local -a envs=(
            "HOME=$TARGET_HOME"
            "USER=$TARGET_USER"
            "LOGNAME=$TARGET_USER"
            "PATH=$PATH"
            "XDG_RUNTIME_DIR=/run/user/$TARGET_UID"
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$TARGET_UID/bus"
        )
        [[ -n ${DISPLAY:-} ]] && envs+=("DISPLAY=$DISPLAY")
        [[ -f $TARGET_HOME/.Xauthority ]] && envs+=("XAUTHORITY=$TARGET_HOME/.Xauthority")
        run sudo -u "$TARGET_USER" env "${envs[@]}" "$@"
    else
        run "$@"
    fi
}

# 读取目标用户的 gsettings（读不到返回空）
gs_get() {
    gs_get_as "$1" "$2"
}
gs_get_as() {
    local schema="$1" key="$2" out=""
    command -v gsettings >/dev/null 2>&1 || return 0
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 && -S /run/user/$TARGET_UID/bus ]]; then
        out=$(run_as_target_capture gsettings get "$schema" "$key" 2>/dev/null) || out=""
    else
        out=$(gsettings get "$schema" "$key" 2>/dev/null) || out=""
    fi
    printf '%s' "$out"
}

# 用户 D-Bus 会话是否可用（决定桌面快捷键能不能改）
user_session_available() {
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
        [[ -S /run/user/$TARGET_UID/bus ]]
        return $?
    fi
    return 0
}

gs_set_user() { # gs_set_user <schema> <key> <value>
    if ((DRY_RUN)); then print_dry "gsettings set $1 $2 $3"; return 0; fi
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]] && ! user_session_available; then
        warn "没有检测到桌面会话（可能是在 SSH / 文本终端下运行的），跳过修改「$2」"
        note "登录图形界面后再运行一次 --repair 就能改。"
        return 1
    fi
    run_as_target gsettings set "$1" "$2" "$3"
}

as_target() {
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
        sudo -u "$TARGET_USER" env "HOME=$TARGET_HOME" "$@"
    else
        "$@"
    fi
}

# =============================================================================
#  二、参数解析
# =============================================================================
usage() {
    # 头部注释块从第 2 行到第一处 '# ====…' 结束的分隔线
    local end
    end=$(awk 'NR>1 && /^# ={20,}$/ { print NR; exit }' "$0")
    [[ -n $end ]] || end=26
    sed -n "2,${end}p" "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

parse_args() {
    while (($#)); do
        case "$1" in
            -h|--help) usage ;;
            -V|--version) printf '%s\n' "$PROJECT_NAME v$SCRIPT_VERSION"; exit 0 ;;
            -y|--yes|--non-interactive) ASSUME_YES=1 ;;
            --interactive) INTERACTIVE=yes ;;
            --no-interactive) INTERACTIVE=no ;;
            --dry-run) DRY_RUN=1 ;;
            --verbose|-v) VERBOSE=1 ;;
            --ime|--input|--chinese|--fcitx) MODE=install; MODE_EXPLICIT=1 ;;
            --gpu|--driver|--nvidia|--amdgpu) MODE=gpu; MODE_EXPLICIT=1 ;;
            --both|--all) MODE=both; MODE_EXPLICIT=1 ;;
            --nvidia-branch)
                shift || true
                [[ ${1:-} =~ ^[0-9]+$ ]] || die "--nvidia-branch 后面要跟大版本号，例如 580"
                NVIDIA_BRANCH="$1"
                ;;
            --gpu-undo-mesa|--undo-mesa) MESA_UNDO=1 ;;
            --repair|--fix) MODE=repair; MODE_EXPLICIT=1 ;;
            --status|--check|--diagnose) MODE=status; MODE_EXPLICIT=1 ;;
            --uninstall|--remove) MODE=uninstall; MODE_EXPLICIT=1 ;;
            --install) MODE=install; MODE_EXPLICIT=1 ;;
            --style)
                shift || true
                case "${1:-}" in
                    windows|win) STYLE_CHOICE=windows ;;
                    linux|default|fcitx) STYLE_CHOICE=default ;;
                    ask) STYLE_CHOICE=ask ;;
                    *) die "--style 只能是 windows / default / ask" ;;
                esac
                ;;
            --windows) STYLE_CHOICE=windows ;;
            --dict) INSTALL_DICT=yes ;;
            --no-dict) INSTALL_DICT=no ;;
            --force) FORCE=1 ;;
            --no-start) NO_START=1 ;;
            *)
                err "未知参数：$1"
                note "运行 bash $0 --help 查看用法"
                exit 2
                ;;
        esac
        shift
    done
}

# =============================================================================
#  三、系统探测
# =============================================================================

read_os_release() {
    local f="/etc/os-release"
    [[ -r $f ]] || f="/usr/lib/os-release"
    [[ -r $f ]] || return 0
    # shellcheck disable=SC1090
    . "$f"
    OS_ID="${ID:-}"
    OS_NAME="${NAME:-}"
    OS_VERSION="${VERSION_ID:-}"
    OS_BASE="${ID_LIKE:-}"
    UBUNTU_CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"

}

detect_target_user() {
    EUID_IS_ROOT=0
    if [[ $(id -u) -eq 0 && -n ${USER:-} && ${USER} != root ]]; then
        # 用了 sudo 但保留了真实用户环境：以当前用户为准最可靠
        TARGET_USER="$USER"
        EUID_IS_ROOT=1
    elif [[ $(id -u) -eq 0 ]]; then
        EUID_IS_ROOT=1
        if [[ -n ${PKEXEC_UID:-} ]]; then
            TARGET_USER=$(getent passwd "$PKEXEC_UID" 2>/dev/null | cut -d: -f1 || true)
        elif [[ -n ${SUDO_USER:-} && ${SUDO_USER} != root ]]; then
            TARGET_USER="$SUDO_USER"
        else
            # 直接以 root 登录（极少见）：找最近登录的普通用户
            TARGET_USER=$(loginctl list-sessions --no-legend 2>/dev/null |
                awk '{print $3}' | grep -v -e '^root$' -e '^$' | head -n1 || true)
            if [[ -z $TARGET_USER ]]; then
                TARGET_USER=$(getent passwd | awk -F: '$3>=1000 && $3<65534 {print $1; exit}')
            fi
        fi
        [[ -n $TARGET_USER ]] || die "无法确定要配置的普通用户。请用普通用户运行，或加 sudo -u 用户名。"
    else
        TARGET_USER=$(id -un)
    fi
    TARGET_UID=$(id -u "$TARGET_USER")
    TARGET_GID=$(id -g "$TARGET_USER")
    : "${TARGET_GID:?}"
    TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
    TARGET_GROUP=$(id -gn "$TARGET_USER")
    [[ -d $TARGET_HOME ]] || die "找不到用户 $TARGET_USER 的家目录：$TARGET_HOME"
    STATE_DIR="$TARGET_HOME/.local/state/$STATE_DIR_NAME"
    BACKUP_DIR="$STATE_DIR/backup-$(date +%Y%m%d-%H%M%S)"
}

detect_os() {
    read_os_release
    ARCH=$(dpkg --print-architecture 2>/dev/null) || ARCH=""
    [[ -n $ARCH ]] || ARCH=$(uname -m)
    if [[ $OS_ID == linuxmint ]]; then
        IS_MINT=1
        DISTRO_OK=1
        DISTRO_LABEL="Linux Mint"
    elif [[ $OS_ID == zorin ]]; then
        IS_ZORIN=1
        DISTRO_OK=1
        DISTRO_LABEL="Zorin OS"
    elif [[ $OS_ID == pop ]]; then
        IS_POP=1
        DISTRO_OK=1
        DISTRO_LABEL="Pop!_OS"
    elif [[ $OS_ID == ubuntu ]]; then
        IS_UBUNTU=1
        DISTRO_OK=1
        DISTRO_LABEL="Ubuntu"
    elif [[ $OS_ID == debian ]]; then
        IS_DEBIAN=1; : "$IS_DEBIAN"
        DISTRO_OK=1
        DISTRO_LABEL="Debian"
    elif [[ $OS_BASE == *ubuntu* || $OS_BASE == *debian* ]]; then
        DISTRO_OK=1
        DISTRO_LABEL="${OS_NAME:-$OS_ID}"
    fi
    [[ -n $DISTRO_LABEL ]] || DISTRO_LABEL="${OS_NAME:-Linux}"
    # Zorin 的版本号是 16/17/18，它对应的 Ubuntu 代号在 UBUNTU_CODENAME 里
    if ((IS_ZORIN)) && [[ -z $UBUNTU_CODENAME ]]; then
        case $OS_VERSION in
            16*) UBUNTU_CODENAME=focal ;;
            17*) UBUNTU_CODENAME=jammy ;;
            18*|19*) UBUNTU_CODENAME=noble ;;
        esac
    fi
    if ! command -v apt-get >/dev/null 2>&1; then
        die "这不是基于 APT 的系统（没找到 apt-get）。本脚本支持 Linux Mint / Zorin OS / Ubuntu / Debian。"
    fi
    if ((!DISTRO_OK)); then
        warn "未识别的系统：$OS_NAME $OS_VERSION（不是 Mint/Zorin/Ubuntu/Debian）"
        if ! ui_yesno "仍然尝试继续吗？（风险自负）" n; then
            exit 1
        fi
    fi
    # Ubuntu 版本太低不支持 fcitx5 的新包
    if ((IS_MINT)); then
        local major="${OS_VERSION%%.*}"
        if [[ $major =~ ^[0-9]+$ ]] && ((major < 21)); then
            warn "Linux Mint $OS_VERSION 版本较老，脚本会尽量适配，但可能出现软件包缺失。"
        fi
    fi
    if ((IS_ZORIN)); then
        local major="${OS_VERSION%%.*}"
        if [[ $major =~ ^[0-9]+$ ]] && ((major < 16)); then
            warn "Zorin OS $OS_VERSION 太老了（基于 Ubuntu 16.04），fcitx5 支持不完整，建议升级系统。"
        fi
    fi
    if [[ $(uname -m) == aarch64 || $ARCH == arm64 ]]; then
        warn "检测到 ARM 架构：fcitx5 可用，但部分可选组件（如 fcitx5-frontend-gtk4）可能缺失，脚本会自动跳过。"
    fi
    info "系统：${OS_NAME} ${OS_VERSION}（$ARCH）"
}

detect_session() {
    DESKTOP=""
    SESSION_TYPE=""
    local d
    for d in "${XDG_CURRENT_DESKTOP:-}" "${DESKTOP_SESSION:-}" "${GDMSESSION:-}"; do
        [[ -n $d ]] || continue
        case "${d,,}" in
            *cinnamon*) DESKTOP="cinnamon"; break ;;
            *xfce*)     DESKTOP="xfce";     break ;;
            *mate*)     DESKTOP="mate";     break ;;
            *zorin*)    DESKTOP="gnome";    break ;;   # Zorin 是 GNOME 定制
            *gnome*)    DESKTOP="gnome";    break ;;
        esac
    done
    if [[ -z $DESKTOP ]]; then
        if [[ -f /usr/share/zorin-desktop-session/xdg-current-desktop ]]; then DESKTOP="gnome"
        elif command -v cinnamon >/dev/null 2>&1; then DESKTOP="cinnamon"
        elif command -v xfce4-session >/dev/null 2>&1; then DESKTOP="xfce"
        elif command -v mate-session >/dev/null 2>&1; then DESKTOP="mate"
        elif command -v gnome-shell >/dev/null 2>&1; then DESKTOP="gnome"
        else DESKTOP="unknown"
        fi
    fi
    if [[ ${XDG_SESSION_TYPE:-} == wayland ]] || [[ ${WAYLAND_DISPLAY:-} == *wayland* ]]; then
        SESSION_TYPE="wayland"
    elif [[ -n ${DISPLAY:-} ]]; then
        SESSION_TYPE="x11"
    else
        # 没有图形会话（SSH、tty、被 sudo 启动且没继承环境）
        local sid=""
        if command -v loginctl >/dev/null 2>&1; then
            sid=$(loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$TARGET_USER" '$3==u {print $1; exit}') || sid=""
        fi
        if [[ -n $sid ]] && loginctl show-session "$sid" -p Type --value 2>/dev/null | grep -q wayland; then
            SESSION_TYPE="wayland"
        elif [[ -n ${DISPLAY:-} ]]; then
            SESSION_TYPE="x11"
        else
            SESSION_TYPE="unknown"
        fi
    fi
    local dname
    case $DESKTOP in
        cinnamon) dname="Cinnamon 桌面" ;;
        xfce)     dname="Xfce 桌面" ;;
        mate)     dname="MATE 桌面" ;;
        gnome)    if ((IS_ZORIN)); then dname="Zorin 桌面（GNOME 定制）"; else dname="GNOME 桌面"; fi ;;
        *)        dname="未知桌面（按 Xfce 处理）" ;;
    esac
    local sname
    case $SESSION_TYPE in
        wayland) sname="Wayland 会话" ;;
        x11)     sname="X11 会话" ;;
        *)       sname="会话类型未知" ;;
    esac
    info "桌面：${dname}（${sname}，用户 ${TARGET_USER}）"
}

# ------------------------------------------------------------------ 包工具
pkg_installed() { dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null | grep -q '^installed$'; }
pkg_available() { apt-cache show "$1" >/dev/null 2>&1 || return 1; }

# 输出：给定的包中，系统上“可用”的那些（每行一个）
pkgs_available() {
    local p
    for p in "$@"; do pkg_available "$p" && printf '%s\n' "$p"; done
}

# 是否有任何匹配的已安装包：pkgs_installed_any "fcitx" "fcitx-bin"
pkgs_installed_any() {
    local p
    for p in "$@"; do pkg_installed "$p" && return 0; done
    return 1
}

# Debian 软件包“候选版本”（没有则空）
pkg_candidate() { apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ {print $2; exit}'; }

ver_ge() { # $1 >= $2 ?
    [[ -n $1 && -n $2 ]] || return 1
    [[ $1 == "(none)" ]] && return 1
    [[ $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1) == "$1" ]]
}

# ------------------------------------------------------------------ 输入法状态
detect_im_state() {
    # 已安装 / 运行中的框架
    IBUS_INSTALLED=0; pkgs_installed_any ibus && IBUS_INSTALLED=1
    IBUS_RUNNING=0; pgrep -x ibus-daemon >/dev/null 2>&1 && IBUS_RUNNING=1

    FCITX4_INSTALLED=0
    pkgs_installed_any fcitx fcitx-bin fcitx-frontend-all fcitx-module-dbus && FCITX4_INSTALLED=1
    FCITX4_RUNNING=0; pgrep -x fcitx >/dev/null 2>&1 && FCITX4_RUNNING=1; : "$FCITX4_RUNNING"

    FCITX5_INSTALLED=0; pkgs_installed_any fcitx5 && FCITX5_INSTALLED=1
    FCITX5_RUNNING=0; pgrep -x fcitx5 >/dev/null 2>&1 && FCITX5_RUNNING=1

    SOGOU_INSTALLED=0
    pkgs_installed_any sogoupinyin sogouimebs fcitx-sogoupinyin && SOGOU_INSTALLED=1

    PINYIN_INSTALLED=0; pkgs_installed_any fcitx5-chinese-addons fcitx5-pinyin && PINYIN_INSTALLED=1
    CONFIGTOOL_INSTALLED=0; pkgs_installed_any fcitx5-config-qt fcitx5-configtool && CONFIGTOOL_INSTALLED=1

    # im-config 当前选择
    XINPUTRC_SELECTED=""
    if [[ -r $TARGET_HOME/.xinputrc ]]; then
        XINPUTRC_SELECTED=$(awk '/^run_im/ {print $2; exit}' "$TARGET_HOME/.xinputrc" 2>/dev/null || true)
    fi
    IM_FRAMEWORK="unknown"
    if [[ -n $XINPUTRC_SELECTED ]]; then
        IM_FRAMEWORK="$XINPUTRC_SELECTED"
    else
        local auto
        auto=$(im_config_selected || true)
        if [[ -f $TARGET_HOME/.xinputrc ]] && grep -q 'run_im ' "$TARGET_HOME/.xinputrc" 2>/dev/null; then
            auto=$(awk '/^run_im/ {print $2; exit}' "$TARGET_HOME/.xinputrc")
        fi
        [[ -n $auto ]] && IM_FRAMEWORK="auto:$auto" || IM_FRAMEWORK="auto"
    fi

    # 仓库里可用的 fcitx5 包（信息输出用）
    FCITX5_CORE_PKGS=$(pkgs_available fcitx5 2>/dev/null | tr '\n' ' ') || FCITX5_CORE_PKGS=""
    GTK_PKGS=$(pkgs_available fcitx5-frontend-gtk2 fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-gtk 2>/dev/null | tr '\n' ' ') || GTK_PKGS=""
    QT_PKGS=$(pkgs_available fcitx5-frontend-qt5 fcitx5-frontend-qt6 fcitx5-qt 2>/dev/null | tr '\n' ' ') || QT_PKGS=""
    log_line "可用包: core=[$FCITX5_CORE_PKGS] gtk=[$GTK_PKGS] qt=[$QT_PKGS]"

    # 已装的 GTK/Qt 前端模块（判断 .so 是否存在）
    local multiarch
    multiarch=$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null) || multiarch=""
    [[ -n $multiarch ]] || multiarch="x86_64-linux-gnu"
    GTK_MODULES_FOUND=""
    local v
    for v in 2.0 3.0 4.0; do
        if compgen -G "/usr/lib/$multiarch/gtk-$v/*/immodules/im-fcitx5*" >/dev/null 2>&1 ||
           compgen -G "/usr/lib/$multiarch/gtk-$v/immodules/im-fcitx5*" >/dev/null 2>&1; then
            GTK_MODULES_FOUND+="$v "
        fi
    done
    QT_MODULES_FOUND=""
    for v in 5 6; do
        if compgen -G "/usr/lib/$multiarch/qt$v/plugins/platforminputcontexts/libfcitx5platforminputcontextplugin*" >/dev/null 2>&1; then
            QT_MODULES_FOUND+="qt$v "
        fi
    done
    XIM_MODULE=0
    [[ -f /usr/lib/$multiarch/fcitx5/libxim.so ]] && XIM_MODULE=1

    # 中文环境
    FONT_CJK=0
    pkgs_installed_any fonts-noto-cjk fonts-wqy-zenhei fonts-wqy-microhei fonts-arphic-uming && FONT_CJK=1
    ZH_LOCALE=0
    if locale -a 2>/dev/null | grep -qiE '^zh_CN\.(utf8|UTF-8)$'; then ZH_LOCALE=1; fi

    # 系统级环境变量（可能来自 /etc/environment）
    SYS_ENV_GTK=""
    if [[ -r /etc/environment ]]; then
        SYS_ENV_GTK=$(awk -F= '/^[[:space:]]*(export[[:space:]]+)?GTK_IM_MODULE=/ {gsub(/"/,"",$2); print $2; exit}' /etc/environment 2>/dev/null || true)
    fi

    # 当前会话环境变量（在桌面终端里运行时最准）
    CUR_GTK="${GTK_IM_MODULE:-}"
    CUR_QT="${QT_IM_MODULE:-}"
    CUR_XMOD="${XMODIFIERS:-}"

    # 用户配置文件里的旧设置
    USER_ENV_FILES=""
    local f
    for f in "$TARGET_HOME/.xprofile" "$TARGET_HOME/.xinputrc" "$TARGET_HOME/.pam_environment" \
             "$TARGET_HOME/.profile" "$TARGET_HOME/.bashrc" \
             "$TARGET_HOME/.config/environment.d/fcitx5.conf"; do
        if [[ -f $f ]] && grep -qE '(GTK_IM_MODULE|QT_IM_MODULE|XMODIFIERS|fcitx|ibus)' "$f" 2>/dev/null; then
            USER_ENV_FILES+="$f"$'\n'
        fi
    done

    # Cinnamon / GNOME 输入源与快捷键
    CIN_SOURCES=""; CIN_SWITCH_KEY=""
    GNOME_SWITCH_KEY=""; GNOME_SWITCH_KEY_GNOME=""
    if command -v gsettings >/dev/null 2>&1; then
        CIN_SOURCES=$(gs_get org.cinnamon.desktop.input-sources sources)
        CIN_SWITCH_KEY=$(gs_get org.cinnamon.desktop.keybindings.wm switch-input-source)
        GNOME_SWITCH_KEY=$(gs_get org.gnome.desktop.wm.keybindings switch-input-source)
        GNOME_SWITCH_KEY_GNOME=$(gs_get org.gnome.desktop.wm.keybindings switch-input-source-backward)
        : "$GNOME_SWITCH_KEY_GNOME"
    fi

    # 键盘布局（Cinnamon 的 xkb 组与 fcitx5 抢占问题）
    XKBLAYOUT=""
    if [[ -r /etc/default/keyboard ]]; then
        XKBLAYOUT=$(awk -F= '/^XKBLAYOUT=/ {gsub(/"/,"",$2); print $2; exit}' /etc/default/keyboard 2>/dev/null || true)
    fi
    MULTI_LAYOUT=0
    [[ $XKBLAYOUT == *,* ]] && MULTI_LAYOUT=1
    if [[ -n $CIN_SOURCES ]] && [[ $CIN_SOURCES =~ ,.*'xkb' ]] || [[ ${CIN_SOURCES//[^,]/} == *,* ]]; then
        # 形如 [('xkb', 'us'), ('xkb', 'ru')] -> 多个
        local n
        n=$(grep -o "'xkb'" <<<"$CIN_SOURCES" | wc -l)
        ((n > 1)) && MULTI_LAYOUT=1
    fi

    # fcitx5 用户配置是否存在
    FCITX5_USER_CONF="$TARGET_HOME/.config/fcitx5"
    FCITX5_PROFILE="$FCITX5_USER_CONF/profile"
    : "$FCITX5_PROFILE"

    # fcitx5 拼音是否真正可用（libime 数据）
    PINYIN_DATA=0
    [[ -d /usr/share/libime ]] && PINYIN_DATA=1

    # Flatpak
    FLATPAK_INSTALLED=0; command -v flatpak >/dev/null 2>&1 && FLATPAK_INSTALLED=1
    FLATPAK_APPS=0
    if ((FLATPAK_INSTALLED)); then
        FLATPAK_APPS=$(run_as_target_capture flatpak list --app --columns=application 2>/dev/null | grep -c . || true)
        [[ $FLATPAK_APPS =~ ^[0-9]+$ ]] || FLATPAK_APPS=0
    fi

    # 磁盘空间（根分区剩余 MB）
    ROOT_FREE_MB=$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}') || ROOT_FREE_MB=0
    [[ $ROOT_FREE_MB =~ ^[0-9]+$ ]] || ROOT_FREE_MB=0
}

# =============================================================================
#  四、体检报告
# =============================================================================
STATUS_PROBLEMS=0
status_line() { # $1=级别(ok/warn/bad) $2=文本
    case $1 in
        ok)   printf '  %s✔%s %s\n' "$C_GREEN" "$C_RESET" "$2" ;;
        warn) printf '  %s!%s %s\n' "$C_YELLOW" "$C_RESET" "$2"; STATUS_PROBLEMS=$((STATUS_PROBLEMS + 1)) ;;
        bad)  printf '  %s✘%s %s\n' "$C_RED" "$C_RESET" "$2"; STATUS_PROBLEMS=$((STATUS_PROBLEMS + 1)) ;;
        *)    printf '    %s\n' "$2" ;;
    esac
}

print_status() {
    STATUS_PROBLEMS=0
    hr
    say "${C_BOLD}系统体检报告${C_RESET}（${OS_NAME} ${OS_VERSION} / ${TARGET_USER}）"
    hr
    say "【输入法框架】"
    if ((FCITX5_INSTALLED)); then
        if ((FCITX5_RUNNING)); then
            status_line ok "fcitx5 已安装，并且正在运行"
        else
            status_line warn "fcitx5 已安装，但当前没有运行（登录后会自动启动；如果一直没启动，运行 --repair）"
        fi
    else
        if ((FCITX5_RUNNING)); then
            status_line warn "有 fcitx5 进程，但 fcitx5 软件包似乎没装全"
        else
            status_line bad "还没安装 fcitx5"
        fi
    fi
    ((PINYIN_INSTALLED)) && status_line ok "已安装中文输入引擎（拼音）" || status_line bad "没有中文输入引擎（装了框架也打不出中文）"
    ((PINYIN_DATA)) && status_line ok "libime 中文词库数据存在" || status_line bad "缺少 /usr/share/libime 中文词库"
    ((CONFIGTOOL_INSTALLED)) && status_line ok "已安装图形配置工具 fcitx5-config-qt" || status_line warn "没装图形配置工具（fcitx5-config-qt）"
    case "$IM_FRAMEWORK" in
        fcitx5|auto:fcitx5) status_line ok "系统输入法框架设置为 fcitx5" ;;
        auto)               status_line ok "系统输入法框架：自动（当前登录语言会自动选择）" ;;
        "")                 status_line warn "系统输入法框架未设置" ;;
        *)                  status_line warn "系统输入法框架当前是「${IM_FRAMEWORK}」，不是 fcitx5" ;;
    esac
    if ((IBUS_INSTALLED)); then
        if [[ $IM_FRAMEWORK == *ibus* ]] || ((IBUS_RUNNING)); then
            status_line warn "ibus 存在并且在使用/运行（可能和 fcitx5 抢输入法）"
        else
            status_line ok "ibus 存在但未启用（无影响，建议保留）"
        fi
    fi
    if ((FCITX4_INSTALLED)); then
        if ((IS_MINT)) && ver_ge "$OS_VERSION" "22"; then
            status_line bad "检测到旧版 fcitx4：Mint 22 及以后的「输入法」设置装的就是它，与 fcitx5 冲突，容易卡死"
        elif ((IS_ZORIN)); then
            status_line bad "检测到旧版 fcitx4：Zorin 的「语言支持」有时会装它，和 fcitx5 冲突，建议移除"
        else
            status_line warn "检测到旧版 fcitx4（建议换成 fcitx5）"
        fi
    fi
    ((SOGOU_INSTALLED)) && status_line warn "检测到搜狗输入法（依赖 fcitx4，常导致无法启动 / 卡死，建议移除）"

    say ""
    say "【各程序能不能输入中文】"
    if [[ -n $GTK_MODULES_FOUND ]]; then
        status_line ok "GTK 程序（Firefox、文本编辑器、设置等）：已装 GTK 模块 ${GTK_MODULES_FOUND}"
    else
        status_line bad "GTK 程序缺少输入法模块（装了 fcitx5 也会打不出中文）"
    fi
    if [[ -n $QT_MODULES_FOUND ]]; then
        status_line ok "Qt 程序（WPS、QQ 等）：已装 Qt 模块 ${QT_MODULES_FOUND}"
    else
        status_line warn "Qt 程序缺少输入法模块"
    fi
    ((XIM_MODULE)) && status_line ok "传统 X11 程序（XIM）：模块存在" || status_line warn "缺少 XIM 模块（极少数老程序需要）"

    say ""
    say "【环境变量】"
    if [[ -n $CUR_GTK || -n $CUR_XMOD ]]; then
        status_line info "当前终端里：GTK_IM_MODULE=$CUR_GTK QT_IM_MODULE=$CUR_QT XMODIFIERS=$CUR_XMOD"
        if [[ $CUR_GTK == fcitx* || $CUR_XMOD == *fcitx* ]]; then
            status_line ok "当前环境已指向 fcitx"
        else
            status_line warn "当前环境没有指向 fcitx（重新登录后才会生效）"
        fi
    else
        status_line info "（当前终端没有继承桌面环境变量，改到图形界面终端里看会更准）"
    fi
    if [[ -n $SYS_ENV_GTK ]]; then
        if [[ $SYS_ENV_GTK == fcitx* ]]; then
            status_line warn "/etc/environment 写死了 GTK_IM_MODULE=$SYS_ENV_GTK（不推荐，可能干扰其他桌面组件）"
        else
            status_line bad "/etc/environment 里 GTK_IM_MODULE=$SYS_ENV_GTK（会被 ibus 抢走，脚本会移走它）"
        fi
    else
        status_line ok "/etc/environment 没有冲突设置"
    fi
    if [[ -n $USER_ENV_FILES ]]; then
        status_line info "以下用户配置里含有输入法相关设置："
        while IFS= read -r f; do [[ -n $f ]] && printf '        %s\n' "$f"; done <<<"$USER_ENV_FILES"
    else
        status_line ok "用户目录里没有可疑的旧输入法配置"
    fi

    say ""
    say "【桌面整合】"
    if [[ $DESKTOP == cinnamon ]] || [[ $DESKTOP == gnome ]]; then
        if [[ -n $CIN_SOURCES || -n $GNOME_SWITCH_KEY ]]; then
            status_line info "输入源：${CIN_SOURCES:-（未读）}"
            status_line info "切换布局快捷键：Cinnamon=${CIN_SWITCH_KEY:-无} GNOME=${GNOME_SWITCH_KEY:-无}"
        fi
    fi
    if ((MULTI_LAYOUT)); then
        status_line warn "系统里配置了多个键盘布局（${XKBLAYOUT}）。Cinnamon 的多布局会与 fcitx5 抢 Super+空格，容易卡死"
    else
        status_line ok "系统键盘布局只有一种（不会和 fcitx5 抢快捷键）"
    fi
    if [[ $SESSION_TYPE == wayland ]]; then
        status_line info "Wayland 会话：脚本会自动改用 Wayland 输入法协议（GTK/Qt 模块变量留空）"
    fi
    ((FLATPAK_INSTALLED)) && {
        if ((FLATPAK_APPS > 0)); then
            status_line info "检测到 $FLATPAK_APPS 个 Flatpak 程序（沙盒里默认用不了输入法，脚本会一并配置）"
        fi
    }

    say ""
    say "【中文基础环境】"
    ((FONT_CJK)) && status_line ok "已安装中文字体" || status_line warn "缺少中文字体（会出现方块字）"
    ((ZH_LOCALE)) && status_line ok "已生成 zh_CN.UTF-8 语言环境" || status_line info "还没有 zh_CN.UTF-8 语言环境（不影响打中文，只影响界面中文）"
    if ((ROOT_FREE_MB < 700)); then
        status_line warn "根分区剩余 ${ROOT_FREE_MB}MB，安装输入法大约需要 300MB，请先清理磁盘"
    else
        status_line ok "磁盘空间充足（剩余 ${ROOT_FREE_MB}MB）"
    fi
    hr
    if ((STATUS_PROBLEMS == 0)); then
        say "${C_GREEN}结论：一切正常，中文输入法应该可以正常使用。${C_RESET}"
    else
        say "${C_YELLOW}结论：发现 ${STATUS_PROBLEMS} 个需要注意的地方。${C_RESET}"
        say "直接运行 ${C_BOLD}bash $0${C_RESET}（自动安装）或 ${C_BOLD}bash $0 --repair${C_RESET}（自动修复）即可。"
    fi
    hr
    return 0
}

# =============================================================================
#  五、备份 / 恢复机制
# =============================================================================
ensure_state_dir() {
    if ((DRY_RUN)); then return 0; fi
    if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
        install -d -m 755 -o "$TARGET_USER" -g "$TARGET_GROUP" "$STATE_DIR" "$BACKUP_DIR"
    else
        mkdir -p "$STATE_DIR" "$BACKUP_DIR"
    fi
    printf '备份时间：%s\n系统：%s %s\n用户：%s\n' "$(date -Is)" "$OS_NAME" "$OS_VERSION" "$TARGET_USER" \
        >"$STATE_DIR/installed-info" || true
    # 只保留最近 3 份备份，避免一直变大
    local d
    # shellcheck disable=SC2012
    ls -1dt "$STATE_DIR"/backup-* 2>/dev/null | tail -n +4 | while IFS= read -r d; do
        [[ "$d" == "$BACKUP_DIR" ]] && continue
        rm -rf "$d"
    done
}

# 备份文件到 BACKUP_DIR（保留相对路径），并登记到清单
backup_file() {
    local src="$1"
    [[ -e $src ]] || return 0
    ((DRY_RUN)) && { print_dry "备份 $src"; return 0; }
    local rel="${src#/}"
    local dst="$BACKUP_DIR/$rel"
    mkdir -p "$(dirname "$dst")"
    # 目录则先清空再复制，保证“备份 = 当前版本”
    [[ -d $dst ]] && rm -rf "$dst"
    cp -a "$src" "$dst"
    if ! grep -qxF "$src" "$STATE_DIR/backup-manifest.txt" 2>/dev/null; then
        printf '%s\n' "$src" >>"$STATE_DIR/backup-manifest.txt"
    fi
    log_line "已备份 $src -> $dst"
}

# 记录“脚本新建的文件”，卸载时删除
# NOTE: 只用于脚本新建的文件；对已存在的文件请勿调用
register_new_file() {
    local f="$1"
    ((DRY_RUN)) && return 0
    if ! grep -qxF "$f" "$STATE_DIR/new-files.txt" 2>/dev/null; then
        printf '%s\n' "$f" >>"$STATE_DIR/new-files.txt"
    fi
}

# 用脚本生成的段落替换文件中标记区域
# 用法: write_marked_block <文件> <内容文件>
write_marked_block() {
    local target="$1" block="$2"
    local tmp
    tmp=$(mktemp)
    if [[ -f $target ]] && grep -qF "$MARKER_BEGIN" "$target"; then
        awk -v b="$MARKER_BEGIN" -v e="$MARKER_END" '
            $0==b {print; skipping=1; while ((getline line < blockfile) > 0) print line; close(blockfile); next}
            skipping && $0==e {skipping=0; print; next}
            skipping {next}
            {print}
        ' blockfile="$block" "$target" >"$tmp"
    else
        if [[ -f $target ]]; then
            cat "$target" >"$tmp"
            echo "" >>"$tmp"
        fi
        {
            echo "$MARKER_BEGIN"
            cat "$block"
            echo "$MARKER_END"
        } >>"$tmp"
    fi
    if ((DRY_RUN)); then
        print_dry "更新 $target"
        rm -f "$tmp"
        return 0
    fi
    # 保持所有者
    if [[ $(id -u) -eq 0 ]]; then
        install -m 0644 -o "$TARGET_USER" -g "$TARGET_GROUP" "$tmp" "$target"
    else
        cat "$tmp" >"$target"
    fi
    rm -f "$tmp"
}

# 删除标记区域
remove_marked_block() {
    local target="$1"
    [[ -f $target ]] || return 0
    grep -qF "$MARKER_BEGIN" "$target" || return 0
    if ((DRY_RUN)); then print_dry "清理 $target"; return 0; fi
    local tmp
    tmp=$(mktemp)
    awk -v b="$MARKER_BEGIN" -v e="$MARKER_END" '
        $0==b {skipping=1; next}
        skipping && $0==e {skipping=0; next}
        skipping {next}
        {print}
    ' "$target" >"$tmp"
    if [[ $(id -u) -eq 0 ]]; then
        install -m 0644 -o "$TARGET_USER" -g "$TARGET_GROUP" "$tmp" "$target"
    else
        cat "$tmp" >"$target"
    fi
    rm -f "$tmp"
}

# =============================================================================
#  六、APT 相关：锁、联网、安装
# =============================================================================
wait_apt_lock() {
    ((DRY_RUN)) && return 0
    local waited=0 owners
    while fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock \
        /var/cache/apt/archives/lock >/dev/null 2>&1; do
        if ((waited == 0)); then
            warn "软件包管理器被占用（可能是「更新管理器 / 软件管理器 / 正在装更新」正在运行）。"
            note "正在等待它结束，最多等 ${APT_LOCK_TIMEOUT} 秒……"
        fi
        sleep 3
        waited=$((waited + 3))
        if ((waited >= APT_LOCK_TIMEOUT)); then
            owners=$(ps -eo pid,comm,args | grep -E 'apt|dpkg|synaptic|mintupdate|update-manager|packagekit' | grep -v grep | head -n8 || true)
            err "等了 $((APT_LOCK_TIMEOUT)) 秒，apt/dpkg 锁仍然被占用。占用者："
            say "$owners"
            die "请关掉「更新管理器 / 软件管理器」后重新运行。也可以手动执行：sudo rm -f /var/lib/dpkg/lock-frontend"
        fi
    done
}

apt_lists_fresh() {
    local stamp=/var/lib/apt/periodic/update-success-stamp
    [[ -f $stamp ]] || return 1
    local age=$(( $(date +%s) - $(stat -c %Y "$stamp" 2>/dev/null || echo 0) ))
    ((age < 3 * 86400))
}

# 联网自检 + 必要时把软件源换成国内镜像（用户在中国）
NET_OK=0
MIRROR_CHANGED=0
check_network() {
    NET_OK=0
    if ((DRY_RUN)); then NET_OK=1; return 0; fi
    local url
    for url in "http://archive.ubuntu.com/ubuntu/" "http://deb.debian.org/debian/" "https://mirrors.tuna.tsinghua.edu.cn/"; do
        if timeout 8 curl -fsI "$url" >/dev/null 2>&1; then NET_OK=1; break; fi
        if timeout 8 wget -q --spider --timeout=6 "$url" >/dev/null 2>&1; then NET_OK=1; break; fi
    done
    if ((NET_OK)); then
        ok "网络连接正常"
    else
        warn "检测不到外网（或速度极慢）。"
        note "如果你在中国大陆，Ubuntu 官方源经常连不上，这是「装不上一半」的头号原因。"
    fi
    log_line "网络检测结果 NET_OK=$NET_OK"
}

# 依次返回：主仓库地址|安全更新仓库地址
ubuntu_mirror_urls() {
    printf '%s\n' \
        "http://archive.ubuntu.com/ubuntu/|http://security.ubuntu.com/ubuntu/" \
        "https://mirrors.tuna.tsinghua.edu.cn/ubuntu/|https://mirrors.tuna.tsinghua.edu.cn/ubuntu/" \
        "https://mirrors.ustc.edu.cn/ubuntu/|https://mirrors.ustc.edu.cn/ubuntu/" \
        "https://mirrors.aliyun.com/ubuntu/|https://mirrors.aliyun.com/ubuntu/" \
        "https://mirrors.huaweicloud.com/ubuntu/|https://mirrors.huaweicloud.com/ubuntu/"
}

mirror_responds() {
    ((DRY_RUN)) && return 0
    timeout 8 curl -fsI "$1/dists/$2/Release" >/dev/null 2>&1 && return 0
    timeout 8 wget -q --spider --timeout=6 "$1/dists/$2/Release" >/dev/null 2>&1
}

# 从软件源文件里猜出当前发行版代号（jammy / noble / ...）
detect_series() {
    local f series=""
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list \
             /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -r $f ]] || continue
        series=$(grep -ohE '\b(jammy|noble|focal|mantic|lunar|oracular|plucky|questing|bookworm|bullseye|trixie)\b' "$f" 2>/dev/null | head -n1 || true)
        [[ -n $series ]] && { printf '%s' "$series"; return 0; }
    done
    # 最后用 lsb_release
    if command -v lsb_release >/dev/null 2>&1; then
        series=$(lsb_release -sc 2>/dev/null || true)
        [[ -n $series ]] && printf '%s' "$series"
    fi
}

# 找出当前主仓库地址
current_main_repo() {
    local f
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list \
             /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -r $f ]] || continue
        # 只看 Ubuntu 官方源（它决定要不要换镜像）
        grep -oE 'https?://([a-zA-Z0-9.-]+\.)?(archive|security)\.ubuntu\.com/ubuntu/?' "$f" 2>/dev/null |
            head -n1 && return 0
    done
}

# 把 Ubuntu 官方源替换成国内镜像（失败则追加镜像源，不动原有结构）
switch_mirror_to() {
    local cand="$1" cand_sec="$2" f changed_any=0
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list \
             /etc/apt/sources.list.d/*.list; do
        [[ -f $f ]] || continue
        backup_file "$f" || true
        local tmp
        tmp=$(mktemp)
        sed -E \
            -e "s#https?://([a-zA-Z0-9.-]+\.)?archive\.ubuntu\.com/ubuntu/?#${cand}#g" \
            -e "s#https?://([a-zA-Z0-9.-]+\.)?security\.ubuntu\.com/ubuntu/?#${cand_sec}#g" \
            -e "s#https?://([a-zA-Z0-9.-]+\.)?ubuntu\.com/ubuntu/?#${cand}#g" \
            "$f" >"$tmp" || { rm -f "$tmp"; continue; }
        if cmp -s "$f" "$tmp" 2>/dev/null; then
            # 这个文件里没有 Ubuntu 官方源（例如 linuxmint / zorin 的自家源），跳过不动
            if ! grep -qE '(archive|security)\.ubuntu\.com|ubuntu\.com/ubuntu' "$f" 2>/dev/null; then
                rm -f "$tmp"
                continue
            fi
            # 文件里没有官方源写法：追加一段镜像源（同版本重复源允许，不会有副作用）
            {
                echo ""
                echo "# $MARKER_BEGIN（国内镜像加速）"
                echo "deb ${cand} ${APT_SERIES} main restricted universe multiverse"
                echo "deb ${cand} ${APT_SERIES}-updates main restricted universe multiverse"
                echo "deb ${cand} ${APT_SERIES}-backports main restricted universe multiverse"
                echo "deb ${cand_sec} ${APT_SERIES}-security main restricted universe multiverse"
                echo "# $MARKER_END"
            } >>"$tmp"
        fi
        run_root cp "$tmp" "$f"
        rm -f "$tmp"
        MIRROR_CHANGED=1
        changed_any=1
    done
    ((changed_any)) || note "没有找到可替换的 Ubuntu 官方源，保持原样。"
}

maybe_switch_mirror() {
    ((DRY_RUN)) && return 0
    local cand="" cand_sec="" old_main=""
    old_main=$(current_main_repo || true)
    APT_SERIES=$(detect_series || true)
    if [[ -z $APT_SERIES ]]; then
        note "无法判断发行版代号，跳过镜像切换。"
        return 0
    fi
    # 只对「用 Ubuntu 官方源」的系统做镜像替换（Mint 的软件源结构不同，跳过）
    if ((!IS_UBUNTU && !IS_ZORIN && !IS_POP)) && [[ $OS_BASE != *ubuntu* ]]; then
        return 0
    fi

    while IFS='|' read -r cand cand_sec; do
        [[ -z $cand ]] && continue
        mirror_responds "$cand" "$APT_SERIES" || continue
        if [[ $cand == "http://archive.ubuntu.com/ubuntu/" ]] && ((NET_OK == 0)); then
            continue
        fi
        if [[ $cand == "$old_main" ]]; then
            log_line "当前软件源就是可用源：$cand"
            note "当前软件源（$cand）可以正常访问，无需切换。"
            return 0
        fi
        break
    done < <(ubuntu_mirror_urls)

    if [[ -z $cand || $cand == "$old_main" ]]; then
        note "没有找到更快的可用镜像，保持原软件源。"
        return 0
    fi

    warn "官方软件源太慢或连不上，准备换成可用镜像：$cand"
    note "（原文件会自动备份，运行 --uninstall 可以恢复）"
    if ! ui_yesno "换用镜像加速吗？" y; then
        note "好的，继续使用原软件源（可能会很慢或失败）。"
        return 0
    fi

    switch_mirror_to "$cand" "$cand_sec"
    if ((MIRROR_CHANGED)); then
        ok "已切换镜像，正在刷新软件列表……"
        if ! run_root apt-get update -o Acquire::Retries=3; then
            warn "新镜像刷新失败，自动恢复原来的软件源。"
            restore_sources_from_backup
            MIRROR_CHANGED=0
        fi
    fi
}

restore_sources_from_backup() {
    local f
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list \
             /etc/apt/sources.list.d/*.list; do
        [[ -f $BACKUP_DIR/${f#/} ]] || continue
        run_root cp "$BACKUP_DIR/${f#/}" "$f" || true
    done
    run_root apt-get update -o Acquire::Retries=3 || true
}

apt_update() {
    ((DRY_RUN)) && { print_dry "apt-get update"; return 0; }
    if apt_lists_fresh && [[ -z $MIRROR_CHANGED ]]; then
        note "软件列表是最近 3 天内的，跳过 apt update 以节省时间。"
        return 0
    fi
    wait_apt_lock
    info "正在刷新软件列表（第一步比较慢，请耐心等待）……"
    local out rc
    out=$(mktemp)
    if run_root apt-get update -o Acquire::Retries=3 >"$out" 2>&1; then
        rm -f "$out"
        ok "软件列表已刷新"
        return 0
    fi
    rc=$?
    local errs
    errs=$(grep -iE '^(E:|W:)' "$out" | head -n5 || true)
    log_line "apt update 失败，rc=$rc，输出：$errs"
    rm -f "$out"
    warn "刷新软件列表失败："
    say "   $errs"
    # 常见：源太慢、404、GPG
    if grep -qi 'Could not resolve\|Could not connect\|Connection failed\|Temporary failure' <<<"$errs"; then
        note "原因是网络连不上软件源。"
        ((MIRROR_CHANGED)) || maybe_switch_mirror
    elif grep -qi '404\|Not Found\|Release file' <<<"$errs"; then
        note "软件源里找不到当前系统版本（代号不匹配）。脚本会尝试换成正确的镜像。"
        ((MIRROR_CHANGED)) || maybe_switch_mirror
    elif grep -qi 'NO_PUBKEY\|GPG\|signature' <<<"$errs"; then
        note "这是 GPG 签名问题，不影响安装输入法，先继续。"
        return 0
    fi
    if ui_yesno "再更新一次试试？" y; then
        wait_apt_lock
        if run_root apt-get update -o Acquire::Retries=3; then ok "软件列表已刷新"; return 0; fi
    fi
    if ((FCITX5_INSTALLED)); then
        warn "刷新失败，但 fcitx5 已经装好了，继续修复配置。"
        return 0
    fi
    die "无法刷新软件列表。请检查网络后重试，或先运行一次「软件更新」。"
}

# apt 安装一组包（自动处理缺失/依赖/lock）
# 返回 0 表示“至少核心包成功”
apt_install() {
    local -a pkgs=("$@")
    ((${#pkgs[@]})) || return 0
    wait_apt_lock
    local log
    log=$(mktemp)
    if run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        -o Acquire::Retries=3 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        "${pkgs[@]}" >"$log" 2>&1; then
        rm -f "$log"
        return 0
    fi
    # 失败：尝试逐个安装，收集真正装不上的包
    warn "批量安装没有完全成功，改成逐个安装（自动跳过装不上的组件）……"
    local p failed=()
    for p in "${pkgs[@]}"; do
        if run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            -o Acquire::Retries=3 "$p" >>"$log" 2>&1; then
            continue
        fi
        failed+=("$p")
    done
    if ((${#failed[@]})); then
        warn "以下组件安装失败（不影响主功能，已跳过）：${failed[*]}"
        log_line "安装失败的包：${failed[*]}"
    fi
    # 修复可能损坏的依赖
    if grep -qi 'unmet dependencies\|broken packages\|held broken' "$log"; then
        note "正在自动修复依赖……"
        run_root env DEBIAN_FRONTEND=noninteractive apt-get -f install -y >>"$log" 2>&1 || true
        run_root dpkg --configure -a >>"$log" 2>&1 || true
    fi
    rm -f "$log"
    return 0
}

# 只要核心 fcitx5 装上就算成功
ensure_core_packages() {
    local -a want=()
    pkg_installed fcitx5 || want+=(fcitx5)
    pkg_installed fcitx5-chinese-addons || want+=(fcitx5-chinese-addons)
    pkg_installed fcitx5-modules || want+=(fcitx5-modules)
    pkg_installed fcitx5-config-qt || pkg_installed fcitx5-configtool || want+=(fcitx5-config-qt)
    if ((${#want[@]})); then
        info "正在安装核心组件：${want[*]}"
        apt_install "${want[@]}"
    else
        note "核心组件已经装好。"
    fi
    # 检查核心是否真的装上了
    if ! pkg_installed fcitx5; then
        # 有的系统包名只有 fcitx5，仍然失败则彻底报错并给出指引
        err "核心组件 fcitx5 安装失败。"
        note "手动试试：sudo apt install fcitx5 fcitx5-chinese-addons"
        note "如果提示「无法定位软件包」，说明软件源是旧的/残缺的，运行：sudo apt update"
        die "安装失败"
    fi
    if ! pkgs_installed_any fcitx5-chinese-addons fcitx5-pinyin; then
        die "中文拼音引擎安装失败（没有它就只能打英文）。请手动运行：sudo apt install fcitx5-chinese-addons"
    fi
    ok "核心组件安装完成"
}

# =============================================================================
#  七、清理冲突：旧 fcitx4 / 搜狗 / ibus / 旧配置
# =============================================================================
remove_fcitx4() {
    ((FCITX4_INSTALLED)) || { note "没有旧版 fcitx4。"; return 0; }
    local -a rm_pkgs=()
    local p
    for p in fcitx fcitx-bin fcitx-data fcitx-modules fcitx-module-dbus fcitx-module-kimpanel \
             fcitx-frontend-all fcitx-frontend-gtk2 fcitx-frontend-gtk3 fcitx-frontend-qt5 \
             fcitx-config-common fcitx-config-gtk fcitx-config-gtk3 fcitx-tools fcitx-ui-classic \
             fcitx-ui-qimpanel fcitx-pinyin fcitx-sunpinyin fcitx-googlepinyin fcitx-table fcitx-table-wbpy \
             fcitx-libs; do
        pkg_installed "$p" && rm_pkgs+=("$p")
    done
    if ((${#rm_pkgs[@]})); then
        info "移除旧版 fcitx4 组件：${rm_pkgs[*]}"
        if ! run_root env DEBIAN_FRONTEND=noninteractive apt-get remove -y "${rm_pkgs[@]}"; then
            warn "移除旧版 fcitx4 时出现问题，尝试 purge……"
            run_root env DEBIAN_FRONTEND=noninteractive apt-get purge -y "${rm_pkgs[@]}" || true
        fi
    fi
    # 让 fcitx4 不再自动启动
    local autostart
    for autostart in "$TARGET_HOME/.config/autostart/fcitx-autostart.desktop" \
                      /etc/xdg/autostart/fcitx-autostart.desktop; do
        [[ -e $autostart ]] || continue
        backup_file "$autostart"
        run_root rm -f "$autostart" 2>/dev/null || rm -f "$autostart" || true
    done
    # im-config 指向 fcitx4 的残留
    if [[ $IM_FRAMEWORK == fcitx ]]; then
        note "im-config 仍指向 fcitx4，稍后会改为 fcitx5。"
    fi
    FCITX4_INSTALLED=0
    ok "旧版 fcitx4 已清理（它的存在会让输入法卡死、快捷键失灵）"
}

remove_sogou() {
    ((SOGOU_INSTALLED)) || return 0
    local -a rm_pkgs=()
    local p
    for p in sogoupinyin sogouimebs fcitx-sogoupinyin sogou-qimpanel; do
        pkg_installed "$p" && rm_pkgs+=("$p")
    done
    if ((${#rm_pkgs[@]})); then
        warn "检测到搜狗输入法：它是 fcitx4 时代的产物，在 Mint / Zorin 上都会导致「装了打不出字 / 卡死」。"
        if ui_yesno "卸载搜狗输入法吗？（推荐卸载，之后用 fcitx5 内置拼音，更稳）" y; then
            backup_file "$TARGET_HOME/.config/SogouPY" 2>/dev/null || true
            run_root env DEBIAN_FRONTEND=noninteractive apt-get purge -y "${rm_pkgs[@]}" || true
            ok "搜狗输入法已卸载"
        else
            warn "保留搜狗：它依赖 fcitx4，可能与 fcitx5 冲突。若出问题请运行 --repair 并选择卸载。"
        fi
    fi
    # 清理搜狗的配置残留（会让新输入法也异常）
    local d
    for d in "$TARGET_HOME/.config/SogouPY" "$TARGET_HOME/.config/SogouPY.users" "$TARGET_HOME/.config/sogou-qimpanel" "$TARGET_HOME/.sogouinput"; do
        [[ -d $d ]] || continue
        if ui_yesno "清理搜狗残留配置 $(basename "$d") 吗？" y; then
            backup_file "$d"
            run_root rm -rf "$d" 2>/dev/null || rm -rf "$d" || true
        fi
    done
    SOGOU_INSTALLED=0
}

# ibus：只“停用”，不卸载（桌面很多组件依赖它）
disable_ibus() {
    ((IBUS_INSTALLED)) || { note "没有安装 ibus。"; return 0; }
    if [[ $IM_FRAMEWORK == *ibus* ]] || ((IBUS_RUNNING)); then
        # 让 ibus 不再自动启动（fcitx5 生效后 ibus 不需要跑）
        local autostart="$TARGET_HOME/.config/autostart/ibus-autostart.desktop"
        if [[ ! -f $autostart ]]; then
            if ((DRY_RUN)); then
                print_dry "禁用用户 ibus 自启动"
            else
                mkdir -p "$(dirname "$autostart")"
                cat >"$autostart" <<'EOF'
[Desktop Entry]
Type=Application
Name=IBus (disabled)
Comment=LinuxChines: fcitx5 接管输入法，禁用 ibus 自启动
Exec=/bin/true
NoDisplay=true
X-GNOME-Autostart-enabled=false
Hidden=true
EOF
                register_new_file "$autostart"
                if ((EUID_IS_ROOT)) && [[ $TARGET_UID != 0 ]]; then
                    chown "$TARGET_USER:$TARGET_GROUP" "$autostart" || true
                fi
            fi
        fi
        ok "ibus 已停用自启动（没卸载，避免影响桌面其他组件）"
    else
        note "ibus 已安装但未启用，无需处理。"
    fi
}

wipe_bad_fcitx_user_config() {
    # 只有损坏/版本不匹配时才清
    local conf="$TARGET_HOME/.config/fcitx5"
    [[ -d $conf ]] || return 0
    local bad=0
    # 1) profile 引用了不存在的输入法（例如之前配的搜狗）
    if [[ -f $conf/profile ]]; then
        if grep -qE 'sogou|cloudpinyin' "$conf/profile" 2>/dev/null; then
            local im
            im=$(grep -E '^[0-9]+=sogou' "$conf/profile" 2>/dev/null | head -n1 || true)
            [[ -n $im ]] && bad=1
        fi
    fi
    # 2) 配置目录属主不对（曾被 sudo 运行过 fcitx5）
    if [[ -n $(find "$conf" ! -user "$TARGET_USER" -print -quit 2>/dev/null) ]]; then
        bad=2
    fi
    # 3) 存在但 fcitx5 根本没用过（只有个空目录 + 没有 profile 也没有 conf）
    if ((bad == 2)); then
        warn "检测到 fcitx5 配置目录属主错误（以前用 sudo 运行过 fcitx5 导致的），正在修正……"
        run_root chown -R "$TARGET_USER:$TARGET_GROUP" "$conf" || true
        bad=0
    fi
    if ((bad == 1)); then
        warn "检测到旧的搜狗输入法配置残留在 fcitx5 里（会导致输入法启动失败）"
        if ui_yesno "重置 fcitx5 配置吗？（会备份到 $BACKUP_DIR）" y; then
            backup_file "$conf"
            run_root rm -rf "$conf" || rm -rf "$conf" || true
            ok "fcitx5 配置已重置（重新生成）"
        fi
    fi
}

clean_legacy_env_files() {
    # 清理会让 fcitx5 失效的“老教程”配置
    local f
    # .pam_environment（Ubuntu 23+ 已废弃，写错会导致登录循环）
    f="$TARGET_HOME/.pam_environment"
    if [[ -f $f ]] && grep -qE 'IM_MODULE|XMODIFIERS' "$f" 2>/dev/null; then
        warn "发现 $f（旧教程写法，Ubuntu 23 以后已失效，甚至会导致问题）"
        if ui_yesno "备份并移除它的输入法设置吗？" y; then
            backup_file "$f"
            run_root rm -f "$f" || rm -f "$f" || true
        fi
    fi
    # .xinputrc 里写死 ibus/fcitx4
    f="$TARGET_HOME/.xinputrc"
    if [[ -f $f ]] && grep -qE 'run_im (ibus|fcitx)$' "$f" 2>/dev/null; then
        backup_file "$f"
        run_root rm -f "$f" || rm -f "$f" || true
        ok "已移除旧的 $f（稍后用 im-config 重新设置）"
    fi
    # /etc/environment 里写死的 ibus 变量
    if [[ -n $SYS_ENV_GTK && $SYS_ENV_GTK != fcitx* ]]; then
        warn "/etc/environment 里 GTK_IM_MODULE=$SYS_ENV_GTK 会强制 ibus，正在移除该行……"
        backup_file /etc/environment
        if ((DRY_RUN)); then
            print_dry "从 /etc/environment 移除 GTK/QT_IM_MODULE、XMODIFIERS"
        else
            local tmp
            tmp=$(mktemp)
            grep -vE '^[[:space:]]*(export[[:space:]]+)?(GTK_IM_MODULE|QT_IM_MODULE|XMODIFIERS|CLUTTER_IM_MODULE|SDL_IM_MODULE|IMSETTINGS_MODULE)=' \
                /etc/environment >"$tmp" || true
            run_root cp "$tmp" /etc/environment
            rm -f "$tmp"
        fi
        ok "已清理 /etc/environment"
    fi
    # 用户 .profile / .bashrc 里写死的 ibus 变量（只警告，不自动改用户文件）
    for f in "$TARGET_HOME/.profile" "$TARGET_HOME/.bashrc"; do
        [[ -f $f ]] || continue
        if grep -qE 'GTK_IM_MODULE=["'\'']?ibus|XMODIFIERS=.*ibus' "$f" 2>/dev/null; then
            warn "$f 里写死了 ibus 的环境变量（可能来自旧教程）"
            if ui_yesno "在 $f 里把这些行注释掉吗？" y; then
                backup_file "$f"
                if ((DRY_RUN)); then
                    print_dry "注释 $f 中的 ibus 环境变量"
                else
                    sed -i -E 's/^([[:space:]]*(export[[:space:]]+)?(GTK_IM_MODULE|QT_IM_MODULE|XMODIFIERS)=.*ibus.*)$/# [LinuxChines 已注释] \1/' "$f"
                fi
                ok "已注释 $f 里的 ibus 环境变量"
            fi
        fi
    done
}

# =============================================================================
#  八、环境变量与会话整合（X11 / Wayland 分开处理）
# =============================================================================
# fcitx5 的 GTK/Qt 模块名就是 "fcitx"（fcitx5-gtk 同时注册了 fcitx 与 fcitx5，用 fcitx 更兼容）
write_user_env_file() {
    local f="$TARGET_HOME/.config/environment.d/fcitx5.conf"
    local block
    block=$(mktemp)
    if [[ $SESSION_TYPE == wayland ]]; then
        cat >"$block" <<'EOF'
# Wayland 下 fcitx5 通过 Wayland 输入法协议工作，GTK/Qt 模块必须留空，
# 否则双重输入会导致候选框乱跳、卡死。
GTK_IM_MODULE=
QT_IM_MODULE=
XMODIFIERS=@im=fcitx5
EOF
    else
        cat >"$block" <<'EOF'
GTK_IM_MODULE=fcitx
QT_IM_MODULE=fcitx
XMODIFIERS=@im=fcitx
EOF
    fi

    if ((DRY_RUN)); then
        print_dry "写入 $f"
        rm -f "$block"
        return 0
    fi
    mkdir -p "$(dirname "$f")"
    if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
    # 该文件不该有我们之外的旧内容，直接覆盖但加标记
    {
        echo "$MARKER"
        cat "$block"
    } >"$f"
    chown "$TARGET_USER:$TARGET_GROUP" "$f" 2>/dev/null || true
    chmod 0644 "$f"
    rm -f "$block"
    ok "已写入会话环境变量：$f"
}

write_xprofile_block() {
    # 仅 X11：.xprofile 由显示管理器在登录时 source，是 Mint 上最可靠的注入点
    [[ $SESSION_TYPE == wayland ]] && return 0
    local f="$TARGET_HOME/.xprofile"
    local block
    block=$(mktemp)
    cat >"$block" <<'EOF'
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx
# fcitx5 尚未启动时先拉起来（已启动会自动忽略）
if command -v fcitx5 >/dev/null 2>&1; then
    fcitx5 -d --replace >/dev/null 2>&1 || true
fi
EOF
    if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
    write_marked_block "$f" "$block"
    rm -f "$block"
    ok "已配置 $f（登录时自动生效）"
}

# 读取 im-config 当前选择的框架（兼容旧版 -m 与新版 -r 报告）
im_config_selected() {
    local out=""
    command -v im-config >/dev/null 2>&1 || return 0
    out=$(im-config -r 2>/dev/null | awk -F: '/IM framework \(set\)/ {gsub(/^[ \t]+/,"",$2); print $2; exit}') || out=""
    if [[ -z $out || $out == auto || $out == missing ]]; then
        out=$(im-config -m 2>/dev/null | awk 'NR==1 {print $2}') || out=""
    fi
    [[ $out == missing || $out == auto ]] && out=""
    printf '%s' "$out"
}

setup_im_config() {
    if ! command -v im-config >/dev/null 2>&1; then
        pkg_available im-config && apt_install im-config || true
    fi
    if command -v im-config >/dev/null 2>&1; then
        local current=""
        current=$(im_config_selected || true)
        if [[ -f $TARGET_HOME/.xinputrc ]] && grep -q 'run_im fcitx5' "$TARGET_HOME/.xinputrc" 2>/dev/null; then
            note "im-config 已经是 fcitx5，无需修改。"
            return 0
        fi
        [[ $current == fcitx5 ]] && note "im-config 自动选择已是 fcitx5，再显式写一次以免以后变化。"
        if ((DRY_RUN)); then
            print_dry "im-config -n fcitx5"
            return 0
        fi
        if run_as_target im-config -n fcitx5; then
            ok "已把系统输入法框架设为 fcitx5（im-config）"
        else
            warn "im-config 设置失败，尝试直接写 ~/.xinputrc"
            local f="$TARGET_HOME/.xinputrc"
            if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
            printf '# 由 LinuxChines 生成\nrun_im fcitx5\n' >"$f"
            chown "$TARGET_USER:$TARGET_GROUP" "$f" 2>/dev/null || true
        fi
    else
        warn "系统里没有 im-config，改用直接写 ~/.xinputrc"
        local f="$TARGET_HOME/.xinputrc"
        if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
        if ((DRY_RUN)); then print_dry "写 $f"; else
            printf '# 由 LinuxChines 生成\nrun_im fcitx5\n' >"$f"
            chown "$TARGET_USER:$TARGET_GROUP" "$f" 2>/dev/null || true
        fi
    fi
}

setup_first_run_helper() {
    # 首次登录时弹一个提示（说明怎么打字），只弹一次
    local f="$TARGET_HOME/.config/autostart/linuxchines-ime-welcome.desktop"
    local msg="$TARGET_HOME/.config/linuxchines-ime/welcome.txt"
    ((DRY_RUN)) && { print_dry "写 $f"; return 0; }
    mkdir -p "$(dirname "$f")" "$(dirname "$msg")"
    cat >"$msg" <<'EOF'
中文输入法已经装好了 🎉

· 切换中英文：Shift（Windows 习惯）或 Ctrl+空格
· 弹出输入法列表：Ctrl+空格
· 当前输入法：看屏幕右下角托盘里的「拼 / 英」小图标
· 打不出字：先注销重新登录一次；还不行就运行 install-zh-ime.sh --repair
EOF
    if [[ -f $f ]]; then
        : # 已存在（第二次运行），不重复创建
    else
        register_new_file "$f"
        cat >"$f" <<DESKTOP
[Desktop Entry]
Type=Application
Name=LinuxChines 中文输入法提示
Comment=首次登录提示
Exec=sh -c 'command -v notify-send >/dev/null 2>&1 && notify-send -i input-keyboard "中文输入法已就绪" "按 Shift 或 Ctrl+空格 切换中英文。打不出字请注销重新登录。"; rm -f "\$0"; exit 0' "$f"
Icon=input-keyboard
Terminal=false
NoDisplay=true
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Phase=Applications
DESKTOP
        chown "$TARGET_USER:$TARGET_GROUP" "$f" "$msg" 2>/dev/null || true
        chmod 0644 "$f" "$msg"
    fi
}

setup_autostart() {
    local f="$TARGET_HOME/.config/autostart/fcitx5.desktop"
    if ((DRY_RUN)); then print_dry "写 $f"; return 0; fi
    mkdir -p "$(dirname "$f")"
    if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
    cat >"$f" <<'EOF'
[Desktop Entry]
Type=Application
Name=Fcitx 5
GenericName=Input Method
Comment=Start Input Method
Exec=fcitx5 -d
Icon=fcitx5
Terminal=false
NoDisplay=true
X-GNOME-Autostart-Phase=Applications
X-GNOME-Autostart-Notify=false
X-KDE-autostart-after=panel
X-KDE-StartupNotify=false
EOF
    chown "$TARGET_USER:$TARGET_GROUP" "$f" 2>/dev/null || true
    chmod 0644 "$f"
    ok "已添加开机自动启动（fcitx5）"
}

# systemd 用户服务（可选，双保险：万一登录自启动没跑起来）
setup_systemd_user_service() {
    command -v systemctl >/dev/null 2>&1 || return 0
    local d="$TARGET_HOME/.config/systemd/user"
    local f="$d/fcitx5.service"
    if ((DRY_RUN)); then print_dry "写 $f 并 enable"; return 0; fi
    mkdir -p "$d"
    if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
    cat >"$f" <<'EOF'
[Unit]
Description=Fcitx5 input method
After=graphical-session.target
PartOf=graphical-session.target

[Service]
ExecStart=/usr/bin/fcitx5
ExecReload=/usr/bin/fcitx5-remote -r
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical-session.target
EOF
    chown -R "$TARGET_USER:$TARGET_GROUP" "$d" 2>/dev/null || true
    # 只在 systemd 用户实例可用时启用；启用失败不影响（有 autostart 兜底）
    if run_as_target systemctl --user daemon-reload >/dev/null 2>&1; then
        run_as_target systemctl --user enable fcitx5.service >/dev/null 2>&1 || true
        log_line "systemd 用户服务已启用"
    fi
}

# =============================================================================
#  九、桌面整合：Cinnamon / GNOME 快捷键、Xfce、多键盘布局
# =============================================================================
cinnamon_disable_layout_switch() {
    [[ $DESKTOP == cinnamon ]] || return 0
    # Cinnamon 监听 gnome 的键 schema；空数组 = 禁用该快捷键
    local schema="org.gnome.desktop.wm.keybindings" k cur
    for k in switch-input-source switch-input-source-backward; do
        cur=$(gs_get "$schema" "$k")
        [[ -z $cur ]] && continue
        [[ $cur == "@as []" || $cur == "[]" ]] && continue
        info "Cinnamon 的「切换键盘布局」快捷键 $k=$cur 会和 fcitx5 抢键，正在禁用……"
        if ((DRY_RUN)); then
            print_dry "gsettings set $schema $k @as []"
        else
            if gs_set_user "$schema" "$k" "@as []"; then
                ok "已禁用 $k（想恢复可以在「键盘 → 快捷键」里重新设置）"
            fi
        fi
    done
    # 如果只有一个布局，就把“每个窗口独立布局”关掉（避免焦点切换时输入法状态被重置）
    local per_window
    per_window=$(gs_get org.cinnamon.desktop.input-sources per-window)
    if [[ $per_window == "true" ]]; then
        note "关闭 Cinnamon 的「每个窗口使用独立键盘布局」（避免输入法状态错乱）"
        gs_set_user org.cinnamon.desktop.input-sources per-window false || true
    fi
}

cinnamon_keep_single_layout() {
    [[ $DESKTOP == cinnamon ]] || return 0
    ((MULTI_LAYOUT)) || return 0
    warn "你的 Cinnamon 里配置了多个键盘布局。"
    note "Cinnamon 会自己处理多布局切换，与 fcitx5 一起用时 Mint 22 上有已知卡死问题。"
    ((IS_ZORIN)) && note "（Zorin 用的是 GNOME 定制桌面，没有这个 Cinnamon 卡死问题，但仍建议只留一个布局。）"
    note "推荐做法：在 fcitx5 里添加需要的外语输入法（例如「键盘 - 德语」），Cinnamon 的「键盘」设置里只保留一个默认布局。"
    if ui_yesno "现在就帮你把 Cinnamon 的键盘布局精简为只保留第一个吗？" y; then
        local cur first
        cur=$(gs_get org.cinnamon.desktop.input-sources sources)
        first=$(sed -E "s/^\[\(//; s/\).*//" <<<"$cur" || true)
        if [[ -n $cur && $cur == \[* && -n $first ]]; then
            local newlack="[(${first})]"
            if ((DRY_RUN)); then
                print_dry "gsettings set org.cinnamon.desktop.input-sources sources \"$newlack\""
            else
                if gs_set_user org.cinnamon.desktop.input-sources sources "$newlack"; then
                    ok "已精简为单一布局，外语输入请用 fcitx5 里的输入法（Ctrl+空格 / Win+空格 切换）"
                fi
            fi
        fi
    fi
}

gnome_disable_layout_switch() {
    [[ $DESKTOP == gnome ]] || return 0
    local cur
    cur=$(gs_get org.gnome.desktop.wm.keybindings switch-input-source)
    [[ $cur == "@as []" || $cur == "[]" ]] && return 0
    note "GNOME 的「切换输入源」快捷键 $cur 会和 fcitx5 抢键，正在禁用……"
    gs_set_user org.gnome.desktop.wm.keybindings switch-input-source "@as []" || true
}

setup_xfce_integration() {
    [[ $DESKTOP == xfce ]] || return 0
    local schema="org.xfce.keyboard"
    # Xfce 的“键盘布局”也会抢 Super+空格
    local cur=""
    if command -v xfconf-query >/dev/null 2>&1; then
        cur=$(run_as_target_capture xfconf-query -c keyboard-layout -p /Default -s 2>/dev/null || true)
        note "（Xfce 键盘布局：${cur:-未知}，如果按 Win+空格 切出了别的布局，请在「键盘」设置里删掉多余布局）"
    fi
    # Xfce 的 ibus 面板
    if [[ -f "$TARGET_HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" ]] &&
       grep -q 'ibus' "$TARGET_HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null; then
        warn "Xfce 面板上有 ibus 插件（已用 fcitx5 时它不起作用，建议右键移除）"
    fi
    log_line "Xfce 整合完成 ${schema}"
}

# Mint 自带的「输入法」设置 (mintlocale) 只认 ibus/fcitx，不认 fcitx5；
# Zorin / Ubuntu 的「语言支持」也一样可能把框架改回 ibus。
warn_about_mint_input_method_app() {
    ((FCITX4_INSTALLED)) && return 0
    if ((IS_MINT)); then
        if command -v mintlocale-im >/dev/null 2>&1 || [[ -f /usr/lib/linuxmint/mintlocale/im.py ]]; then
            note "小提示：菜单里的「输入法」设置（mintlocale）只支持 ibus/fcitx4，不要用它来切换框架，"
            note "         本脚本已经用 im-config 设成 fcitx5 了。"
        fi
    elif command -v gnome-language-selector >/dev/null 2>&1 || [[ -f /usr/bin/gnome-language-selector ]]; then
        note "小提示：${DISTRO_LABEL} 的「语言支持」里如果弹窗要你换回 ibus，点「忽略 / 保持」即可，"
        note "         本脚本已经用 im-config 把框架设成 fcitx5 了。"
    fi
}

# Zorin / Ubuntu 上的「附加驱动」等图形工具提示（不影响输入法，只是提醒别装错）
hud_note_desktop_apps() {
    if ((IS_ZORIN)) && command -v zorin-additional-drivers >/dev/null 2>&1; then
        note "Zorin 的「附加驱动」和本脚本的显卡功能是同一件事，用其中一个即可（不要同时装）。"
    fi
    if ((IS_ZORIN)) && [[ -f /etc/apt/sources.list.d/zorin.list ]]; then
        log_line "Zorin 源：$(grep -m1 '^deb ' /etc/apt/sources.list.d/zorin.list 2>/dev/null || true)"
    fi
    return 0
}

# =============================================================================
#  十、fcitx5 用户配置：输入法列表 / Windows 风格 / Linux 风格
# =============================================================================
fcitx5_conf_dir() { printf '%s' "$TARGET_HOME/.config/fcitx5"; }

# 找到可用的中文输入法唯一名（pinyin / rime / wbpy ...）
detect_chinese_im_name() {
    local prefer=("$@")
    local dirs=(/usr/share/fcitx5/inputmethod "$TARGET_HOME/.local/share/fcitx5/inputmethod")
    local d f base
    for d in "${dirs[@]}"; do
        [[ -d $d ]] || continue
        for base in "${prefer[@]}"; do
            [[ -f "$d/$base.conf" ]] && { printf '%s' "$base"; return 0; }
        done
    done
    # 兜底：找任何一个 LangCode 为中文的输入法
    for d in "${dirs[@]}"; do
        [[ -d $d ]] || continue
        for f in "$d"/*.conf; do
            [[ -f $f ]] || continue
            base=$(basename "$f" .conf)
            case $base in keyboard-*|*) ;; esac
            if grep -qiE '^LangCode=zh' "$f" 2>/dev/null; then
                printf '%s' "$base"
                return 0
            fi
        done
    done
    return 1
}

# 生成 fcitx5 profile（输入法列表），已存在则合并
write_fcitx5_profile() {
    local cn_im="$1"
    local dir
    dir=$(fcitx5_conf_dir)
    if ((DRY_RUN)); then print_dry "写 $dir/profile（键盘 + $cn_im）"; return 0; fi
    mkdir -p "$dir"
    [[ -f $dir/profile ]] && backup_file "$dir/profile"

    local existing="" has_keyboard=0 has_cn=0
    if [[ -f $dir/profile ]]; then
        existing=$(grep -E '^[0-9]+=.*' "$dir/profile" 2>/dev/null || true)
        grep -q 'keyboard-us' <<<"$existing" && has_keyboard=1
        grep -q "$cn_im" <<<"$existing" && has_cn=1
    fi
    # 从零开始生成（profile 是很简单的 INI，脚本生成的更干净）
    {
        echo "[Groups/0]"
        echo "Name=默认"
        echo "Default Layout=us"
        echo "DefaultIM=$cn_im"
        echo ""
        echo "[Groups/0/Items/0]"
        echo "Name=keyboard-us"
        echo "Layout="
        echo ""
        echo "[Groups/0/Items/1]"
        echo "Name=$cn_im"
        echo "Layout="
        echo ""
        echo "[GroupOrder]"
        echo "0=默认"
    } >"$dir/profile"
    chown "$TARGET_USER:$TARGET_GROUP" "$dir/profile" 2>/dev/null || true
    ok "已配置输入法列表：英语键盘 + 中文（$cn_im）"
    log_line "profile: keyboard-us + $cn_im (existing keyboard=$has_keyboard cn=$has_cn)"
}

# Windows 风格
apply_style_windows() {
    local dir
    dir=$(fcitx5_conf_dir)
    say ""
    info "正在把输入法切换习惯改成 Windows 风格："
    say "   · 中英文切换：按一下 Shift（Windows 也是这样）"
    say "   · 弹出语言列表：Ctrl + 空格"
    say "   · 往后翻候选词：+ 或 PageDown（Windows 是 PageDown）"
    say "   · 往前翻候选词：- 或 PageUp"
    if ((DRY_RUN)); then
        print_dry "写入 $dir/config（Windows 风格快捷键）"
        return 0
    fi
    mkdir -p "$dir" "$dir/conf"
    [[ -f $dir/config ]] && backup_file "$dir/config"

    # 把已有配置里 [Hotkey] 段保留（用户可能改过），只覆盖我们关心的键
    local tmp
    tmp=$(mktemp)
    if [[ -f $dir/config ]]; then cat "$dir/config" >"$tmp"; fi
    {
        cat "$tmp"
        echo ""
        echo "# ---- LinuxChines Windows 风格快捷键（写在最后，优先级最高）----"
        echo "[Hotkey]"
        echo "EnumerateWithTriggerKeys=True"
        echo ""
        echo "[Hotkey/TriggerKeys]"
        echo "0=Control+space"
        echo ""
        echo "[Hotkey/AltTriggerKeys]"
        echo "0=Shift_L"
        echo ""
        echo "[Hotkey/EnumerateForwardKeys]"
        echo "0="
        echo ""
        echo "[Hotkey/EnumerateBackwardKeys]"
        echo "0="
        echo ""
        echo "[Hotkey/PrevPage]"
        echo "0=Up"
        echo "1=minus"
        echo ""
        echo "[Hotkey/NextPage]"
        echo "0=Down"
        echo "1=equal"
        echo ""
        echo "[Hotkey/PrevCandidate]"
        echo "0=Shift+Tab"
        echo ""
        echo "[Hotkey/NextCandidate]"
        echo "0=Tab"
    } >"$tmp.2"
    mv "$tmp.2" "$dir/config"
    rm -f "$tmp"

    # 翻页键：fcitx5 拼音自己也有 PrevPage/NextPage，覆盖成 “+/-”
    [[ -f $dir/conf/pinyin.conf ]] && backup_file "$dir/conf/pinyin.conf"
    cat >"$dir/conf/pinyin.conf" <<'EOF'
# LinuxChines: Windows 风格翻页键
[PrevPage]
0=Up
1=minus
[NextPage]
0=Down
1=equal
PageSize=7
EOF
    chown -R "$TARGET_USER:$TARGET_GROUP" "$dir" 2>/dev/null || true
    ok "已设为 Windows 风格（Shift 切换中英文，Ctrl+空格 弹出语言列表）"
    style_write_marker windows
}

apply_style_default() {
    local dir
    dir=$(fcitx5_conf_dir)
    say ""
    info "保持 Linux 默认习惯："
    say "   · 中英文切换：Ctrl + 空格"
    say "   · 临时切换：Shift"
    if ((DRY_RUN)); then
        print_dry "写入 $dir/config（默认快捷键）"
        return 0
    fi
    mkdir -p "$dir" "$dir/conf"
    [[ -f $dir/config ]] && backup_file "$dir/config"
    local tmp
    tmp=$(mktemp)
    if [[ -f $dir/config ]]; then
        # 去掉之前脚本追加的 Windows 段
        awk 'BEGIN{skip=0} /# ---- LinuxChines Windows/{skip=1} skip==0{print}' "$dir/config" >"$tmp"
    fi
    mv "$tmp" "$dir/config"
    chown "$TARGET_USER:$TARGET_GROUP" "$dir/config" 2>/dev/null || true
    # 重新生成一个干净的（如果文件是空的）
    if [[ ! -s $dir/config ]]; then
        cat >"$dir/config" <<'EOF'
[Hotkey]
EnumerateWithTriggerKeys=True
[Hotkey/TriggerKeys]
0=Control+space
1=Zenkaku_Hankaku
2=Hangul
[Hotkey/AltTriggerKeys]
0=Shift_L
[Hotkey/EnumerateForwardKeys]
0=Control+Shift_L
[Hotkey/EnumerateBackwardKeys]
0=Control+Shift_R
[Hotkey/PrevPage]
0=Up
1=minus
[Hotkey/NextPage]
0=Down
1=equal
EOF
        chown "$TARGET_USER:$TARGET_GROUP" "$dir/config" 2>/dev/null || true
    fi
    ok "已恢复 Linux 默认快捷键"
    style_write_marker default
}

style_write_marker() {
    ((DRY_RUN)) && return 0
    printf '%s\n' "$1" >"$STATE_DIR/style"
}

ask_style() {
    # 从标记里读出之前的选择
    local prev=""
    [[ -f $STATE_DIR/style ]] && prev=$(cat "$STATE_DIR/style" 2>/dev/null || true)

    if [[ -n $STYLE_CHOICE && $STYLE_CHOICE != ask ]]; then
        CHOICE=1
        [[ $STYLE_CHOICE == default ]] && CHOICE=2
    else
        ui_choice "最后一个问题：你以前是不是用 Windows 的？（决定输入法切换键怎么设）" \
            "是，我要用 Windows 的切换习惯：Shift 切换中英文，Ctrl+空格 弹出语言列表（推荐新手）" \
            "不用，保持 Linux 默认：Ctrl+空格 切换输入法"
        if [[ -n $prev && $prev != "$CHOICE" ]]; then
            note "（之前选择的是：$([[ $prev == 1 ]] && echo Windows 风格 || echo Linux 默认)）"
        fi
    fi
    case $CHOICE in
        1) apply_style_windows; IS_WINDOWS_STYLE=1 ;;
        2) apply_style_default; IS_WINDOWS_STYLE=0 ;;
        *) apply_style_default; IS_WINDOWS_STYLE=0 ;;
    esac
}

# =============================================================================
#  十一、其它整合：Flatpak、Xwayland、GTK 缓存、字体、语言环境、增强词库
# =============================================================================
setup_flatpak() {
    ((FLATPAK_INSTALLED)) || return 0
    ((FLATPAK_APPS > 0)) || return 0
    say ""
    info "正在为 Flatpak 程序打通输入法（微信 / QQ / Chrome / Telegram 装成 Flatpak 时常见打不出中文）"
    local -a envs=()
    local cache=/usr/lib/x86_64-linux-gnu/gtk-3.0/3.0.0/immodules.cache
    [[ -f /usr/lib/aarch64-linux-gnu/gtk-3.0/3.0.0/immodules.cache ]] && cache=/usr/lib/aarch64-linux-gnu/gtk-3.0/3.0.0/immodules.cache
    if [[ $SESSION_TYPE == wayland ]]; then
        # Wayland 下不需要 GTK_IM_MODULE（写了反而会走 X11 老路径），
        # 但某些程序只认环境变量，所以额外给一个 XMODIFIERS 兜底。
        envs=(--unset-env=GTK_IM_MODULE --unset-env=QT_IM_MODULE
              --env=XMODIFIERS=@im=fcitx5 --env=GTK_IM_MODULE_FILE="$cache")
    else
        envs=(--env=GTK_IM_MODULE=fcitx --env=QT_IM_MODULE=fcitx --env=XMODIFIERS=@im=fcitx
              --env=GTK_IM_MODULE_FILE="$cache")
    fi
    if ((DRY_RUN)); then
        print_dry "flatpak override --user ${envs[*]}"
        return 0
    fi
    # 记录到状态目录，方便卸载时撤销
    printf 'flatpak\n' >>"$STATE_DIR/flatpak-overridden.txt"
    if run_as_target flatpak override --user "${envs[@]}"; then
        ok "Flatpak 全局已配置（对以后安装的 Flatpak 程序也生效）"
    else
        warn "Flatpak 配置失败（可能是版本太老），个别程序可能需要手动设置"
    fi
}

setup_xwayland() {
    # Xwayland 应用（老程序）在 Wayland 会话里也要能输入
    [[ $SESSION_TYPE == wayland ]] || return 0
    local dir=/etc/X11/Xwayland-session.d
    local f="$dir/60-fcitx5"
    if ((DRY_RUN)); then print_dry "写 $f"; return 0; fi
    run_root mkdir -p "$dir" || true
    if [[ -f $f ]]; then backup_file "$f"; else register_new_file "$f"; fi
    run_root tee "$f" >/dev/null <<'EOF' || true
# 由 LinuxChines 生成：让 Xwayland 下的程序使用 fcitx5
export XMODIFIERS="@im=fcitx5"
export GTK_IM_MODULE=
export QT_IM_MODULE=
EOF
    ok "已配置 Xwayland 输入法支持"
}

refresh_gtk_cache() {
    command -v gtk-query-immodules-3.0 >/dev/null 2>&1 || return 0
    if ((DRY_RUN)); then print_dry "刷新 GTK 输入法缓存"; return 0; fi
    # 部分机器上安装后 cache 没刷新，导致「模块装了但程序不认」
    if [[ -w /usr/lib/x86_64-linux-gnu/gtk-3.0/3.0.0/ ]]; then
        run_root gtk-query-immodules-3.0 --update-cache >/dev/null 2>&1 || true
    else
        run_root gtk-query-immodules-3.0 --update-cache >/dev/null 2>&1 || true
    fi
    log_line "GTK immodules cache 已刷新"
}

ensure_fonts_and_locale() {
    local -a want=()
    ((FONT_CJK)) || want+=(fonts-noto-cjk)
    # 快捷方式字体（可选，装不上不报错）
    if ((${#want[@]})); then
        info "安装中文字体（避免候选框出现方块）……"
        apt_install "${want[@]}"
        FONT_CJK=1
    fi
    if ((!ZH_LOCALE)); then
        note "正在生成 zh_CN.UTF-8 语言环境（让界面也能显示中文）……"
        run_root locale-gen zh_CN.UTF-8 >/dev/null 2>&1 || run_root locale-gen >/dev/null 2>&1 || true
        if command -v update-locale >/dev/null 2>&1; then
            # 不改变用户当前界面语言，只保证 zh_CN 可用
            run_root update-locale >/dev/null 2>&1 || true
        fi
        ZH_LOCALE=1
        ok "中文语言环境就绪"
    fi
}

# 增强词库（维基百科词库，36MB），可选
install_zhwiki_dict() {
    local dest="$TARGET_HOME/.local/share/fcitx5/pinyin/dictionaries"
    say ""
    info "增强中文词库（约 36MB，来自 fcitx5-pinyin-zhwiki）：人名、地名、网络词更准"
    info "它只是锦上添花，不装也完全能打中文。"
    if [[ $INSTALL_DICT == ask || -z $INSTALL_DICT ]]; then
        if ! ui_yesno "现在下载安装增强词库吗？（网速慢可以跳过）" y; then
            note "已跳过增强词库。"
            return 0
        fi
    elif [[ $INSTALL_DICT == no ]]; then
        note "已按要求跳过增强词库。"
        return 0
    fi
    ((DRY_RUN)) && { print_dry "下载 zhwiki 词库到 $dest"; return 0; }

    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        warn "没有 curl/wget，跳过词库下载。"
        return 0
    fi
    mkdir -p "$dest"
    chown -R "$TARGET_USER:$TARGET_GROUP" "$dest" 2>/dev/null || true

    # 已有词库就不重复下载
    if compgen -G "$dest/*.dict" >/dev/null 2>&1; then
        note "已经存在增强词库，跳过。"
        return 0
    fi

    local api_json url name tmp
    tmp=$(mktemp)
    api_json=$(mktemp)
    local fetched=0
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 20 "https://api.github.com/repos/felixonmars/fcitx5-pinyin-zhwiki/releases/latest" -o "$api_json" 2>/dev/null && fetched=1
    else
        wget -q -T 20 -O "$api_json" "https://api.github.com/repos/felixonmars/fcitx5-pinyin-zhwiki/releases/latest" 2>/dev/null && fetched=1
    fi
    if ((fetched)); then
        url=$(grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]+zhwiki-[0-9]+\.dict"' "$api_json" 2>/dev/null |
              head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)
    fi
    rm -f "$api_json"
    if [[ -z $url ]]; then
        warn "获取词库下载地址失败（网络或 GitHub 限流），跳过。不影响使用。"
        rm -f "$tmp"
        return 0
    fi
    name=$(basename "$url")
    info "正在下载：$name"
    local dl_ok=0
    if command -v curl >/dev/null 2>&1; then
        if curl -fL --retry 2 --connect-timeout 15 -# -o "$tmp" "$url" >>"$LOG_FILE" 2>&1; then dl_ok=1; fi
    else
        if wget -q --show-progress -O "$tmp" "$url" >>"$LOG_FILE" 2>&1; then dl_ok=1; fi
    fi
    if ((dl_ok)) && [[ -s $tmp ]]; then
        mv "$tmp" "$dest/$name"
        chown "$TARGET_USER:$TARGET_GROUP" "$dest/$name" 2>/dev/null || true
        ok "增强词库已装好：$name"
    else
        warn "词库下载失败（不影响正常使用，可以以后手动放进去）。"
        rm -f "$tmp"
    fi
}

# =============================================================================
#  十二、启动 & 校验
# =============================================================================
restart_fcitx5() {
    ((NO_START)) && return 0
    if ((DRY_RUN)); then print_dry "fcitx5 -d --replace"; return 0; fi
    if [[ $SESSION_TYPE == unknown ]]; then
        note "（当前不是图形会话，跳过启动 fcitx5）"
        return 0
    fi
    # 先停掉旧的（fcitx4 若还有残留）
    run_as_target pkill -x fcitx >/dev/null 2>&1 || true
    run_as_target pkill -x fcitx5 >/dev/null 2>&1 || true
    sleep 1
    if run_as_target fcitx5 -d --replace >/dev/null 2>&1; then
        sleep 2
        if pgrep -u "$TARGET_UID" -x fcitx5 >/dev/null 2>&1; then
            ok "fcitx5 已启动"
            return 0
        fi
    fi
    # 兜底：手动带环境变量启动
    if run_as_target env GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx \
        nohup fcitx5 -d >/dev/null 2>&1; then
        sleep 2
    fi
    if pgrep -u "$TARGET_UID" -x fcitx5 >/dev/null 2>&1; then
        ok "fcitx5 已启动"
    else
        warn "fcitx5 没能自动启动（可能因为没有图形会话），登录后会自动启动。"
    fi
}

verify_install() {
    local problems=0
    say ""
    say "${C_BOLD}最终检查${C_RESET}"
    # 再用一次最新状态
    FCITX5_INSTALLED=0; pkgs_installed_any fcitx5 && FCITX5_INSTALLED=1
    PINYIN_INSTALLED=0; pkgs_installed_any fcitx5-chinese-addons fcitx5-pinyin && PINYIN_INSTALLED=1
    local multiarch
    multiarch=$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || echo "x86_64-linux-gnu")

    ((FCITX5_INSTALLED)) && ok "fcitx5 框架" || { err "fcitx5 框架缺失"; problems=$((problems + 1)); }
    ((PINYIN_INSTALLED)) && ok "中文拼音引擎" || { err "中文拼音引擎缺失"; problems=$((problems + 1)); }
    if [[ -f $TARGET_HOME/.xprofile ]] && grep -qF "$MARKER_BEGIN" "$TARGET_HOME/.xprofile"; then
        ok "登录环境变量"
    elif [[ -f $TARGET_HOME/.config/environment.d/fcitx5.conf ]]; then
        ok "登录环境变量"
    else
        err "环境变量没有写入"; problems=$((problems + 1))
    fi
    if [[ -f $TARGET_HOME/.xinputrc ]] && grep -q 'run_im fcitx5' "$TARGET_HOME/.xinputrc"; then
        ok "系统输入法框架 = fcitx5"
    else
        local m
        m=$(im_config_selected || true)
        if [[ $m == fcitx5 ]]; then ok "系统输入法框架 = fcitx5"; else
            err "系统输入法框架未设置（im-config）"; problems=$((problems + 1)); fi
    fi
    if [[ -f $(fcitx5_conf_dir)/profile ]]; then ok "输入法列表（键盘+中文）"; else
        err "输入法列表缺失"; problems=$((problems + 1)); fi
    if ((problems > 0)); then
        warn "有 $problems 项检查没通过"
    fi
    return "$problems"
}

# 强制让 fcitx5 重新读取配置文件（它会先把内存里的配置写回磁盘，所以不能直接杀进程）
reload_fcitx5_config() {
    ((NO_START)) && return 0
    ((DRY_RUN)) && { print_dry "fcitx5-remote -e 后重新启动"; return 0; }
    if command -v fcitx5-remote >/dev/null 2>&1; then
        run_as_target fcitx5-remote -e >/dev/null 2>&1 || true
        sleep 1
    fi
    run_as_target pkill -x fcitx5 >/dev/null 2>&1 || true
    sleep 1
    restart_fcitx5
}

# =============================================================================
#  十三、主流程：安装 / 修复 / 卸载 / 体检
# =============================================================================
banner() {
    if [[ -t 1 ]]; then
        printf '%s\n' "${C_BLUE}"
        cat <<'LOGO'
   _     _                  ____ _     _                 
  | |   (_)_ __  _   ___  _/ ___| |__ (_)_ __   ___  ___ 
  | |   | | '_ \| | | \ \/ / |   | '_ \| | '_ \ / _ \/ __|
  | |___| | | | | |_| |>  <| |___| | | | | | | |  __/\__ \
  |_____|_|_| |_|\__,_/_/\_\\____|_| |_|_|_| |_|\___||___/
LOGO
        printf '%s\n' "${C_RESET}"
    fi
    say "${C_BOLD}${DISTRO_LABEL:-Linux} 中文输入法 + 显卡驱动 · 一键傻瓜式脚本 v$SCRIPT_VERSION${C_RESET}"
    say "${C_DIM}$PROJECT_URL${C_RESET}"
    hr
}

show_disclaimer() {
    say ""
    say "本脚本会："
    say "  1. 安装 fcitx5 + 拼音 + 图形配置工具"
    say "  2. 清理旧 fcitx4 / 搜狗 / ibus 冲突"
    say "  3. 配置环境变量、自启动、快捷键"
    say "  4. 最后问你要不要改成 Windows 的切换习惯"
    say ""
    say "本脚本还能单独处理显卡驱动：bash $0 --gpu"
    say ""
    say "${C_YELLOW}所有被改动的文件都会先备份${C_RESET}（备份位置：~/.local/state/linuxchines-ime/）"
    say "${C_YELLOW}安装完需要注销一次再登录${C_RESET}（或者按提示重新登录），中文输入法才会全局生效。"
    say ""
}

confirm_begin() {
    if ((DRY_RUN)); then
        warn "DRY-RUN 模式：只演示，不会修改系统。"
        return 0
    fi
    if ! interactive_on; then return 0; fi
    say "按 ${C_BOLD}回车${C_RESET} 开始安装，按 ${C_BOLD}Ctrl+C${C_RESET} 取消。"
    ui_read "> " "" >/dev/null
}

preflight() {
    step 0 "环境检查"
    detect_os
    detect_session
    detect_im_state
    if ((UID != 0)); then
        # 提前触发 sudo，避免中途才输密码（也会让用户知道要密码）
        if ! sudo -v 2>/dev/null; then
            die "需要管理员权限来安装软件。请在终端里用你的账户运行本脚本，并输入密码。"
        fi
        ok "管理员权限正常（安装过程中会用到 sudo）"
    fi
    if ((ROOT_FREE_MB < 300)); then
        warn "磁盘剩余空间只有 ${ROOT_FREE_MB}MB，可能不够安装。"
        if ! ui_yesno "仍然继续吗？" n; then exit 1; fi
    fi
    # 已安装 fcitx4 + fcitx5 同时存在
    if ((FCITX4_INSTALLED && FCITX5_INSTALLED)); then
        warn "同时装了 fcitx4 和 fcitx5：这俩会抢输入法，是「输入法时好时坏」的常见原因，脚本会清理 fcitx4。"
    fi
    if ((SOGOU_INSTALLED)); then
        warn "装了搜狗输入法：它只支持 fcitx4，与 fcitx5 不兼容，脚本会询问是否卸载。"
    fi
}

# ---------------------------------------------------------------- 安装主流程
do_install() {
    banner
    show_disclaimer
    confirm_begin

    preflight

    step 1 "准备软件源（网络自检 / 镜像加速）"
    check_network
    if ((NET_OK == 0)); then
        maybe_switch_mirror
    fi
    apt_update

    step 2 "清理冲突（旧 fcitx4 / 搜狗 / ibus / 错误配置）"
    remove_sogou
    remove_fcitx4
    disable_ibus
    clean_legacy_env_files

    step 3 "安装 fcitx5 中文输入法"
    ensure_core_packages

    # 前端模块：按系统里实际可用的包装（Ubuntu/Mint 不同版本包名不同）
    local -a front=()
    local p
    for p in fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 fcitx5-frontend-gtk2 \
             fcitx5-frontend-qt5 fcitx5-frontend-qt6 fcitx5-frontend-all \
             fcitx5-module-lua fcitx5-module-xorg fcitx5-module-wayland; do
        pkg_available "$p" && front+=("$p")
    done
    # Debian 系较新版本把前端打包进 fcitx5-gtk / fcitx5-qt
    pkg_installed fcitx5-gtk || { pkg_available fcitx5-gtk && front+=(fcitx5-gtk); }
    pkg_installed fcitx5-qt || { pkg_available fcitx5-qt && front+=(fcitx5-qt); }
    # 去重
    local -a uniq=()
    local seen=" "
    for p in "${front[@]}"; do
        [[ $seen == *" $p "* ]] && continue
        seen+="$p "
        uniq+=("$p")
    done
    if ((${#uniq[@]})); then
        info "安装各程序输入法模块：${uniq[*]}"
        apt_install "${uniq[@]}"
    fi

    step 4 "配置登录环境（让所有程序都能用）"
    ensure_state_dir
    wipe_bad_fcitx_user_config
    write_user_env_file
    write_xprofile_block
    setup_im_config
    setup_autostart
    setup_systemd_user_service
    setup_first_run_helper

    step 5 "桌面快捷键整合"
    cinnamon_disable_layout_switch
    cinnamon_keep_single_layout
    gnome_disable_layout_switch
    setup_xfce_integration
    warn_about_mint_input_method_app

    step 6 "写入输入法列表（英语键盘 + 中文拼音）"
    local cn_im
    if ! cn_im=$(detect_chinese_im_name pinyin rime wbpy shuangpin); then
        cn_im="pinyin"
        warn "没有在系统里找到中文输入法配置文件，将按默认 pinyin 写入。"
    fi
    write_fcitx5_profile "$cn_im"

    reload_fcitx5_config

    step 7 "中文字体 / 语言环境"
    ensure_fonts_and_locale

    step 8 "Flatpak / Xwayland / GTK 缓存"
    setup_flatpak
    setup_xwayland
    refresh_gtk_cache

    step 9 "可选：增强中文词库"
    install_zhwiki_dict

    step 10 "启动输入法"
    restart_fcitx5

    step 11 "把切换习惯改成你熟悉的"
    IS_WINDOWS_STYLE=0
    ask_style

    say ""
    if ! verify_install; then
        warn "有少量检查没通过，请运行：bash $0 --repair"
    fi

    show_done
}

show_done() {
    say ""
    hr
    printf '%s\n' "${C_GREEN}${C_BOLD}🎉 安装完成！${C_RESET}"
    hr
    say "请 ${C_BOLD}注销一次再登录${C_RESET}（右上角头像 → 注销；或重启），环境变量才会对全部程序生效。"
    say "不想注销？那就现在打开一个记事本 / 浏览器试试，多数程序已经能用了。"
    say ""
    say "${C_BOLD}怎么打字：${C_RESET}"
    if [[ ${IS_WINDOWS_STYLE:-0} == 1 ]]; then
        say "   · 按 ${C_BOLD}Shift${C_RESET} 切换 英文 ⇄ 中文（和 Windows 一样）"
        say "   · 按 ${C_BOLD}Ctrl+空格${C_RESET} 弹出输入法列表"
    else
        say "   · 按 ${C_BOLD}Ctrl+空格${C_RESET} 切换 英文 ⇄ 中文"
        say "   · 按 ${C_BOLD}Shift${C_RESET} 临时切回英文（再按回来）"
    fi
    say "   · 打不出字？先确认屏幕右下角/托盘里有 ${C_BOLD}fcitx5 键盘小图标${C_RESET}"
    say "   · 候选框翻页：${C_BOLD}+ / -${C_RESET}（或 PageDown / PageUp），选字按数字键或空格"
    say ""
    say "${C_BOLD}常用的后续操作：${C_RESET}"
    say "   体检        ：bash $0 --status"
    say "   出问题修复  ：bash $0 --repair"
    say "   再加输入法  ：在托盘图标上右键 → 配置 → 「+」添加（五笔、双拼、粤拼…）"
    say "   改成 Win 风格：bash $0 --style windows"
    say "   恢复默认风格：bash $0 --style default"
    say "   撤销全部改动：bash $0 --uninstall"
    if ((SOGOU_INSTALLED)); then
        warn "你保留了搜狗输入法，它是 fcitx4 专用的，建议卸载后再用（--repair 可以帮你卸）。"
    fi
    if [[ $SESSION_TYPE == wayland ]]; then
        say ""
        note "提示：Wayland 会话下极个别老程序可能还打不出中文，注销时选择「Cinnamon（X11）」登录即可。"
    fi
    say ""
    note "备份位置：$BACKUP_DIR"
    [[ -n $LOG_FILE ]] && note "安装日志：$LOG_FILE"
    hr
    # 完成后可选重启
    if ((!SKIP_REBOOT_PROMPT)) && interactive_on && (( ! DRY_RUN )); then
        if ui_yesno "现在立即重启让一切彻底生效吗？（推荐；也可以稍后自己注销重登）" n; then
            info "3 秒后重启……（Ctrl+C 取消）"
            sleep 3
            if command -v systemctl >/dev/null 2>&1; then
                run_root systemctl reboot
            else
                run_root reboot
            fi
        else
            say "好的，记得稍后自己注销或重启。"
        fi
    fi
}

# ---------------------------------------------------------------- 修复流程
# 修复 pinyin.conf：只处理“结构损坏”（重复的 [节]、缺小节头的裸键值、重复键），
# 保留用户的每一处有效设置；改完之前先备份。
repair_pinyin_conf() {
    local f="$1" tmp="$1.linuxchines.tmp"
    local section="" line key bad=0
    declare -A seen_keys=()
    declare -A seen_sections=()
    : >"$tmp" || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        case $line in
            '['*']')  # 小节头，如 [Pinyin]
                section=${line#\[}; section=${section%\]}
                if [[ -z $section || $section == *[[:space:]]* ]]; then bad=1; continue; fi
                # 丢掉重复的小节头
                if [[ -n ${seen_sections[$section]:-} ]]; then bad=1; continue; fi
                seen_sections[$section]=1
                printf '%s\n' "$line" >>"$tmp"
                ;;
            '['*|*']')  # 残缺的小节行
                bad=1; continue
                ;;
            \#*|'')  # 注释 / 空行原样保留
                printf '%s\n' "$line" >>"$tmp"
                ;;
            *=*)
                key=${line%%=*}
                # fcitx5 的 TranslateKey 里会有 a=/b= 这类单字母键，允许
                # 键名必须合法（字母数字下划线点）
                if [[ ! $key =~ ^[A-Za-z0-9_.]+$ ]]; then bad=1; continue; fi
                # 没有小节头的裸键值：丢弃（fcitx5 读不了）
                if [[ -z $section ]]; then bad=1; continue; fi
                # 重复键：保留第一条
                if [[ -n ${seen_keys[$section.$key]:-} ]]; then bad=1; continue; fi
                seen_keys[$section.$key]=1
                printf '%s\n' "$line" >>"$tmp"
                ;;
            *)  # 其它任何无法识别的内容
                bad=1; continue
                ;;
        esac
    done <"$f"
    if ((bad)) && [[ -s $tmp ]]; then
        mv "$tmp" "$f" && ok "pinyin.conf 里发现的格式损坏行已修好（你的设置都还在）"
    else
        rm -f "$tmp"
    fi
    unset seen_keys seen_sections
}

do_repair() {
    banner
    say "模式：${C_BOLD}一键修复${C_RESET}（自动找出并修好所有常见问题）"
    detect_os
    detect_session
    detect_im_state
    print_status
    if ((STATUS_PROBLEMS == 0)) && (( ! FORCE )) && interactive_on; then
        if ! ui_yesno "体检没发现明显问题。仍然按「全部重配一遍」修复吗？" n; then
            say "好的，未做修改。"
            return 0
        fi
    fi
    preflight
    ensure_state_dir

    step R1 "确保软件包完整"
    check_network
    apt_update
    ensure_core_packages
    local -a front=()
    local p
    for p in fcitx5-frontend-gtk3 fcitx5-frontend-gtk2 fcitx5-frontend-qt5 fcitx5-frontend-gtk4 \
             fcitx5-frontend-qt6 fcitx5-frontend-all fcitx5-module-lua fcitx5-modules; do
        pkg_available "$p" && front+=("$p")
    done
    if ((${#front[@]})); then apt_install "${front[@]}"; fi

    step R2 "修复冲突"
    remove_sogou
    remove_fcitx4
    disable_ibus
    clean_legacy_env_files

    step R3 "修复配置"
    wipe_bad_fcitx_user_config
    write_user_env_file
    write_xprofile_block
    setup_im_config
    setup_autostart
    setup_systemd_user_service
    setup_first_run_helper

    step R4 "修复桌面快捷键"
    cinnamon_disable_layout_switch
    cinnamon_keep_single_layout
    gnome_disable_layout_switch

    step R5 "修复输入法列表"
    local cn_im
    if ! cn_im=$(detect_chinese_im_name pinyin rime wbpy shuangpin); then cn_im="pinyin"; fi
    write_fcitx5_profile "$cn_im"
    # 修复 pinyin.conf 损坏（有时用户乱改导致拼音不出来）
    local pconf
    pconf="$(fcitx5_conf_dir)/conf/pinyin.conf"
    if [[ -f $pconf ]]; then
        backup_file "$pconf"
        if ((!DRY_RUN)); then
            repair_pinyin_conf "$pconf"
        fi
    fi

    reload_fcitx5_config

    step R6 "字体 / Flatpak / 缓存"
    ensure_fonts_and_locale
    setup_flatpak
    setup_xwayland
    refresh_gtk_cache

    step R7 "重启输入法"
    restart_fcitx5

    step R8 "保留你原来的切换习惯"
    local prev=""
    [[ -f $STATE_DIR/style ]] && prev=$(cat "$STATE_DIR/style" 2>/dev/null || true)
    if [[ -n $STYLE_CHOICE && $STYLE_CHOICE != ask ]]; then
        ask_style
    elif [[ $prev == 1 ]]; then
        note "沿用上次的选择：Windows 风格（Shift 切中英文）"
        IS_WINDOWS_STYLE=1
        apply_style_windows >/dev/null
    elif [[ $prev == 2 ]]; then
        note "沿用上次的选择：Linux 默认风格"
        IS_WINDOWS_STYLE=0
        apply_style_default >/dev/null
    else
        IS_WINDOWS_STYLE=0
        ask_style
    fi

    say ""
    if ! verify_install; then
        warn "还有些检查没通过。可以再跑一次 --repair；若仍不行，请把日志发到项目 issues。"
    fi
    say ""
    hr
    printf '%s\n' "${C_GREEN}${C_BOLD}修复完成！${C_RESET} 现在请注销一次再登录（或重启），然后打开编辑器按 $([[ ${IS_WINDOWS_STYLE:-0} == 1 ]] && echo 'Shift' || echo 'Ctrl+空格') 试试打字。"
    hr
    note "日志：${LOG_FILE:-无}"
}

# ---------------------------------------------------------------- 卸载流程
do_uninstall() {
    banner
    say "模式：${C_BOLD}撤销本脚本所做的改动${C_RESET}"
    detect_os
    detect_session
    detect_im_state
    say ""
    say "将执行："
    say "   · 移除脚本写入的环境变量 / 自启动 / systemd 服务 / Flatpak 设置"
    say "   · 从备份恢复被修改的系统文件（软件源等）"
    say "   · 保留已安装的软件（你想彻底卸载 fcitx5，可之后执行 sudo apt remove fcitx5*）"
    say "   · 显卡驱动不会被卸载（那样可能直接黑屏），只清理脚本加的软件源"
    say ""
    if ! ui_yesno "确定要撤销吗？" n; then
        say "已取消。"
        return 0
    fi
    if [[ ! -d $STATE_DIR ]]; then
        warn "没有找到状态目录 $STATE_DIR，可能没运行过安装脚本。"
        return 0
    fi
    # 注意：这里不能调用 ensure_state_dir，否则会多创建一个空备份目录干扰恢复
    chown -R "$TARGET_USER:$TARGET_GROUP" "$STATE_DIR" 2>/dev/null || true

    step U1 "移除脚本写入的配置"
    remove_marked_block "$TARGET_HOME/.xprofile"
    local f
    f="$TARGET_HOME/.config/environment.d/fcitx5.conf"
    [[ -f $f ]] && { if ((DRY_RUN)); then print_dry "删除 $f"; else rm -f "$f"; fi; }
    f="$TARGET_HOME/.config/autostart/fcitx5.desktop"
    [[ -f $f ]] && { if ((DRY_RUN)); then print_dry "删除 $f"; else rm -f "$f"; fi; }
    f="$TARGET_HOME/.config/systemd/user/fcitx5.service"
    if [[ -f $f ]]; then
        run_as_target systemctl --user disable --now fcitx5.service >/dev/null 2>&1 || true
        ((DRY_RUN)) || rm -f "$f"
    fi
    f="$TARGET_HOME/.config/autostart/ibus-autostart.desktop"
    [[ -f $f ]] && { if ((DRY_RUN)); then print_dry "删除 $f"; else rm -f "$f"; fi; }
    f="$TARGET_HOME/.config/autostart/linuxchines-ime-welcome.desktop"
    [[ -f $f ]] && { if ((DRY_RUN)); then print_dry "删除 $f"; else rm -f "$f"; fi; }
    f="$TARGET_HOME/.config/linuxchines-ime/welcome.txt"
    [[ -f $f ]] && { if ((DRY_RUN)); then print_dry "删除 $f"; else rm -f "$f"; fi; }
    ((DRY_RUN)) || run_as_target systemctl --user daemon-reload >/dev/null 2>&1 || true

    step U2 "撤销 Flatpak 设置"
    if [[ -f $STATE_DIR/flatpak-overridden.txt ]] && command -v flatpak >/dev/null 2>&1; then
        run_as_target flatpak override --user --unset-env=GTK_IM_MODULE >/dev/null 2>&1 || true
        run_as_target flatpak override --user --unset-env=QT_IM_MODULE >/dev/null 2>&1 || true
        run_as_target flatpak override --user --unset-env=XMODIFIERS >/dev/null 2>&1 || true
        run_as_target flatpak override --user --unset-env=GTK_IM_MODULE_FILE >/dev/null 2>&1 || true
        ok "Flatpak 设置已撤销"
    fi
    f=/etc/X11/Xwayland-session.d/60-fcitx5
    [[ -f $f ]] && run_root rm -f "$f" || true

    step U3 "从备份恢复文件"
    local manifest="$STATE_DIR/backup-manifest.txt"
    local -a backups=()
    # 从“最旧”的备份开始找：每个文件恢复到我们第一次动它之前的样子
    mapfile -t backups < <(ls -1d "$STATE_DIR"/backup-* 2>/dev/null | sort)
    if ((${#backups[@]})); then
        local rel b src found
        while IFS= read -r rel; do
            [[ -n $rel ]] || continue
            found=""
            for b in "${backups[@]}"; do
                src="$b/${rel#/}"
                if [[ -e $src ]]; then found="$src"; break; fi
            done
            if [[ -z $found ]]; then
                # 没有备份：说明是脚本新建的文件，直接删掉（新文件清单里有；这里仅兜底）
                continue
            fi
            if ((DRY_RUN)); then
                print_dry "恢复 $rel"
            else
                if [[ -d $found ]]; then
                    run_root rm -rf "$rel" 2>/dev/null || true
                    run_root cp -a "$found" "$rel" 2>/dev/null || true
                else
                    local dirn
                    dirn=$(dirname "$rel")
                    [[ -d $dirn ]] || run_root mkdir -p "$dirn" 2>/dev/null || true
                    if ! run_root cp -a "$found" "$rel" 2>/dev/null; then
                        cp -a "$found" "$rel" 2>/dev/null || true
                    fi
                fi
                ok "已恢复 $rel"
            fi
        done < <(awk '!seen[$0]++' "$manifest" 2>/dev/null || true)
    else
        note "没有备份需要恢复。"
    fi

    step U4 "删除脚本新建的文件"
    if [[ -f $STATE_DIR/new-files.txt ]]; then
        local nf
        while IFS= read -r nf; do
            [[ -n $nf && -f $nf ]] || continue
            if ((DRY_RUN)); then print_dry "删除 $nf"; else rm -f "$nf" || run_root rm -f "$nf" || true; fi
        done < <(awk '!seen[$0]++' "$STATE_DIR/new-files.txt")
        ok "已清理新建文件"
    fi

    step U5 "清理软件源镜像标记"
    local src
    for src in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list; do
        [[ -f $src ]] || continue
        if grep -qF "$MARKER_BEGIN" "$src" 2>/dev/null; then
            if ((DRY_RUN)); then print_dry "清理 $src 中的镜像段"; else
                backup_file "$src"
                local tmp; tmp=$(mktemp)
                awk -v b="$MARKER_BEGIN" -v e="$MARKER_END" '$0==b{s=1;next} s&&$0==e{s=0;next} s{next} {print}' "$src" >"$tmp"
                run_root cp "$tmp" "$src"; rm -f "$tmp"
            fi
            ok "已清理镜像配置：$src"
        fi
    done

    step U6 "撤销显卡相关的软件源改动"
    if command -v add-apt-repository >/dev/null 2>&1; then
        if [[ -f $BACKUP_DIR/ppa.txt ]] || grep -q 'kisak' "$STATE_DIR"/mesa-ppa.txt 2>/dev/null; then
            run_root add-apt-repository -y --remove ppa:kisak/kisak-mesa >/dev/null 2>&1 || true
            ok "已移除 kisak-mesa PPA（Mesa 会随系统更新回到官方版本）"
        fi
        if [[ -f $STATE_DIR/gpu-driver.txt ]] && grep -q 'nvidia' "$STATE_DIR/gpu-driver.txt" 2>/dev/null; then
            note "NVIDIA 驱动不会自动卸载（避免卸载后没有显示驱动）。"
            note "确实要卸载：sudo apt purge 'nvidia-*' 'libnvidia-*' && sudo apt install xserver-xorg-video-nouveau"
        fi
    fi

    step U7 "重启输入法"
    run_as_target pkill -x fcitx5 >/dev/null 2>&1 || true
    if command -v im-config >/dev/null 2>&1; then
        run_as_target im-config -n REMOVE >/dev/null 2>&1 || true
    fi
    warn "已撤销脚本改动。注销重新登录后生效。"
    say ""
    say "注意：fcitx5 软件包本身没有卸载。彻底卸载请执行："
    say "  sudo apt remove fcitx5 fcitx5-chinese-addons fcitx5-config-qt"
    hr
}

backup_file_without_register() { :; }

# =============================================================================
#  十三、显卡驱动（NVIDIA 40/50 系 / AMD 全系列）
# -----------------------------------------------------------------------------
#  目标：解决「驱动装错了 / 装了好几个版本互相打架 / 根本没装驱动 / 装了但不
#        加载」这些新手最常见的问题，并且不把能用的系统搞坏。
#  原则：
#    · 只装一个版本（冲突的根源就是多个版本并存）
#    · 先检测、再说清楚要做什么、等你确认，然后才动手
#    · 不自动重启，只提醒你手动重启
#    · 不做 .run 安装（和 apt 混装最容易坏），只引导
# =============================================================================

GPU_VENDOR_NVIDIA=0
GPU_VENDOR_AMD=0
GPU_VENDOR_INTEL=0
GPU_MODELS=""              # 多行：厂商|型号
GPU_NVIDIA_ARCH=""         # blackwell / ada / ampere / turing / pascal / unknown
GPU_NVIDIA_MODEL=""
GPU_NVIDIA_LOADED=""       # /proc/driver/nvidia/version 里的版本
GPU_NVIDIA_SMI_OK=0
GPU_NVIDIA_SMI_VERSION=""
GPU_NVIDIA_BRANCHES=""     # 已安装的驱动大版本，空格分隔
GPU_NVIDIA_OPEN=0          # 已安装的是不是 open 内核模块
GPU_NVIDIA_RUNFILE=0       # 是否有 .run 安装残留
GPU_AMD_ARCH=""            # rdna4 / rdna35 / rdna3 / rdna2 / rdna1 / vega / older
GPU_AMD_DRIVER=""          # amdgpu / radeon / none
GPU_AMD_FW_MISSING=0
GPU_KERNEL=""              # 内核版本（如 6.8.0-45-generic）
GPU_KERNEL_SHORT=""
GPU_MESA_VERSION=""
GPU_SECURE_BOOT=-1         # 1=开 0=关 -1=未知
GPU_HYBRID=0
GPU_PROBLEMS=0
# 允许测试时指向假的 sysfs / proc（真实运行时就是 /sys 与 /proc）
SYSFS_ROOT="${SYSFS_ROOT:-/sys}"
PROC_ROOT="${PROC_ROOT:-/proc}"
KERNEL_OVERRIDE="${KERNEL_OVERRIDE:-}"

# ---------------------------------------------------------------- 基础探测
gpu_pci_devices() { # 输出：厂商|PCI地址，只用 sysfs，不依赖 lspci
    local d v c
    for d in "$SYSFS_ROOT"/bus/pci/devices/*; do
        [[ -r $d/vendor && -r $d/class ]] || continue
        v=$(cat "$d/vendor" 2>/dev/null) || continue
        c=$(cat "$d/class" 2>/dev/null) || continue
        [[ $c == 0x03* ]] || continue      # 03xx = 显示控制器
        printf '%s|%s\n' "${v#0x}" "${d##*/}"
    done
}

gpu_model_of() { # $1=PCI地址 -> 型号名（尽量拿到人类可读名称）
    local addr="$1" name="" vendor_id=""
    # 测试钩子：假 sysfs 里可以直接放一个 model 文件（真实系统没有这个文件）
    if [[ -r $SYSFS_ROOT/bus/pci/devices/$addr/model ]]; then
        tr -d '\n' <"$SYSFS_ROOT/bus/pci/devices/$addr/model" 2>/dev/null && return 0
    fi
    if command -v udevadm >/dev/null 2>&1; then
        name=$(udevadm info --query=property --path="$SYSFS_ROOT/bus/pci/devices/$addr" 2>/dev/null |
            sed -n 's/^ID_MODEL_FROM_DATABASE=//p' | head -n1) || name=""
    fi
    if [[ -z $name ]] && command -v lspci >/dev/null 2>&1; then
        name=$(lspci -s "$(printf '%s' "$addr" | sed -E 's/^0000://; s/\.0$//')" 2>/dev/null |
            sed -E 's/^[^:]*: [^:]*: //' || true)
    fi
    if [[ -z $name ]]; then
        vendor_id=$(sed -n 's/^0x//p' "$SYSFS_ROOT/bus/pci/devices/$addr/vendor" 2>/dev/null || true)
        case $vendor_id in
            10de) name="NVIDIA 显卡" ;;
            1002) name="AMD 显卡" ;;
            8086) name="Intel 显卡" ;;
            *)    name="未知显卡" ;;
        esac
    fi
    printf '%s' "$name"
}

nvidia_arch_from_name() {
    local n="${1,,}"
    if [[ $n == *blackwell* || $n == *gb20[0-9]* ]] ||
       [[ $n =~ rtx[^0-9]*50[0-9][0-9] ]]; then
        printf 'blackwell'
    elif [[ $n == *ada* || $n == *ad10[0-9]* ]] ||
         [[ $n =~ rtx[^0-9]*40[0-9][0-9] ]]; then
        printf 'ada'
    elif [[ $n == *ampere* || $n == *ga10[0-9]* ]] ||
         [[ $n =~ rtx[^0-9]*30[0-9][0-9] ]]; then
        printf 'ampere'
    elif [[ $n == *turing* || $n == *tu10[0-9]* ]] ||
         [[ $n =~ rtx[^0-9]*20[0-9][0-9] || $n =~ gtx[^0-9]*16[0-9][0-9] ]]; then
        printf 'turing'
    elif [[ $n == *pascal* || $n == *gp10[0-9]* ]] ||
         [[ $n =~ gtx[^0-9]*(10|9)[0-9][0-9] ]]; then
        printf 'pascal'
    else
        printf 'unknown'
    fi
}

amd_arch_from_name() {
    local n="${1,,}"
    if [[ $n =~ (rx|radeon)[^0-9]*(9[0-9]{3}) ]] || [[ $n == *navi4[0-9]* ]]; then
        printf 'rdna4'
    elif [[ $n == *strix* ]]; then
        printf 'rdna35'
    elif [[ $n =~ (rx|radeon)[^0-9]*7[0-9]{3} ]] || [[ $n == *navi3[0-9]* ]]; then
        printf 'rdna3'
    elif [[ $n =~ (rx|radeon)[^0-9]*6[0-9]{3} ]] || [[ $n == *navi2[0-9]* ]]; then
        printf 'rdna2'
    elif [[ $n =~ (rx|radeon)[^0-9]*5[0-9]{3} ]] || [[ $n == *navi1[0-9]* ]]; then
        printf 'rdna1'
    elif [[ $n == *vega* ]]; then
        printf 'vega'
    else
        printf 'unknown'
    fi
}

gpu_kernel_version() {
    GPU_KERNEL="${KERNEL_OVERRIDE:-$(uname -r 2>/dev/null || true)}"
    GPU_KERNEL_SHORT=$(printf '%s' "$GPU_KERNEL" | sed -E 's/^([0-9]+\.[0-9]+).*/\1/' || true)
    [[ $GPU_KERNEL_SHORT =~ ^[0-9]+\.[0-9]+$ ]] || GPU_KERNEL_SHORT="0.0"
}

gpu_mesa_version() {
    local v=""
    v=$(dpkg-query -W -f='${Version}' libgl1-mesa-dri 2>/dev/null || true)
    if [[ -z $v ]]; then v=$(dpkg-query -W -f='${Version}' libglx-mesa0 2>/dev/null || true); fi
    GPU_MESA_VERSION=$(printf '%s' "$v" | sed -E 's/^[0-9]+:([0-9]+\.[0-9]+).*/\1/' || true)
    [[ $GPU_MESA_VERSION =~ ^[0-9]+\.[0-9]+$ ]] || GPU_MESA_VERSION=""
}

gpu_secure_boot_state() {
    GPU_SECURE_BOOT=-1
    if command -v mokutil >/dev/null 2>&1; then
        local out
        out=$(mokutil --sb-state 2>/dev/null || true)
        case $out in
            *"SecureBoot enabled"*) GPU_SECURE_BOOT=1 ;;
            *"SecureBoot disabled"*) GPU_SECURE_BOOT=0 ;;
        esac
    elif [[ -d /sys/firmware/efi ]]; then
        GPU_SECURE_BOOT=-1   # EFI 系统但没装 mokutil
    else
        GPU_SECURE_BOOT=0    # 传统 BIOS 启动，不存在 Secure Boot
    fi
}

# 已安装的、匹配给定 shell 通配符的包名（换行分隔，已去重）
installed_pkgs_matching() {
    local pat p
    local -a out=()
    for pat in "$@"; do
        while IFS= read -r p; do
            [[ -n $p ]] || continue
            if pkg_installed "$p"; then out+=("$p"); fi
        done < <(dpkg-query -W -f='${Package}\n' "$pat" 2>/dev/null || true)
    done
    if ((${#out[@]})); then
        printf '%s\n' "${out[@]}" | awk '!seen[$0]++'
    fi
}

nvidia_installed_branches() {
    installed_pkgs_matching 'nvidia-driver-*' 'nvidia-dkms-*' 'nvidia-utils-*' |
        sed -nE 's/^nvidia-(driver|dkms|utils)-([0-9]+).*/\2/p' | sort -un | tr '\n' ' '
}

nvidia_loaded_version() {
    local f="$PROC_ROOT/driver/nvidia/version" v=""
    if [[ -r $f ]]; then
        v=$(sed -nE 's/.*Kernel Module +([0-9.]+).*/\1/p' "$f" | head -n1) || v=""
    fi
    if [[ -z $v ]] && command -v modinfo >/dev/null 2>&1; then
        v=$(modinfo nvidia 2>/dev/null | sed -n 's/^version:[[:space:]]*//p' | head -n1) || v=""
    fi
    printf '%s' "$v"
}

detect_gpu() {
    GPU_VENDOR_NVIDIA=0; GPU_VENDOR_AMD=0; GPU_VENDOR_INTEL=0
    GPU_MODELS=""; GPU_NVIDIA_ARCH=""; GPU_NVIDIA_MODEL=""
    GPU_NVIDIA_SMI_OK=0; GPU_NVIDIA_SMI_VERSION=""
    GPU_NVIDIA_RUNFILE=0; GPU_AMD_ARCH=""; GPU_AMD_DRIVER=""
    GPU_AMD_FW_MISSING=0; GPU_HYBRID=0; GPU_PROBLEMS=0
    local line vendor addr model
    while IFS='|' read -r vendor addr; do
        [[ -n ${vendor:-} ]] || continue
        model=$(gpu_model_of "$addr")
        case $vendor in
            10de) GPU_VENDOR_NVIDIA=1
                  GPU_NVIDIA_MODEL=$model
                  [[ -z $GPU_NVIDIA_ARCH || $GPU_NVIDIA_ARCH == unknown ]] &&
                      GPU_NVIDIA_ARCH=$(nvidia_arch_from_name "$model")
                  ;;
            1002) GPU_VENDOR_AMD=1
                  local arch
                  arch=$(amd_arch_from_name "$model")
                  [[ -z $GPU_AMD_ARCH || $GPU_AMD_ARCH == unknown ]] && GPU_AMD_ARCH=$arch
                  case $arch in rdna*|vega) GPU_VENDOR_AMD=1 ;; esac
                  ;;
            8086) GPU_VENDOR_INTEL=1 ;;
        esac
        GPU_MODELS+="${vendor}|${model}"$'\n'
    done < <(gpu_pci_devices)

    # 混合显卡（笔记本）：独显 + 核显
    local n=0
    n=$(printf '%s' "$GPU_MODELS" | grep -c '|' || true)
    [[ ${n:-0} -ge 2 ]] && GPU_HYBRID=1

    gpu_kernel_version
    gpu_mesa_version
    gpu_secure_boot_state

    # ---- NVIDIA 现状 ----
    if ((GPU_VENDOR_NVIDIA)); then
        GPU_NVIDIA_BRANCHES=$(nvidia_installed_branches)
        GPU_NVIDIA_LOADED=$(nvidia_loaded_version)

        if installed_pkgs_matching 'nvidia-driver-*-open' | grep -q .; then GPU_NVIDIA_OPEN=1; fi
        if [[ -x /usr/bin/nvidia-uninstall ]] || compgen -G '/etc/.nvidia*' >/dev/null 2>&1 ||
           [[ -d /usr/lib/nvidia/current ]]; then
            GPU_NVIDIA_RUNFILE=1
        fi
        local smi=""
        smi=$(nvidia-smi --query-gpu=driver_version,name --format=csv,noheader 2>/dev/null | head -n1 || true)
        if [[ -n $smi ]]; then
            GPU_NVIDIA_SMI_OK=1
            GPU_NVIDIA_SMI_VERSION=$(printf '%s' "$smi" | cut -d, -f1 | tr -d ' ' || true)
            local m2=""
            m2=$(printf '%s' "$smi" | cut -d, -f2- | sed 's/^ //' || true)
            [[ -n $m2 ]] && GPU_NVIDIA_MODEL="${m2}"
        fi
        if [[ -n $GPU_NVIDIA_LOADED ]]; then
            GPU_NVIDIA_ARCH=$(nvidia_arch_from_name "$GPU_NVIDIA_MODEL")
        fi
    fi

    # ---- AMD 现状 ----
    if ((GPU_VENDOR_AMD)); then
        if [[ -d $SYSFS_ROOT/module/amdgpu ]]; then
            GPU_AMD_DRIVER=amdgpu
        elif [[ -d $SYSFS_ROOT/module/radeon ]]; then
            GPU_AMD_DRIVER=radeon
        else
            GPU_AMD_DRIVER=none
        fi
        # 是否缺 firmware（内核日志里最常见的报错）
        local dmesg_out=""
        if command -v dmesg >/dev/null 2>&1; then
            dmesg_out=$(dmesg 2>/dev/null | grep -i 'amdgpu.*\(firmware\|failed\).*\(failed\|not found\|unable\)' | head -n3 || true)
            if [[ -z $dmesg_out ]] && ((EUID_IS_ROOT)); then
                dmesg_out=$(journalctl -k -b 2>/dev/null | grep -i 'amdgpu.*firmware' | head -n3 || true)
            fi
        fi
        [[ -n $dmesg_out ]] && GPU_AMD_FW_MISSING=1
    fi

    log_line "GPU: nvidia=$GPU_VENDOR_NVIDIA($GPU_NVIDIA_MODEL/$GPU_NVIDIA_ARCH, branches=[$GPU_NVIDIA_BRANCHES], loaded=$GPU_NVIDIA_LOADED, smi=$GPU_NVIDIA_SMI_OK) amd=$GPU_VENDOR_AMD($GPU_AMD_ARCH, drv=$GPU_AMD_DRIVER, fw_missing=$GPU_AMD_FW_MISSING) kernel=$GPU_KERNEL mesa=$GPU_MESA_VERSION sb=$GPU_SECURE_BOOT"
}

# 显卡现状的“体检段落”（--status 与 --gpu 共用）
print_gpu_report() {
    local _before=$STATUS_PROBLEMS
    say ""
    say "【显卡 / 驱动】"
    if ((!GPU_VENDOR_NVIDIA && !GPU_VENDOR_AMD && !GPU_VENDOR_INTEL)); then
        status_line info "没有检测到独立显卡（虚拟机或只有 CPU 渲染）"
        return 0
    fi
    local m
    while IFS='|' read -r _ m; do
        [[ -n ${m:-} ]] || continue
        status_line info "显卡型号：$m"
    done <<<"$GPU_MODELS"
    status_line info "内核 ${GPU_KERNEL}${GPU_MESA_VERSION:+ / Mesa ${GPU_MESA_VERSION}}"
    case $GPU_SECURE_BOOT in
        1) status_line warn "Secure Boot 已开启：第三方 NVIDIA 模块需要签名，装完可能要进 BIOS 关掉（脚本会提示）" ;;
        0) status_line ok "Secure Boot 未开启（装驱动不会有签名问题）" ;;
        *) status_line info "Secure Boot 状态未知" ;;
    esac
    if ((GPU_HYBRID)); then
        status_line info "检测到混合显卡（笔记本双显卡）：默认走核显，需要时用「用独立显卡运行」"
    fi

    if ((GPU_VENDOR_NVIDIA)); then
        local arch_name
        case $GPU_NVIDIA_ARCH in
            blackwell) arch_name="Blackwell（RTX 50 系）" ;;
            ada)       arch_name="Ada（RTX 40 系）" ;;
            ampere)    arch_name="Ampere（RTX 30 系）" ;;
            turing)    arch_name="Turing（RTX 20 / GTX 16 系）" ;;
            pascal)    arch_name="Pascal（GTX 10 系）" ;;
            *)         arch_name="未知" ;;
        esac
        status_line info "NVIDIA：${GPU_NVIDIA_MODEL:-未知型号}（${arch_name}）"
        if [[ -n ${GPU_NVIDIA_BRANCHES// /} ]]; then
            status_line info "已安装驱动大版本：${GPU_NVIDIA_BRANCHES}"
        fi
        if ((GPU_NVIDIA_SMI_OK)); then
            status_line ok "NVIDIA 驱动工作正常（nvidia-smi 可用，版本 ${GPU_NVIDIA_SMI_VERSION}）"
        elif [[ -n $GPU_NVIDIA_LOADED ]]; then
            status_line bad "NVIDIA 模块已加载（$GPU_NVIDIA_LOADED）但 nvidia-smi 不能用：典型的版本冲突 / API mismatch"
        elif [[ -n ${GPU_NVIDIA_BRANCHES// /} ]]; then
            status_line bad "装了 NVIDIA 驱动（${GPU_NVIDIA_BRANCHES}）但内核模块没有加载：重启后仍这样就是装坏了或和内核版本不匹配"
        else
            status_line bad "没有安装 NVIDIA 驱动（现在用的是开源的 nouveau，性能很差且 50 系基本不能用）"
        fi
        local nb
        nb=$(printf '%s' "$GPU_NVIDIA_BRANCHES" | wc -w)
        if ((nb > 1)); then
            status_line bad "同时装了 ${nb} 个版本的 NVIDIA 驱动（${GPU_NVIDIA_BRANCHES}）—— 这是「时好时坏 / 黑屏」的头号原因，需要只保留一个"
        fi
        if ((GPU_NVIDIA_RUNFILE)); then
            status_line warn "发现 NVIDIA 官方 .run 安装痕迹：它和 apt 安装的驱动混用必坏，建议先卸载 .run 版"
        fi
        if [[ $GPU_NVIDIA_ARCH == blackwell ]]; then
            if ((GPU_NVIDIA_OPEN == 0 && GPU_NVIDIA_SMI_OK)); then
                status_line warn "RTX 50 系必须使用 open 内核模块；闭源模块在 50 系上会「No devices were found」"
            fi
        fi
    fi

    if ((GPU_VENDOR_AMD)); then
        local a
        case $GPU_AMD_ARCH in
            rdna4)  a="RDNA4（RX 9000 系）" ;;
            rdna35) a="RDNA3.5（Strix 核显）" ;;
            rdna3)  a="RDNA3（RX 7000 系）" ;;
            rdna2)  a="RDNA2（RX 6000 系）" ;;
            rdna1)  a="RDNA（RX 5000 系）" ;;
            vega)   a="Vega" ;;
            *)      a="未知" ;;
        esac
        status_line info "AMD：${GPU_AMD_ARCH:+$a}"
        case $GPU_AMD_DRIVER in
            amdgpu) status_line ok "AMD 开源驱动 amdgpu 已加载（这是 AMD 官方推荐驱动）" ;;
            radeon) status_line bad "用的是老的 radeon 驱动：新卡必须用 amdgpu，否则性能差一半以上" ;;
            *)      status_line bad "amdGPU 内核模块没有加载（可能内核太老 / 显卡太新 / firmware 缺失）" ;;
        esac
        if ((GPU_AMD_FW_MISSING)); then
            status_line bad "内核日志里有 amdgpu 固件加载失败：需要更新 linux-firmware（和内核）"
        fi
        case $GPU_AMD_ARCH in
            rdna4)
                if ver_ge "$GPU_KERNEL_SHORT" "6.12"; then
                    status_line ok "内核版本满足 RDNA4 要求（≥ 6.12）"
                else
                    status_line bad "RDNA4（RX 9000 系）需要内核 ≥ 6.12，当前是 $GPU_KERNEL_SHORT：必须升级 HWE 内核"
                fi
                if [[ -n $GPU_MESA_VERSION ]] && ver_ge "$GPU_MESA_VERSION" "25.0"; then
                    status_line ok "Mesa 版本满足 RDNA4 要求（≥ 25.0）"
                else
                    status_line warn "RDNA4 需要 Mesa ≥ 25.0，当前是 ${GPU_MESA_VERSION:-未知}"
                fi
                ;;
            rdna3)
                if ver_ge "$GPU_KERNEL_SHORT" "6.0"; then
                    status_line ok "内核版本满足 RDNA3 要求（≥ 6.0）"
                else
                    status_line warn "RDNA3 建议内核 ≥ 6.0，当前是 $GPU_KERNEL_SHORT"
                fi
                ;;
        esac
    fi

    if ((GPU_VENDOR_INTEL)) && ((!GPU_VENDOR_NVIDIA && !GPU_VENDOR_AMD)); then
        status_line ok "Intel 核显：驱动在内核里，不需要额外安装"
    fi
    GPU_PROBLEMS=$((STATUS_PROBLEMS - _before))
    if ((GPU_PROBLEMS > 0)); then
        status_line info "运行 bash $0 --gpu 可以自动修复上面的问题"
    fi
}

# ---------------------------------------------------------------- 选择与安装
# 从 apt 里找出可用的 NVIDIA 驱动包（大版本从高到低）
nvidia_available_branches() {
    local names=""
    names=$(apt-cache search --names-only '^nvidia-driver-[0-9]+(-open)?$' 2>/dev/null |
        awk '{print $1}' || true)
    if [[ -z $names ]]; then
        names=$(apt-cache pkgnames nvidia-driver- 2>/dev/null | grep -E '^nvidia-driver-[0-9]+(-open)?$' || true)
    fi
    if [[ -z $names ]]; then
        printf '%s\n' "570 575 580 590 550 535"
        return 0
    fi
    printf '%s\n' "$names" | sed -nE 's/^nvidia-driver-([0-9]+).*/\1/p' | sort -unr | tr '\n' ' '
}

# 选择要装的驱动包：$1 = arch
nvidia_pick_driver() {
    local arch="$1"
    local -a avail=()
    local b
    read -r -a avail <<<"$(nvidia_available_branches)"
    local min=0
    case $arch in
        blackwell) min=570 ;;
        ada)       min=525 ;;
        *)        min=470 ;;
    esac
    # 老卡的“最高可用大版本”：NVIDIA 580 之后不再支持 Maxwell / Pascal / Volta，
    # 对这些卡硬装最新版会「装上了但模块加载不了」，所以要设上限。
    local max=999
    case $arch in
        pascal)  max=580 ;;
        unknown) max=580 ;;
    esac
    local best="" best_open=""
    for b in "${avail[@]}"; do
        [[ $b =~ ^[0-9]+$ ]] || continue
        ((b < min)) && continue
        ((b > max)) && continue
        if pkg_available "nvidia-driver-$b" && [[ -z $best ]]; then best="nvidia-driver-$b"; fi
        if pkg_available "nvidia-driver-$b-open" && [[ -z $best_open ]]; then best_open="nvidia-driver-$b-open"; fi
    done
    # Blackwell 只能用 open；其它情况优先普通版（Zorin 官方也推荐 proprietary）
    if [[ $arch == blackwell ]]; then
        [[ -n $best_open ]] && { printf '%s' "$best_open"; return 0; }
        # 退而求其次：server-open
        for b in "${avail[@]}"; do
            [[ $b =~ ^[0-9]+$ ]] || continue
            ((b < min)) && continue
            if pkg_available "nvidia-driver-$b-server-open"; then
                printf 'nvidia-driver-%s-server-open' "$b"; return 0
            fi
        done
        printf '%s' "${best_open:-}"
        return 0
    fi
    [[ -n $best ]] && { printf '%s' "$best"; return 0; }
    [[ -n $best_open ]] && { printf '%s' "$best_open"; return 0; }
    # 最后问 ubuntu-drivers
    if command -v ubuntu-drivers >/dev/null 2>&1; then
        local d
        d=$(ubuntu-drivers devices 2>/dev/null | awk '/recommended/ {print $3; exit}' || true)
        [[ -n $d ]] && { printf '%s' "$d"; return 0; }
    fi
    printf ''
}

# 驱动安装需要 recommends（xorg 驱动、nvidia-settings 等都在 recommends 里）
apt_install_driver() {
    local -a pkgs=("$@")
    ((${#pkgs[@]})) || return 0
    wait_apt_lock
    info "正在安装：${pkgs[*]}（体积较大，请耐心等待）"
    if run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --install-recommends \
        -o Acquire::Retries=3 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        "${pkgs[@]}"; then
        return 0
    fi
    warn "批量安装失败，尝试逐个安装并修复依赖……"
    local p
    for p in "${pkgs[@]}"; do
        run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --install-recommends \
            -o Acquire::Retries=3 "$p" || warn "装不上：$p"
    done
    run_root env DEBIAN_FRONTEND=noninteractive apt-get -f install -y || true
    return 0
}

# 确保 restricted / multiverse 组件存在（NVIDIA 驱动在 multiverse，Zorin 也在）
ensure_apt_components() {
    local f found=0
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -r $f ]] || continue
        if grep -qE '(^deb[[:space:]].*(multiverse|restricted))|^Components:.*(multiverse|restricted)' "$f" 2>/dev/null; then
            found=1; break
        fi
    done
    if ((found)); then
        return 0
    fi
    warn "软件源里没有启用 multiverse / restricted，NVIDIA 驱动装不上。"
    if ! ui_yesno "现在帮你启用吗？（会修改软件源文件，已备份）" y; then
        return 1
    fi
    local ubuntu_sources=""
    for f in /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list.d/*.sources; do
        [[ -f $f ]] || continue
        if grep -qE '^Components:.*main' "$f" 2>/dev/null; then
            backup_file "$f"
            run_root sed -i -E '/^Components:/ { /multiverse/! s/$/ multiverse/; /restricted/! s/$/ restricted/ }' "$f" || return 1
            ubuntu_sources=1
        fi
    done
    if [[ -z $ubuntu_sources ]]; then
        for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
            [[ -f $f ]] || continue
            backup_file "$f"
            run_root sed -i -E '/^deb(-src)? / { /multiverse/! s/$/ multiverse/; /restricted/! s/$/ restricted/ }' "$f" || return 1
        done
    fi
    apt_update
    ok "已启用 multiverse / restricted"
}

nvidia_purge_all() {
    local state="$STATE_DIR/gpu-removed-pkgs.txt"
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    installed_pkgs_matching 'nvidia-*' 'libnvidia-*' 'linux-modules-nvidia-*' 'linux-objects-nvidia-*' \
        'linux-signatures-nvidia-*' >"$state" 2>/dev/null || true
    if [[ ! -s $state ]]; then
        note "没有已安装的 NVIDIA 驱动包需要清理。"
        return 0
    fi
    info "将卸载以下 NVIDIA 相关包（冲突的根源）："
    sed 's/^/     /' "$state" | head -n 20
    local cnt
    cnt=$(wc -l <"$state" | tr -d ' ')
    ((cnt > 20)) && note "……共 $cnt 个"
    run_root env DEBIAN_FRONTEND=noninteractive apt-get purge -y 'nvidia-*' 'libnvidia-*' \
        'linux-modules-nvidia-*' 'linux-objects-nvidia-*' 'linux-signatures-nvidia-*' || return 1
    run_root rm -f /etc/modprobe.d/blacklist-nouveau.conf /etc/modprobe.d/nvidia-installer-disable-nouveau.conf 2>/dev/null || true
    run_root update-initramfs -u 2>/dev/null || true
    ok "旧 NVIDIA 驱动已清理干净"
}

fix_nvidia_conflicts() {
    local nb
    nb=$(printf '%s' "$GPU_NVIDIA_BRANCHES" | wc -w)
    if ((GPU_NVIDIA_RUNFILE)); then
        warn "检测到 NVIDIA 官方 .run 安装的驱动残留。"
        note "它和 apt 安装的驱动混在一起，是「装了驱动反而黑屏」的典型原因。"
        if ui_yesno "帮你卸载 .run 版驱动吗？（会执行 nvidia-uninstall，之后用 apt 装干净的）" y; then
            if command -v nvidia-uninstall >/dev/null 2>&1; then
                run_root nvidia-uninstall -s >/dev/null 2>&1 || run_root nvidia-installer --uninstall --silent >/dev/null 2>&1 || true
                ok "已尝试卸载 .run 版驱动"
            else
                warn "找不到 nvidia-uninstall，将只清理 apt 包（可能需要你手动删除 /usr/lib/nvidia）"
            fi
        fi
    fi
    if ((nb > 1)); then
        warn "发现 ${nb} 个版本的 NVIDIA 驱动同时安装：${GPU_NVIDIA_BRANCHES}"
        note "多个版本会互相覆盖内核模块，导致「时好时坏 / 分辨率不对 / 黑屏」。"
        return 0   # 统一交给 nvidia_purge_all 处理
    fi
    if [[ -n $GPU_NVIDIA_LOADED && -n $GPU_NVIDIA_BRANCHES ]] &&
       [[ $GPU_NVIDIA_LOADED != ${GPU_NVIDIA_BRANCHES// /}* ]]; then
        warn "内核里加载的驱动版本（$GPU_NVIDIA_LOADED）和安装的驱动版本（$GPU_NVIDIA_BRANCHES）不一致。"
        note "这是 API mismatch，必须重装一次驱动。"
    fi
    return 0
}

do_nvidia_driver() {
    say ""
    info "NVIDIA 显卡：${GPU_NVIDIA_MODEL:-未知型号}"
    local arch="$GPU_NVIDIA_ARCH"
    local target=""
    if [[ -n $NVIDIA_BRANCH ]]; then
        local forced=""
        if pkg_available "nvidia-driver-$NVIDIA_BRANCH"; then forced="nvidia-driver-$NVIDIA_BRANCH"; fi
        if [[ -z $forced ]] && pkg_available "nvidia-driver-$NVIDIA_BRANCH-open"; then
            forced="nvidia-driver-$NVIDIA_BRANCH-open"
        fi
        if [[ -z $forced ]] && pkg_available "nvidia-driver-$NVIDIA_BRANCH-server-open"; then
            forced="nvidia-driver-$NVIDIA_BRANCH-server-open"
        fi
        if [[ -z $forced ]]; then
            warn "指定的驱动版本 $NVIDIA_BRANCH 在软件源里不存在，改成自动选择。"
        else
            target="$forced"
            note "按你的要求使用指定版本：$target"
        fi
    fi
    if [[ -z $target ]]; then target=$(nvidia_pick_driver "$arch"); fi
    if [[ -z $target ]]; then
        warn "软件源里找不到适合这块卡的 NVIDIA 驱动。"
        note "可能是软件源没刷新，或者显卡太新（需要 NVIDIA 官方 PPA / 官方 .run 安装包）。"
        if ui_yesno "尝试添加 NVIDIA 官方 PPA（ppa:graphics-drivers/ppa）后再找一次吗？" y; then
            add_graphics_drivers_ppa
            target=$(nvidia_pick_driver "$arch")
        fi
    fi
    if [[ -z $target ]]; then
        err "仍然没有可用的驱动包。请手动到 NVIDIA 官网下载对应驱动，或在「软件和更新 → 附加驱动」里选择。"
        return 1
    fi

    # 计划说明
    say ""
    say "${C_BOLD}打算这样做：${C_RESET}"
    local n=1
    if ((GPU_NVIDIA_RUNFILE)) || [[ -n ${GPU_NVIDIA_BRANCHES// /} ]]; then
        say "  $n) 卸载现有的 NVIDIA 驱动（不管装了几个版本，全部清掉，避免冲突）"; n=$((n + 1))
    fi
    say "  $n) 安装 ${C_BOLD}${target}${C_RESET}"; n=$((n + 1))
    if [[ $arch == blackwell ]]; then
        say "     · RTX 50 系（Blackwell）必须用 open 内核模块，已自动选择对应版本"
    fi
    say "  $n) 重新生成启动镜像，并检查驱动是否正常"; n=$((n + 1))
    say "  $n) 提示你重启（不会自动重启）"
    if ((GPU_SECURE_BOOT == 1)); then
        say ""
        warn "Secure Boot 是开着的。Ubuntu 仓库里的驱动模块是签过名的，通常能直接加载；"
        note "如果重启后 nvidia-smi 仍然报错，需要进 BIOS 关掉 Secure Boot（Zorin 官方也这么建议）。"
    fi
    if ((GPU_HYBRID)); then
        note "这是双显卡笔记本：装好后默认用核显省电，玩游戏/渲染时可以用「用 NVIDIA 显卡运行」。"
    fi
    say ""
    if ! ui_yesno "按上面的计划执行吗？" y; then
        say "好的，没有做任何修改。"
        return 0
    fi

    ensure_apt_components || { warn "软件源缺少必要组件，停止。"; return 1; }
    ensure_state_dir

    step G1 "清理冲突的 NVIDIA 驱动"
    fix_nvidia_conflicts
    if ((GPU_NVIDIA_RUNFILE)) || [[ -n ${GPU_NVIDIA_BRANCHES// /} ]] ||
       installed_pkgs_matching 'nvidia-*' 'libnvidia-*' | grep -q .; then
        nvidia_purge_all || { err "卸载旧驱动失败，停止（系统没有进一步改动）"; return 1; }
    fi

    step G2 "安装 $target"
    local -a extra=()
    # 保证内核头文件和 DKMS 齐全（驱动编译需要）
    local hdr="linux-headers-${KERNEL_OVERRIDE:-$(uname -r)}"
    if ! pkg_installed "$hdr"; then
        extra+=("$hdr")
    fi
    pkg_installed dkms || extra+=(dkms)
    apt_install_driver "$target" "${extra[@]}" || true

    step G3 "验证"
    if ((DRY_RUN)); then
        note "[dry-run] 不做真实校验（真实运行时会检查 $target 是否装上）"
    elif ! pkg_installed "$target"; then
        err "$target 安装失败。系统里目前没有可用的 NVIDIA 驱动，但也没有被弄坏。"
        note "排查：运行 bash $0 --status 看「显卡 / 驱动」段落"
        note "可以试试换一个版本：bash $0 --gpu --nvidia-branch 580"
        return 1
    fi
    ok "驱动包已安装：$target"
    run_root update-initramfs -u >/dev/null 2>&1 || true
    if command -v nvidia-modprobe >/dev/null 2>&1; then
        run_root nvidia-modprobe -u -c 0 >/dev/null 2>&1 || true
    fi
    local v=""
    v=$(nvidia_loaded_version)
    if ((DRY_RUN)); then
        note "[dry-run] 跳过内核模块检查"
    elif [[ -n $v ]]; then
        ok "内核模块已加载，版本 $v"
    else
        note "内核模块要重启后才会加载（现在还没重启，这是正常的）。"
    fi

    # 记录，方便以后撤销/排查
    {
        echo "时间: $(date -Is)"
        echo "显卡: ${GPU_NVIDIA_MODEL:-未知}"
        echo "架构: $arch"
        echo "安装: $target"
        [[ -n $v ]] && echo "内核模块: $v"
    } >"$STATE_DIR/gpu-driver.txt" 2>/dev/null || true

    step G4 "完成"
    show_gpu_done "nvidia"
    return 0
}

add_graphics_drivers_ppa() {
    # 只在用户同意时添加；并且保证能撤销
    if ((DRY_RUN)); then print_dry "add-apt-repository ppa:graphics-drivers/ppa"; return 0; fi
    if ! command -v add-apt-repository >/dev/null 2>&1; then
        run_root apt-get install -y software-properties-common || return 1
    fi
    run_root add-apt-repository -y ppa:graphics-drivers/ppa || return 1
    apt_update
}

do_amd_driver() {
    say ""
    local a
    case $GPU_AMD_ARCH in
        rdna4)  a="RDNA4（RX 9000 系）" ;;
        rdna35) a="RDNA3.5" ;;
        rdna3)  a="RDNA3（RX 7000 系）" ;;
        rdna2)  a="RDNA2（RX 6000 系）" ;;
        rdna1)  a="RDNA（RX 5000 系）" ;;
        vega)   a="Vega" ;;
        *)      a="未知型号" ;;
    esac
    info "AMD 显卡：${a}"
    note "AMD 不需要单独装「驱动」——驱动就在内核里（amdgpu），真正要保证的是：内核够新、Mesa 够新、firmware 齐全。"

    local need_kernel=0 need_mesa=0 need_fw=0 need_blacklist=0
    case $GPU_AMD_ARCH in
        rdna4)
            ver_ge "$GPU_KERNEL_SHORT" "6.12" || need_kernel=1
            if [[ -z $GPU_MESA_VERSION ]] || ! ver_ge "$GPU_MESA_VERSION" "25.0"; then need_mesa=1; fi
            ;;
        rdna35)
            ver_ge "$GPU_KERNEL_SHORT" "6.10" || need_kernel=1
            ;;
        rdna3)
            ver_ge "$GPU_KERNEL_SHORT" "6.0" || need_kernel=1
            if [[ -n $GPU_MESA_VERSION ]] && ! ver_ge "$GPU_MESA_VERSION" "22.2"; then need_mesa=1; fi
            ;;
    esac
    ((GPU_AMD_FW_MISSING)) && need_fw=1
    [[ $GPU_AMD_DRIVER == radeon ]] && need_blacklist=1
    [[ $GPU_AMD_DRIVER == none ]] && need_kernel=1

    if ((!need_kernel && !need_mesa && !need_fw && !need_blacklist)); then
        ok "你的 AMD 显卡状态正常，不需要做任何事。"
        if [[ $GPU_AMD_DRIVER == amdgpu ]]; then
            note "amdgpu 已加载、内核和 Mesa 版本都够用。"
        fi
        return 0
    fi

    say ""
    say "${C_BOLD}打算这样做：${C_RESET}"
    local n=1
    if ((need_kernel)); then
        say "  $n) 安装/升级硬件支持内核（HWE）—— 新显卡必需"; n=$((n + 1))
    fi
    if ((need_fw)); then
        say "  $n) 更新 linux-firmware（补上显卡固件，解决 amdgpu 加载失败）"; n=$((n + 1))
    fi
    if ((need_mesa)); then
        say "  $n) 更新 Mesa 图形库（RDNA4 需要 ≥ 25.0）"; n=$((n + 1))
    fi
    if ((need_blacklist)); then
        say "  $n) 让新卡改用 amdgpu（不再用老的 radeon）"; n=$((n + 1))
    fi
    say "  $n) 提示你重启"
    say ""
    if ! ui_yesno "按上面的计划执行吗？" y; then
        say "好的，没有做任何修改。"
        return 0
    fi
    ensure_state_dir
    ensure_apt_components || true

    step A1 "更新内核 / 固件 / Mesa"
    local -a pkgs=()
    if ((need_kernel || need_fw)); then
        # 先刷新软件列表，HWE 内核在 -updates 里
        apt_update || true
        case $UBUNTU_CODENAME in
            noble)  pkg_available linux-generic-hwe-24.04 && pkgs+=(linux-generic-hwe-24.04) ;;
            jammy)  pkg_available linux-generic-hwe-22.04 && pkgs+=(linux-generic-hwe-22.04) ;;
            *)      pkg_available linux-generic-hwe-24.04 && pkgs+=(linux-generic-hwe-24.04) ;;
        esac
        pkgs+=(linux-firmware)
    fi
    if ((need_mesa)); then
        # 仓库里的 mesa 先升级；仍不够时再考虑 PPA
        run_root apt-get install -y --only-upgrade mesa-vulkan-drivers libgl1-mesa-dri libglx-mesa0 2>/dev/null || true
        gpu_mesa_version
        if [[ -z $GPU_MESA_VERSION ]] || ! ver_ge "$GPU_MESA_VERSION" "25.0"; then
            warn "仓库里的 Mesa 太旧（${GPU_MESA_VERSION:-未知}），RDNA4 需要 ≥ 25.0。"
            note "官方推荐用 kisak-mesa PPA（社区维护的 Mesa 新版本，稳定性可接受）。"
            if ui_yesno "添加 kisak-mesa PPA 并升级 Mesa 吗？（可以随时用 --gpu-undo-mesa 撤销）" y; then
                        if ((DRY_RUN)); then
                    print_dry "add-apt-repository ppa:kisak/kisak-mesa"
                elif ! interactive_on && ((!ASSUME_YES)); then
                    # 非交互且没有 --yes：不擅自添加第三方源
                    note "（非交互模式，跳过自动添加 PPA。需要时手动运行：sudo add-apt-repository ppa:kisak/kisak-mesa）"
                else
                    if ! command -v add-apt-repository >/dev/null 2>&1; then
                        run_root apt-get install -y software-properties-common || true
                    fi
                    run_root add-apt-repository -y ppa:kisak/kisak-mesa || true
                    printf 'ppa:kisak/kisak-mesa\n' >>"$STATE_DIR/mesa-ppa.txt" 2>/dev/null || true
                    apt_update || true
                    run_root apt-get install -y --only-upgrade mesa-vulkan-drivers libgl1-mesa-dri libglx-mesa0 || warn "Mesa 升级失败"
                    gpu_mesa_version
                fi
            fi
        fi
        # 32 位 Mesa（Steam / Wine 需要）
        if dpkg --print-foreign-architectures 2>/dev/null | grep -q i386; then
            pkgs+=(mesa-vulkan-drivers:i386)
        fi
    fi
    if ((${#pkgs[@]})); then
        apt_install "${pkgs[@]}"
    fi

    if ((need_blacklist)); then
        step A2 "改用 amdgpu 驱动"
        backup_file /etc/modprobe.d/radeon-blacklist.conf 2>/dev/null || true
        if ((DRY_RUN)); then
            print_dry "写 /etc/modprobe.d/radeon-blacklist.conf"
        else
            run_root tee /etc/modprobe.d/radeon-blacklist.conf >/dev/null <<'EOF' || true
# 由 LinuxChines 生成：新 AMD 显卡必须用 amdgpu，禁用老的 radeon
blacklist radeon
EOF
            run_root update-initramfs -u >/dev/null 2>&1 || true
        fi
        ok "已设置优先使用 amdgpu"
    fi

    step A3 "验证"
    local missing=0
    if ((need_kernel)); then
        if pkg_installed linux-generic-hwe-24.04 || pkg_installed linux-generic-hwe-22.04 || ((DRY_RUN)); then
            ok "HWE 内核已装好（重启后生效）"
        else
            warn "HWE 内核没装上，可能是软件源里没有（请先 apt update）"; missing=1
        fi
    fi
    if ((need_fw)); then
        ok "linux-firmware 已更新"
    fi
    if ((need_mesa)) && [[ -n $GPU_MESA_VERSION ]]; then
        note "当前 Mesa 版本：$GPU_MESA_VERSION"
    fi

    {
        echo "时间: $(date -Is)"
        echo "显卡: AMD ${a}"
        echo "内核: $GPU_KERNEL"
        echo "Mesa: ${GPU_MESA_VERSION:-未知}"
        echo "动作: kernel=$need_kernel fw=$need_fw mesa=$need_mesa blacklist=$need_blacklist"
    } >"$STATE_DIR/gpu-driver.txt" 2>/dev/null || true

    step A4 "完成"
    ((missing)) && warn "有项目没完成，重启后再运行一次 bash $0 --gpu 复查。"
    show_gpu_done "amd"
    return 0
}

show_gpu_done() {
    local kind="$1"
    say ""
    hr
    printf '%s\n' "${C_GREEN}${C_BOLD}🎉 显卡驱动处理完成！${C_RESET}"
    hr
    say "现在 ${C_BOLD}必须重启一次${C_RESET}，驱动才会真正生效："
    say "   · 开始菜单 → 电源 → 重启"
    say "   · 或者终端执行：sudo reboot"
    say ""
    say "${C_BOLD}重启后怎么确认成功：${C_RESET}"
    if [[ $kind == nvidia ]]; then
        say "   · 打开终端，输入 ${C_BOLD}nvidia-smi${C_RESET}：能看到显卡型号和显存占用就说明成功"
        say "   · 分辨率 / 刷新率正常，没有黑屏或闪烁"
        say "   · 如果黑屏：开机时在 GRUB 菜单选「Advanced options」→ 上一个内核，能救回来"
        say "   · 如果 nvidia-smi 报 couldn't communicate：先重启；还不行再运行一次 bash $0 --gpu"
        if ((GPU_SECURE_BOOT == 1)); then
            say "   · Secure Boot 开着且驱动加载失败 → 进 BIOS 关闭 Secure Boot"
        fi
        if ((GPU_HYBRID)); then
            say "   · 双显卡：需要时可以 ${C_BOLD}prime-select nvidia${C_BOLD}（性能模式）或 prime-select intel（省电）"
        fi
    else
        say "   · 终端输入 ${C_BOLD}glxinfo -B${C_RESET} 或 ${C_BOLD}vulkaninfo --summary${C_RESET} 看是否识别到显卡"
        say "   · ${C_BOLD}uname -r${C_RESET} 确认内核版本已经是新的（如 6.14 / 6.17）"
        say "   · 如果开机黑屏：GRUB 里选旧内核启动，然后运行 --status 看哪里不合适"
    fi
    say ""
    say "想撤销驱动改动？见 ${C_BOLD}bash $0 --help${C_RESET} 里的说明（驱动不会自动卸载，避免把系统弄坏）。"
    note "本次记录：$STATE_DIR/gpu-driver.txt"
    hr
    if ((!SKIP_REBOOT_PROMPT)) && interactive_on && ((!DRY_RUN)); then
        if ui_yesno "现在就重启吗？（默认不重启，你可以自己选时间）" n; then
            info "3 秒后重启……（Ctrl+C 取消）"
            sleep 3
            run_root systemctl reboot 2>/dev/null || run_root reboot
        else
            say "好的，记得稍后自己重启。"
        fi
    fi
}

# 撤销 kisak-mesa PPA
do_gpu_undo_mesa() {
    banner
    say "模式：撤销 Mesa 第三方软件源（kisak-mesa）"
    detect_os
    detect_target_user
    if [[ ! -f $STATE_DIR/mesa-ppa.txt ]]; then
        note "没有找到记录：本脚本没有添加过 Mesa 第三方源。"
        note "如果你的系统里有 ppa:kisak/kisak-mesa，可以手动移除："
        say "  sudo add-apt-repository --remove ppa:kisak/kisak-mesa && sudo apt update"
        return 0
    fi
    if ! ui_yesno "确定要移除 kisak-mesa PPA 吗？（之后 Mesa 会回到官方版本）" y; then
        say "已取消。"
        return 0
    fi
    if command -v add-apt-repository >/dev/null 2>&1; then
        run_root add-apt-repository -y --remove ppa:kisak/kisak-mesa || true
    else
        local x
        for x in /etc/apt/sources.list.d/kisak-ubuntu-kisak-mesa-*.list; do
            [[ -f $x ]] || continue
            backup_file "$x"
            run_root rm -f "$x"
        done
    fi
    rm -f "$STATE_DIR/mesa-ppa.txt" 2>/dev/null || true
    apt_update || true
    ok "已移除。当前 Mesa 版本：$(gpu_mesa_version 2>/dev/null; printf '%s' "${GPU_MESA_VERSION:-未知}")"
    note "如果需要，运行 sudo apt install --reinstall mesa-vulkan-drivers libgl1-mesa-dri 回到官方版本。"
}

# 显卡模式入口
do_gpu() {
    banner
    say "模式：${C_BOLD}显卡驱动安装 / 修复${C_RESET}（NVIDIA 40/50 系、AMD 全系列）"
    preflight_gpu
    hud_note_desktop_apps

    say ""
    print_gpu_report
    say ""

    if ((!GPU_VENDOR_NVIDIA && !GPU_VENDOR_AMD)); then
        if ((GPU_VENDOR_INTEL)); then
            ok "这台机器只有 Intel 核显，驱动在内核里，不需要安装任何东西。"
        else
            warn "没有检测到独立显卡（可能是虚拟机，或者显卡没被识别）。"
        fi
        return 0
    fi

    if ((GPU_VENDOR_NVIDIA && GPU_VENDOR_AMD)); then
        ui_choice "检测到 NVIDIA 和 AMD 两块显卡，要处理哪一个？" \
            "NVIDIA（${GPU_NVIDIA_MODEL:-未知型号}）" \
            "AMD（${GPU_AMD_ARCH:-未知型号}）" \
            "两个都要"
        case $CHOICE in
            1) do_nvidia_driver ;;
            2) do_amd_driver ;;
            *) do_nvidia_driver || true; do_amd_driver || true ;;
        esac
        return 0
    fi
    if ((GPU_VENDOR_NVIDIA)); then
        do_nvidia_driver
    else
        do_amd_driver
    fi
}

preflight_gpu() {
    step 0 "环境检查"
    detect_os
    detect_session
    detect_gpu
    ROOT_FREE_MB=$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}') || ROOT_FREE_MB=0
    [[ $ROOT_FREE_MB =~ ^[0-9]+$ ]] || ROOT_FREE_MB=0
    if ((UID != 0)); then
        if ! sudo -v 2>/dev/null; then
            die "需要管理员权限来安装驱动。请在终端里用你的账户运行本脚本，并输入密码。"
        fi
        ok "管理员权限正常"
    fi
    if ((ROOT_FREE_MB < 2000)); then
        warn "根分区剩余 ${ROOT_FREE_MB}MB：NVIDIA 驱动 + 内核更新大约需要 1.5~3GB。"
        if ! ui_yesno "空间可能不够，仍然继续吗？" n; then
            exit 1
        fi
    else
        ok "磁盘空间充足（剩余 ${ROOT_FREE_MB}MB）"
    fi
    if [[ $SESSION_TYPE == wayland ]] && ((GPU_VENDOR_NVIDIA)); then
        note "提示：NVIDIA 在 Wayland 下有时不如 X11 稳，出问题可以注销后选「Xorg / X11」会话。"
    fi
}

# 首次进入时的模式选择
choose_mode() {
    if interactive_on; then
        ui_choice "你想做什么？" \
            "安装 / 修复中文输入法（推荐先做这个）" \
            "安装 / 修复显卡驱动（NVIDIA 40/50 系、AMD 全系列）" \
            "两个都做（先输入法，再显卡驱动）" \
            "只体检，不修改系统"
        case $CHOICE in
            1) MODE=install ;;
            2) MODE=gpu ;;
            3) MODE=both ;;
            4) MODE=status ;;
        esac
    else
        MODE=install
    fi
}

# =============================================================================
#  十四、自检模式（不修改系统，供测试 & 用户排查）
# =============================================================================
run_self_test() {
    banner
    say "模式：自检（不修改系统，输入法 + 显卡一起看）"
    detect_os
    detect_session
    detect_im_state
    detect_gpu
    print_status
    print_gpu_report
    say ""
    if ((STATUS_PROBLEMS == 0)) && ((GPU_PROBLEMS == 0)); then
        say "${C_GREEN}结论：输入法和显卡都没有发现问题。${C_RESET}"
    else
        say "输入法问题可以运行：bash $0 --ime"
        say "显卡问题可以运行：bash $0 --gpu"
    fi
    say "自检完成。"
}

# =============================================================================
#  十五、入口
# =============================================================================
main() {
    MODE="install"
    parse_args "$@"
    init_log "$@"
    attach_tty_if_possible
    detect_target_user
    STATE_DIR="$TARGET_HOME/.local/state/$STATE_DIR_NAME"
    BACKUP_DIR="$STATE_DIR/backup-$(date +%Y%m%d-%H%M%S)"

    # 撤销 kisak-mesa PPA（只有加了才需要撤）
    if ((MESA_UNDO)); then
        do_gpu_undo_mesa
        return 0
    fi

    # 没有明确指定模式，而且用户是交互式运行：先问他今天想做什么
    if ((!MODE_EXPLICIT)) && [[ $MODE == install ]]; then
        if interactive_on; then
            banner
            detect_os
            say ""
            note "这个脚本现在能做两件事：中文输入法（fcitx5）和显卡驱动（N 卡 40/50 系、A 卡全系列）。"
            choose_mode
            if [[ $MODE != install && $MODE != status ]]; then
                detect_gpu
            fi
        fi
    fi

    case $MODE in
        install)   do_install ;;
        gpu)       do_gpu ;;
        both)      SKIP_REBOOT_PROMPT=1; do_install; say ""; SKIP_REBOOT_PROMPT=0; do_gpu ;;
        repair)    do_repair ;;
        status)    run_self_test ;;
        uninstall) do_uninstall ;;
        *)         die "未知模式：$MODE" ;;
    esac
}

main "$@"
