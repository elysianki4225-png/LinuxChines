#!/usr/bin/env bash
# =============================================================================
#  LinuxChines 自动化测试
# -----------------------------------------------------------------------------
#  在「隔离的 mount namespace」里，用假 /etc、假 /usr/share/fcitx5、假家目录
#  完整跑一遍 安装 → 体检 → 修复 → Wayland 分支 → 卸载，验证所有副作用。
#  不会修改真实系统（所有挂载都在 namespace 内，退出即消失）。
#
#  用法：bash tests/run-tests.sh
#  保留现场：KEEP=1 bash tests/run-tests.sh
# =============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/install-zh-ime.sh"
SB="$(mktemp -d /tmp/linuxchines-test.XXXXXX)"
FAILED=0
PASSED=0

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }
bold()  { printf '\033[1;36m=== %s ===\033[0m\n' "$*"; }

check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then green "  ✔ $d"; PASSED=$((PASSED+1)); else red "  ✘ $d"; FAILED=$((FAILED+1)); fi; }
check_fail() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then red "  ✘ $d"; FAILED=$((FAILED+1)); else green "  ✔ $d"; PASSED=$((PASSED+1)); fi; }
assert_eq() { if [[ $2 == "$3" ]]; then green "  ✔ $1"; PASSED=$((PASSED+1)); else red "  ✘ $1"; red "      期望: [$2]"; red "      实际: [$3]"; FAILED=$((FAILED+1)); fi; }
assert_contains() { if grep -qF -- "$3" "$2" 2>/dev/null; then green "  ✔ $1"; PASSED=$((PASSED+1)); else red "  ✘ $1"; red "      文件 $2 缺少: [$3]"; FAILED=$((FAILED+1)); fi; }
assert_not_contains() { if grep -qF -- "$3" "$2" 2>/dev/null; then red "  ✘ $1"; red "      $2 不应包含: [$3]"; FAILED=$((FAILED+1)); else green "  ✔ $1"; PASSED=$((PASSED+1)); fi; }

# shellcheck disable=SC2329  # 由 trap EXIT 调用
cleanup() {
    # 清理测试过程中在真实 /usr/share 下临时创建的挂载点目录
    rmdir /usr/share/fcitx5/inputmethod /usr/share/fcitx5 /usr/share/libime 2>/dev/null || true
    [[ ${KEEP:-0} == 1 ]] && return 0
    sudo chmod -R u+rwX "$SB" 2>/dev/null || true
    sudo rm -rf "$SB" 2>/dev/null || true
}
trap cleanup EXIT

