#!/usr/bin/env bash
# =============================================================================
#  LinuxChines · Linux Mint 中文输入法「一键傻瓜式」安装 / 修复脚本
# -----------------------------------------------------------------------------
#  项目主页 : https://github.com/elysianki4225-png/LinuxChines
#  适用系统 : Linux Mint 21.x / 22.x（Cinnamon / MATE / XFCE，X11 与 Wayland）
#             以及 Ubuntu 22.04 / 24.04（同源码包体系，理论可用）
#  许可证   : MIT
#  版本     : 1.0.0
# -----------------------------------------------------------------------------
#  用法（任选其一）：
#     bash install-zh-ime.sh               交互式安装（推荐，一路回车即可）
#     bash install-zh-ime.sh --repair      装完不能打字？一键自动修复
#     bash install-zh-ime.sh --status      只体检，不修改任何东西
#     bash install-zh-ime.sh --uninstall   卸载本脚本所做的修改（恢复备份）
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
readonly SCRIPT_VERSION="1.0.0"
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
            --repair|--fix) MODE=repair ;;
            --status|--check|--diagnose) MODE=status ;;
            --uninstall|--remove) MODE=uninstall ;;
            --install) MODE=install ;;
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
    elif [[ $OS_ID == ubuntu ]]; then
        IS_UBUNTU=1
        DISTRO_OK=1
    elif [[ $OS_ID == debian ]]; then
        IS_DEBIAN=1; : "$IS_DEBIAN"
        DISTRO_OK=1
    elif [[ $OS_BASE == *ubuntu* || $OS_BASE == *debian* ]]; then
        DISTRO_OK=1
    fi
    if ! command -v apt-get >/dev/null 2>&1; then
        die "这不是基于 APT 的系统（没找到 apt-get）。本脚本目前只支持 Linux Mint / Ubuntu / Debian。"
    fi
    if ((!DISTRO_OK)); then
        warn "未识别的系统：$OS_NAME $OS_VERSION（不是 Mint/Ubuntu/Debian）"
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
            *gnome*)    DESKTOP="gnome";    break ;;
        esac
    done
    if [[ -z $DESKTOP ]]; then
        if command -v cinnamon >/dev/null 2>&1; then DESKTOP="cinnamon"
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
        gnome)    dname="GNOME 桌面" ;;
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
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list; do
        [[ -r $f ]] || continue
        awk '/^deb(-src)? / && !/security/ {print $2; exit}' "$f" 2>/dev/null && return 0
    done
}

# 把 Ubuntu 官方源替换成国内镜像（失败则追加镜像源，不动原有结构）
switch_mirror_to() {
    local cand="$1" cand_sec="$2" f
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list; do
        [[ -f $f ]] || continue
        backup_file "$f" || true
        local tmp
        tmp=$(mktemp)
        sed -E \
            -e "s#https?://([a-zA-Z0-9.-]+/)?archive\.ubuntu\.com/ubuntu/?#${cand}#g" \
            -e "s#https?://([a-zA-Z0-9.-]+/)?security\.ubuntu\.com/ubuntu/?#${cand_sec}#g" \
            -e "s#https?://cn\.archive\.ubuntu\.com/ubuntu/?#${cand}#g" \
            "$f" >"$tmp" || { rm -f "$tmp"; continue; }
        if cmp -s "$f" "$tmp" 2>/dev/null; then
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
    done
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
    if ((!IS_UBUNTU && !IS_MINT)); then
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
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/official-package-repositories.list; do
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
        warn "检测到搜狗输入法：它是 fcitx4 时代的产物，在 Mint 上会导致「装了打不出字 / 卡死」。"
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

# ibus：只“停用”，不卸载（Mint 很多组件依赖它）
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
        ok "ibus 已停用自启动（没卸载，避免影响 Mint 其他组件）"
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

# Mint 自带的「输入法」设置 (mintlocale) 只认 ibus/fcitx，不认 fcitx5
warn_about_mint_input_method_app() {
    ((IS_MINT)) || return 0
    ((FCITX4_INSTALLED)) && return 0
    if command -v mintlocale-im >/dev/null 2>&1 || [[ -f /usr/lib/linuxmint/mintlocale/im.py ]]; then
        note "小提示：菜单里的「输入法」设置（mintlocale）只支持 ibus/fcitx4，不要用它来切换框架，"
        note "         本脚本已经用 im-config 设成 fcitx5 了。"
    fi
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
    say "${C_BOLD}Linux Mint 中文输入法 · 一键傻瓜式安装脚本 v$SCRIPT_VERSION${C_RESET}"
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
    if interactive_on && (( ! DRY_RUN )); then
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

    step U6 "重启输入法"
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
#  十四、自检模式（不修改系统，供测试 & 用户排查）
# =============================================================================
run_self_test() {
    banner
    say "模式：自检（不修改系统）"
    detect_os
    detect_session
    detect_im_state
    print_status
    say ""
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

    case $MODE in
        install)   do_install ;;
        repair)    do_repair ;;
        status)    run_self_test ;;
        uninstall) do_uninstall ;;
        *)         die "未知模式：$MODE" ;;
    esac
}

main "$@"