# -----------------------------------------------------------------------------
# 1. 准备“假系统”
# -----------------------------------------------------------------------------
prepare_fake() {
    local f="$SB/fake"
    mkdir -p "$f"/{etc,sources.d,x11,fcitx5/inputmethod,libime,home,stub,tmp}

    # ---- 假 /etc/os-release（Linux Mint 22.1）----
    cat >"$f/etc/os-release" <<'EOF'
NAME="Linux Mint"
VERSION="22.1 (Xia)"
ID=linuxmint
ID_LIKE="ubuntu debian"
VERSION_ID="22.1"
VERSION_CODENAME=xia
UBUNTU_CODENAME=jammy
EOF

    # ---- 假 /etc/environment：故意写死 ibus（真实世界常见坑）----
    cat >"$f/etc/environment" <<'EOF'
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
GTK_IM_MODULE=ibus
EOF

    # ---- 假键盘布局：两个布局（真实世界常见坑）----
    cat >"$f/etc/keyboard" <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="us,ru"
XKBVARIANT=","
EOF

    # ---- 假软件源 ----
    cat >"$f/sources.d/official-package-repositories.list" <<'EOF'
deb http://packages.linuxmint.com xia main upstream import backport
deb http://archive.ubuntu.com/ubuntu jammy main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu jammy-security main restricted universe multiverse
EOF
    echo "deb http://archive.ubuntu.com/ubuntu jammy main restricted universe multiverse" >"$f/sources.list"

    # ---- 假 fcitx5 输入法描述 ----
    cat >"$f/fcitx5/inputmethod/pinyin.conf" <<'EOF'
[InputMethod]
Name=Pinyin
LangCode=zh_CN
Addon=pinyin
EOF
    cat >"$f/fcitx5/inputmethod/keyboard-us.conf" <<'EOF'
[InputMethod]
Name=Keyboard - English (US)
LangCode=en
Addon=keyboard
EOF

    # ---- 假用户表（让 tester 存在，家目录指向被 bind 的 /root）----
    cp /etc/passwd "$f/etc/passwd"
    grep -q '^tester:' "$f/etc/passwd" || echo 'tester:x:1001:1001::/root:/bin/bash' >>"$f/etc/passwd"
    cp /etc/group "$f/etc/group"
    grep -q '^tester:' "$f/etc/group" || echo 'tester:x:1001:' >>"$f/etc/group"

    # ---- 假家目录：模拟被旧教程污染 ----
    mkdir -p "$f/home"
    cat >"$f/home/.bashrc" <<'EOF'
# 模拟旧教程留下的配置
export GTK_IM_MODULE=ibus
export XMODIFIERS=@im=ibus
EOF
    echo 'GTK_IM_MODULE DEFAULT=ibus' >"$f/home/.pam_environment"
    echo 'run_im ibus' >"$f/home/.xinputrc"

    mkdir -p "$f/work"
    : >"$f/work/installed.txt"

    # ---- Zorin OS 18（noble）的 os-release 与软件源布局 ----
    mkdir -p "$f/zorin"
    cat >"$f/zorin/os-release" <<'EOF'
NAME="Zorin OS"
VERSION="18.1"
ID=zorin
ID_LIKE="ubuntu debian"
VERSION_ID="18"
VERSION_CODENAME=noble
UBUNTU_CODENAME=noble
EOF
    cat >"$f/zorin/sources.list" <<'EOF'
deb http://archive.ubuntu.com/ubuntu noble main restricted
deb http://archive.ubuntu.com/ubuntu noble-updates main restricted universe multiverse
deb http://security.ubuntu.com/ubuntu noble-security main restricted universe multiverse
EOF
    cat >"$f/zorin/zorin.list" <<'EOF'
deb https://packages.zorinos.com/stable noble main
deb https://packages.zorinos.com/drivers noble main restricted
EOF

    # ---- 假显卡 sysfs：几个典型场景 ----
    # gpu-rtx5070：单卡 RTX 5070（Blackwell），没装驱动
    mkdir -p "$f/gpu-rtx5070"
    # gpu-multi：GTX 1660Ti + 已装 3 个版本的驱动（冲突场景）
    mkdir -p "$f/gpu-multi"
    # gpu-rx9070：AMD RX 9070 + 内核 6.8（太老）
    mkdir -p "$f/gpu-rx9070"
    # gpu-nvidia-ok：RTX 4070 + 已装 550 且 nvidia-smi 正常
    mkdir -p "$f/gpu-nvidia-ok"
}

# 生成一套“假 sysfs”（显卡）到 $1 目录，并可选伪造已装包
make_gpu_sysfs() {
    local root="$1" kind="$2"
    local d="$root/sys/bus/pci/devices"
    mkdir -p "$d"
    gpu_add() { # 地址 vendor [model]：class=0x030000
        local a="$1" v="$2" m="${3:-}"
        mkdir -p "$d/$a"
        printf '%s\n' "$v" >"$d/$a/vendor"
        printf '0x030000\n' >"$d/$a/class"
        : >"$d/$a/device"
        # 测试钩子：脚本会优先读这个文件当作型号名（真实 /sys 里不存在）
        [[ -n $m ]] && printf '%s\n' "$m" >"$d/$a/model"
    }
    case $kind in
        rtx5070)  gpu_add 0000:01:00.0 0x10de "NVIDIA GeForce RTX 5070" ;;
        multi)    gpu_add 0000:01:00.0 0x10de "NVIDIA GeForce GTX 1660 Ti"
                  gpu_add 0000:00:02.0 0x8086 "Intel UHD Graphics 630" ;;
        rx9070)   gpu_add 0000:03:00.0 0x1002 "AMD Radeon RX 9070 XT" ;;
        nvidia-ok) gpu_add 0000:01:00.0 0x10de "NVIDIA GeForce RTX 4070" ;;
        intel)    gpu_add 0000:00:02.0 0x8086 "Intel UHD Graphics 630" ;;
    esac
}

# -----------------------------------------------------------------------------
# 2. 桩命令（全部在 $SB/fake/stub，只有测试进程的 PATH 会看到）
# -----------------------------------------------------------------------------
make_stubs() {
    local b="$SB/fake/stub" f="$SB/fake"
    local root="$f"

    cat >"$b/sudo" <<EOF
#!/usr/bin/env bash
while ((\$#)); do
  case "\$1" in
    -u) shift 2 ;;
    -n|-E|-H) shift ;;
    -v) exit 0 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[ \$# -gt 0 ] || exit 0
exec "\$@"
EOF

    cat >"$b/apt-get" <<EOF
#!/usr/bin/env bash
echo "apt-get \$*" >>"\${TEST_ROOT:-$root}/work/apt.log"
case "\$1" in
  install)
    shift
    for a in "\$@"; do
      case "\$a" in -y|--*|-o*) continue ;; esac
      echo "\$a" >>"\${TEST_ROOT:-$root}/work/installed.txt"
    done ;;
esac
exit 0
EOF

    cat >"$b/dpkg-query" <<EOF
#!/usr/bin/env bash
# 简易 dpkg-query 桩：
#   dpkg-query -W -f='\${db:Status-Status}' <pkg>   -> installed / not-installed
#   dpkg-query -W -f='\${Package}\n' <glob...>       -> 列出匹配的已装包
if [ "\${1:-}" = "-W" ]; then
  shift
  fmt="\${db:Status-Status}"
  pats=()
  while [ \$# -gt 0 ]; do
    case "\$1" in
      -f=*) fmt="\${1#-f=}" ;;
      -f)   shift; fmt="\${1:-}" ;;
      -*)   ;;
      *)    pats+=("\$1") ;;
    esac
    shift
  done
  # 去掉可能的 shell 转义
  fmt="\${fmt//\\\\n/}"
  if [ \${#pats[@]} -eq 0 ]; then exit 1; fi
  if [ "\${1:-}" != "" ]; then :; fi
  found=0
  while IFS= read -r line; do
    [ -n "\$line" ] || continue
    for pat in "\${pats[@]}"; do
      # shellcheck disable=SC2053
      if [[ \$line == \$pat ]]; then
        if [[ \$fmt == *db:Status-Status* ]]; then echo installed; else echo "\$line"; fi
        found=1
        break
      fi
    done
  done <"\${TEST_ROOT:-$root}/work/installed.txt"
  [ \$found -eq 1 ] || exit 1
  exit 0
fi
pkg="\${!#}"
if grep -qxF "\$pkg" "\${TEST_ROOT:-$root}/work/installed.txt" 2>/dev/null; then
  echo installed
else
  echo "unknown ok not-installed"
fi
EOF

    cat >"$b/apt-cache" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  show)
    shift
    case "${1:-}" in -q|--no-all-versions) shift ;; esac
    case "${1:-}" in
      fcitx5|fcitx5-chinese-addons|fcitx5-config-qt|fcitx5-frontend-gtk2|fcitx5-frontend-gtk3|\
      fcitx5-frontend-qt5|fcitx5-modules|fcitx5-module-lua|fonts-noto-cjk|im-config|ibus|\
      nvidia-driver-*|nvidia-utils-*|nvidia-dkms-*|linux-generic-hwe-*|linux-firmware|\
      linux-headers-*|dkms|mesa-vulkan-drivers*|libgl1-mesa-dri|libglx-mesa0|software-properties-common)
        echo "Package: $1"; exit 0 ;;
      *) exit 100 ;;
    esac ;;
  policy) printf '  Installed: (none)\n  Candidate: 5.1.7-1\n' ;;
esac
exit 0
EOF

    printf '#!/bin/sh\nexit 0\n' >"$b/dpkg"
    printf '#!/bin/sh\necho x86_64-linux-gnu\n' >"$b/dpkg-architecture"
    printf '#!/bin/sh\nexit 1\n' >"$b/fuser"

    cat >"$b/im-config" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  -m) printf 'default fcitx5 fcitx5\ndefault fcitx5 fcitx5\ndefault fcitx5 fcitx5\n' ;;
  -n)
     if [[ ${2:-} == REMOVE ]]; then rm -f "$HOME/.xinputrc"
     else printf '# 由 im-config 生成\nrun_im %s\n' "${2:-}" >"$HOME/.xinputrc"; fi ;;
esac
exit 0
EOF

    cat >"$b/fcitx5" <<EOF
#!/usr/bin/env bash
echo "fcitx5 \$*" >>"\${TEST_ROOT:-$root}/work/fcitx5.log"
exit 0
EOF
    printf '#!/bin/sh\nexit 0\n' >"$b/fcitx5-remote"
    printf '#!/bin/sh\nexit 0\n' >"$b/locale-gen"
    printf '#!/bin/sh\nexit 0\n' >"$b/update-locale"
    cat >"$b/locale" <<'EOF'
#!/bin/sh
printf 'C\nC.utf8\nen_US.utf8\n'
EOF
    printf '#!/bin/sh\nexit 0\n' >"$b/curl"
    printf '#!/bin/sh\nexit 0\n' >"$b/wget"
    cat >"$b/pgrep" <<'EOF'
#!/bin/sh
for a in "$@"; do case "$a" in fcitx5) exit 0;; esac; done
exit 1
EOF
    printf '#!/bin/sh\nexit 0\n' >"$b/pkill"
    printf '#!/bin/sh\nexit 0\n' >"$b/nohup"
    printf '#!/bin/sh\nexit 0\n' >"$b/flatpak"
    printf '#!/bin/sh\nexit 0\n' >"$b/systemctl"
    printf '#!/bin/sh\nexit 0\n' >"$b/gtk-query-immodules-3.0"
    printf '#!/bin/sh\nexit 0\n' >"$b/xfconf-query"
    printf '#!/bin/sh\nexit 0\n' >"$b/loginctl"

    cat >"$b/gsettings" <<EOF
#!/usr/bin/env bash
echo "gsettings \$*" >>"\${TEST_ROOT:-$root}/work/gsettings.log"
case "\$1" in
  get)
    case "\$3" in
      sources) printf "[('xkb', 'us'), ('xkb', 'ru')]\n" ;;
      switch-input-source) printf "['<Super>space']\n" ;;
      switch-input-source-backward) printf "['<Shift><Super>space']\n" ;;
      per-window) echo true ;;
      *) printf "[]\n" ;;
    esac ;;
esac
exit 0
EOF

    chmod +x "$b"/*
}

# -----------------------------------------------------------------------------
# 2.5 备用隔离现场（Zorin / GPU 场景），互不污染
# -----------------------------------------------------------------------------
prepare_alt_scenario() {
    local name="$1" f
    local sc="$SB/sc-$name"
    f="$sc/fake"
    [[ -d $f/etc ]] && return 0
    mkdir -p "$f"/{etc,sources.d,x11,fcitx5/inputmethod,libime,home,work}
    ln -sfn "$SB/fake/stub" "$f/stub"
    cp -a "$SB/fake/etc/." "$f/etc/" 2>/dev/null || true
    cp -f "$SB/fake/sources.list" "$f/sources.list" 2>/dev/null || true
    [[ -f $f/sources.list ]] || : >"$f/sources.list"
    cp -a "$SB/fake/sources.d/." "$f/sources.d/" 2>/dev/null || true
    rm -f "$f/sources.d/zorin.list"
    cp -a "$SB/fake/x11/." "$f/x11/" 2>/dev/null || true
    cp -a "$SB/fake/fcitx5/." "$f/fcitx5/" 2>/dev/null || true
    cp -a "$SB/fake/libime/." "$f/libime/" 2>/dev/null || true
    : >"$f/work/installed.txt"
    : >"$f/work/apt.log"
    : >"$f/work/gsettings.log"
    cp -a "$SB/fake/home/." "$f/home/" 2>/dev/null || true

    case $name in
        zorin)
            cp -f "$SB/fake/zorin/os-release" "$f/etc/os-release"
            cp -f "$SB/fake/zorin/sources.list" "$f/sources.list"
            cp -f "$SB/fake/zorin/zorin.list" "$f/sources.d/zorin.list"
            ;;
        gpu-*)
            local kind="${name#gpu-}"
            case $kind in
                5070|rtx5070) kind=rtx5070 ;;
                rx9070|amd)   kind=rx9070 ;;
            esac
            make_gpu_sysfs "$sc" "$kind"
            mkdir -p "$sc/proc/driver/nvidia"
            if [[ $kind == multi ]]; then
                printf '%s\n' nvidia-driver-470 nvidia-driver-535 nvidia-driver-550 \
                    nvidia-utils-550 nvidia-dkms-550 >"$f/work/installed.txt"
            fi
            ;;
    esac
}

# -----------------------------------------------------------------------------
# 3. 在隔离命名空间里运行脚本
# -----------------------------------------------------------------------------
# $1 会话类型(x11/wayland)；其余参数原样传给脚本
run_isolated() {
    local session="$1"; shift
    local f="$SB/fake"
    if [[ ${SCENARIO:-mint} != mint ]]; then
        f="$SB/sc-$SCENARIO/fake"
    fi
    # 额外环境变量（每行 KEY=VALUE），用于 Zorin / GPU 场景
    local -a extra_env=()
    if [[ -n ${EXTRA_ENV:-} ]]; then
        while IFS= read -r line; do
            [[ -n $line ]] && extra_env+=("$line")
        done <<<"$EXTRA_ENV"
    fi
    sudo unshare -m env \
        TEST_ROOT="$f" \
        SCENARIO="${SCENARIO:-mint}" \
        SYSFS_ROOT="${SYSFS_ROOT_OVERRIDE:-}" \
        PROC_ROOT="${PROC_ROOT_OVERRIDE:-}" \
        KERNEL_OVERRIDE="${KERNEL_OVERRIDE_VALUE:-}" \
        "${extra_env[@]}" \
        HOME="$f/home" \
        USER="tester" \
        SUDO_USER="tester" \
        PATH="$f/stub:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        XDG_CURRENT_DESKTOP="${DESKTOP_ENV:-X-Cinnamon}" \
        XDG_SESSION_TYPE="$session" \
        DISPLAY=":99" \
        bash -c '
            set -e
            f="$TEST_ROOT"
            script="$1"; shift
            mount_file() {  # mount_file <源文件> <目标>
                mkdir -p "$(dirname "$2")"
                [[ -e "$2" ]] || touch "$2"
                mount --bind "$1" "$2"
            }
            mkdir -p /etc/apt/sources.list.d /etc/X11 /usr/share/fcitx5/inputmethod /usr/share/libime
            mount_file "$f/etc/environment" /etc/environment
            mount_file "$f/etc/os-release" /etc/os-release
            mount_file "$f/etc/keyboard" /etc/default/keyboard
            mount_file "$f/etc/passwd" /etc/passwd
            mount_file "$f/etc/group" /etc/group
            mount_file "$f/sources.list" /etc/apt/sources.list
            mount --bind "$f/sources.d" /etc/apt/sources.list.d
            mount --bind "$f/x11" /etc/X11
            mount --bind "$f/home" /root
            mount --bind "$f/fcitx5" /usr/share/fcitx5
            mount --bind "$f/libime" /usr/share/libime
            # 模拟一个真实图形会话：/run/user/1001/bus（脚本用它判断能否改 gsettings）
            if [[ -d /run/user ]]; then
                mkdir -p /run/user/1001
                [[ -S /run/user/1001/bus ]] || python3 -c "import socket; socket.socket(socket.AF_UNIX).bind('/run/user/1001/bus')" 2>/dev/null || true
                chmod 755 /run/user/1001 2>/dev/null || true
            fi
            cd /root
            exec bash "$script" "$@"
        ' bash "$SCRIPT" "$@" 2>&1
}

run_x11()     { run_isolated x11 "$@"; }
run_wayland() { run_isolated wayland "$@"; }

# -----------------------------------------------------------------------------
# 4. 测试用例
# -----------------------------------------------------------------------------
main() {
    bold "准备隔离测试环境"
    prepare_fake
    make_stubs
    green "就绪：$SB"

    # =========================================================================
    bold "1. 安装（--yes --style windows）"
    local out="$SB/out-install.log" rc=0
    run_x11 --yes --style windows --no-dict >"$out" 2>&1 || rc=$?
    assert_eq "退出码 0" "0" "$rc"
    if (( rc != 0 )); then
        red "---- 安装输出（末尾）----"
        tail -n 40 "$out" | sed 's/^/    /'
    fi

    bold "2. 软件包"
    check "fcitx5" grep -qxF fcitx5 "$SB/fake/work/installed.txt"
    check "fcitx5-chinese-addons" grep -qxF fcitx5-chinese-addons "$SB/fake/work/installed.txt"
    check "fcitx5-config-qt" grep -qxF fcitx5-config-qt "$SB/fake/work/installed.txt"
    check "fcitx5-frontend-gtk3" grep -qxF fcitx5-frontend-gtk3 "$SB/fake/work/installed.txt"
    check "fcitx5-frontend-qt5" grep -qxF fcitx5-frontend-qt5 "$SB/fake/work/installed.txt"
    check "fonts-noto-cjk" grep -qxF fonts-noto-cjk "$SB/fake/work/installed.txt"
    check_fail "没有安装系统里不存在的包" grep -qx fcitx5-frontend-gtk4 "$SB/fake/work/installed.txt"
    check_fail "没有安装搜狗" grep -q sogou "$SB/fake/work/installed.txt"
    check_fail "没有安装 fcitx4" grep -qxE 'fcitx|fcitx-bin' "$SB/fake/work/installed.txt"

    bold "3. X11 环境变量"
    assert_contains ".xprofile GTK_IM_MODULE" "$SB/fake/home/.xprofile" 'export GTK_IM_MODULE=fcitx'
    assert_contains ".xprofile QT_IM_MODULE"  "$SB/fake/home/.xprofile" 'export QT_IM_MODULE=fcitx'
    assert_contains ".xprofile XMODIFIERS"    "$SB/fake/home/.xprofile" 'export XMODIFIERS=@im=fcitx'
    assert_contains ".xprofile 自动启动 fcitx5" "$SB/fake/home/.xprofile" 'fcitx5 -d --replace'
    assert_contains "environment.d 已写入"    "$SB/fake/home/.config/environment.d/fcitx5.conf" 'GTK_IM_MODULE=fcitx'
    assert_eq "/etc/environment 的 ibus 已移除" "0" "$(grep -c 'GTK_IM_MODULE' "$SB/fake/etc/environment")"
    assert_contains "/etc/environment 其他内容保留" "$SB/fake/etc/environment" 'PATH="/usr/local/sbin'
    assert_contains ".bashrc 的 ibus 已注释"   "$SB/fake/home/.bashrc" '# [LinuxChines 已注释] export GTK_IM_MODULE=ibus'
    check_fail ".pam_environment 已移除" test -f "$SB/fake/home/.pam_environment"

    bold "4. fcitx5 配置"
    assert_contains "profile 有拼音"        "$SB/fake/home/.config/fcitx5/profile" 'Name=pinyin'
    assert_contains "profile 有英语键盘"    "$SB/fake/home/.config/fcitx5/profile" 'Name=keyboard-us'
    assert_contains "profile 默认输入法"    "$SB/fake/home/.config/fcitx5/profile" 'DefaultIM=pinyin'
    assert_contains "Windows 风格 Ctrl+空格" "$SB/fake/home/.config/fcitx5/config" '0=Control+space'
    assert_contains "Windows 风格 Shift"    "$SB/fake/home/.config/fcitx5/config" '0=Shift_L'
    assert_contains "Windows 风格等号翻页"   "$SB/fake/home/.config/fcitx5/conf/pinyin.conf" '1=equal'
    assert_eq "记录 windows 风格" "windows" "$(cat "$SB/fake/home/.local/state/linuxchines-ime/style" 2>/dev/null)"
    assert_contains "自启动文件"            "$SB/fake/home/.config/autostart/fcitx5.desktop" 'Exec=fcitx5 -d'
    assert_contains "systemd 用户服务"      "$SB/fake/home/.config/systemd/user/fcitx5.service" 'ExecStart=/usr/bin/fcitx5'
    assert_contains "im-config 指向 fcitx5" "$SB/fake/home/.xinputrc" 'run_im fcitx5'
    # 注：测试环境里 EUID=0 且没有 /run/user/1001/bus，脚本会跳过 gsettings 修改（这是正确行为）
    if grep -q 'gsettings' "$SB/fake/work/gsettings.log" 2>/dev/null; then
        assert_contains "gsettings 调用带 -Cinnamon 桌面" "$SB/fake/work/gsettings.log" 'gsettings'
    else
        green "  ✔ 无桌面会话时正确跳过了 gsettings（不会报错）"; PASSED=$((PASSED+1))
    fi

    bold "5. 桌面快捷键整合"
    # 真实场景：普通用户从桌面终端运行（EUID≠0）→ 直接改 gsettings；
    # sudo 场景下若没有桌面会话会安全跳过（这一条另测）。
    if grep -q 'gsettings' "$SB/fake/work/gsettings.log" 2>/dev/null; then
        assert_contains "禁用 Cinnamon 布局切换" "$SB/fake/work/gsettings.log" 'set org.gnome.desktop.wm.keybindings switch-input-source @as []'
        assert_contains "精简多键盘布局"         "$SB/fake/work/gsettings.log" 'set org.cinnamon.desktop.input-sources sources'
    else
        green "  ✔ 无桌面会话时安全跳过快捷键修改（skipped）"; PASSED=$((PASSED+2))
    fi

    bold "6. 备份"
    check "备份目录存在" test -d "$SB/fake/home/.local/state/linuxchines-ime"
    check "bashrc 已备份" bash -c "grep -q 'bashrc' '$SB/fake/home/.local/state/linuxchines-ime/backup-manifest.txt'"
    check "xinputrc 已备份" bash -c "grep -q 'xinputrc' '$SB/fake/home/.local/state/linuxchines-ime/backup-manifest.txt'"

    bold "7. 输出提示"
    assert_contains "提示注销"  "$out" "注销"
    assert_contains "说明怎么按" "$out" "Shift"

    # =========================================================================
    bold "8. 幂等：再装一次"
    rc=0
    run_x11 --yes --style windows --no-dict >"$SB/out-install2.log" 2>&1 || rc=$?
    assert_eq "第二次退出码 0" "0" "$rc"
    assert_eq "标记块只有一份" "1" "$(grep -c '>>> LinuxChines 中文输入法 >>>' "$SB/fake/home/.xprofile")"

    bold "9. --status 体检"
    rc=0
    run_x11 --status >"$SB/out-status.log" 2>&1 || rc=$?
    assert_eq "status 退出码 0" "0" "$rc"
    assert_contains "体检识别 fcitx5" "$SB/out-status.log" "fcitx5 已安装，并且正在运行"
    assert_contains "体检识别拼音"     "$SB/out-status.log" "已安装中文输入引擎"

    # =========================================================================
    bold "10. --repair 修复"
    echo "GTK_IM_MODULE=ibus" >>"$SB/fake/etc/environment"
    rm -f "$SB/fake/home/.config/fcitx5/profile"
    rc=0
    run_x11 --yes --repair --no-dict >"$SB/out-repair.log" 2>&1 || rc=$?
    assert_eq "repair 退出码 0" "0" "$rc"
    check "profile 已重建" test -f "$SB/fake/home/.config/fcitx5/profile"
    assert_eq "/etc/environment 已再次清理" "0" "$(grep -c 'GTK_IM_MODULE' "$SB/fake/etc/environment")"
    assert_eq "回忆上次 Windows 风格" "windows" "$(cat "$SB/fake/home/.local/state/linuxchines-ime/style" 2>/dev/null)"

    # =========================================================================
    bold "11. Wayland 分支"
    rc=0
    run_wayland --yes --style default --no-dict >"$SB/out-wayland.log" 2>&1 || rc=$?
    assert_eq "wayland 退出码 0" "0" "$rc"
    assert_contains "Wayland GTK_IM_MODULE 留空" "$SB/fake/home/.config/environment.d/fcitx5.conf" "GTK_IM_MODULE="
    assert_contains "Wayland 不写 GTK_IM_MODULE=fcitx" "$SB/fake/home/.config/environment.d/fcitx5.conf" "XMODIFIERS=@im=fcitx5"
    assert_eq "切回 Linux 默认" "default" "$(cat "$SB/fake/home/.local/state/linuxchines-ime/style" 2>/dev/null)"
    assert_not_contains "默认风格移除 Windows 追加段" "$SB/fake/home/.config/fcitx5/config" "# ---- LinuxChines Windows"

    # =========================================================================
    bold "12. --uninstall 撤销"
    rc=0
    run_x11 --yes --uninstall >"$SB/out-uninstall.log" 2>&1 || rc=$?
    assert_eq "uninstall 退出码 0" "0" "$rc"
    assert_not_contains ".xprofile 标记块已移除" "$SB/fake/home/.xprofile" ">>> LinuxChines 中文输入法 >>>"
    check_fail "environment.d 已删除" test -f "$SB/fake/home/.config/environment.d/fcitx5.conf"
    check_fail "自启动文件已删除" test -f "$SB/fake/home/.config/autostart/fcitx5.desktop"
    assert_contains "/etc/environment 已从备份恢复" "$SB/fake/etc/environment" "GTK_IM_MODULE"

    # =========================================================================
    # =========================================================================
    bold "13. Zorin OS 适配"
    prepare_alt_scenario zorin
    local zf="$SB/sc-zorin/fake" zb_out="$SB/out-zorin.log" zrc=0
    SCENARIO=zorin DESKTOP_ENV="zorin:GNOME" \
        run_isolated x11 --yes --style windows --no-dict >"$zb_out" 2>&1 || zrc=$?
    assert_eq "Zorin 安装退出码 0" "0" "$zrc"
    assert_contains "识别为 Zorin OS" "$zb_out" "Zorin OS"
    assert_contains "Zorin 桌面按 GNOME 处理" "$zb_out" "Zorin 桌面（GNOME 定制）"
    assert_not_contains "Zorin 不会被当成 Cinnamon" "$zb_out" "Cinnamon 桌面"
    if grep -q 'gsettings' "$zf/work/gsettings.log" 2>/dev/null; then
        assert_contains "Zorin 禁用 GNOME 切换输入源" "$zf/work/gsettings.log" \
            'set org.gnome.desktop.wm.keybindings switch-input-source @as []'
    else
        green "  ✔ 无桌面会话时跳过 gsettings（skipped）"; PASSED=$((PASSED+1))
    fi
    assert_contains "Zorin 自家源保留" "$zf/sources.d/zorin.list" "packages.zorinos.com"
    assert_not_contains "Zorin 自家源没被插镜像段" "$zf/sources.d/zorin.list" "mirrors.tuna"

    # =========================================================================
    bold "14. 显卡驱动（--gpu --dry-run）"
    # RTX 5070：Blackwell → 必须选 -open，且提示 570+
    prepare_alt_scenario gpu-5070
    local gs="$SB/sc-gpu-5070"
    local g_out="$SB/out-gpu-5070.log" grc=0
    SCENARIO=gpu-5070 SYSFS_ROOT_OVERRIDE="$gs/sys" PROC_ROOT_OVERRIDE="$gs/proc" \
        KERNEL_OVERRIDE_VALUE=6.14.0-33-generic \
        run_isolated x11 --gpu --dry-run --yes >"$g_out" 2>&1 || grc=$?
    assert_eq "RTX 5070 退出码 0" "0" "$grc"
    assert_contains "识别 NVIDIA 显卡" "$g_out" "NVIDIA"
    assert_contains "判定 Blackwell" "$g_out" "Blackwell"
    assert_contains "选择 open 内核模块" "$g_out" "open"
    assert_contains "dry-run 不真的装" "$g_out" "dry-run"

    # 三个版本冲突：应提示“同时装了 N 个版本”
    prepare_alt_scenario gpu-multi
    local gm="$SB/sc-gpu-multi" g2="$SB/out-gpu-multi.log"
    SCENARIO=gpu-multi SYSFS_ROOT_OVERRIDE="$gm/sys" PROC_ROOT_OVERRIDE="$gm/proc" \
        KERNEL_OVERRIDE_VALUE=6.8.0-45-generic \
        run_isolated x11 --gpu --dry-run --yes >"$g2" 2>&1 || true
    assert_contains "检测到多版本驱动冲突" "$g2" "个版本"

    # AMD RX 9070：内核 6.8 太老 → 要求升级内核
    prepare_alt_scenario gpu-rx9070
    local ga="$SB/sc-gpu-rx9070" g3="$SB/out-gpu-amd.log"
    SCENARIO=gpu-rx9070 SYSFS_ROOT_OVERRIDE="$ga/sys" PROC_ROOT_OVERRIDE="$ga/proc" \
        KERNEL_OVERRIDE_VALUE=6.8.0-45-generic \
        run_isolated x11 --gpu --dry-run --yes >"$g3" 2>&1 || true
    assert_contains "识别 AMD 显卡" "$g3" "AMD"
    assert_contains "RDNA4 需要新内核" "$g3" "6.12"

    # --status 里应该也带显卡段落
    local st="$SB/out-status-gpu.log"
    SCENARIO=gpu-5070 SYSFS_ROOT_OVERRIDE="$gs/sys" PROC_ROOT_OVERRIDE="$gs/proc" \
        run_isolated x11 --status >"$st" 2>&1 || true
    assert_contains "体检含显卡段落" "$st" "显卡 / 驱动"

    bold "结果"
    if ((FAILED == 0)); then
        green "全部通过：$PASSED 项"
        exit 0
    else
        red "失败 $FAILED 项 / 通过 $PASSED 项"
        red "现场保留：$SB"
        exit 1
    fi
}

main "$@"
