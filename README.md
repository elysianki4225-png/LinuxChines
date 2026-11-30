# LinuxChines · 中文输入法 + 显卡驱动 一键安装

> 给 **Linux Mint / Zorin OS / Ubuntu**（22.04 / 24.04 系）新装系统用的傻瓜式脚本。
> 能装中文输入法，也能修显卡驱动（N 卡 40/50 系、A 卡全系列）；
> 装歪了能一键修复，不想要了能一键还原。

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/elysianki4225-png/LinuxChines/main/install-zh-ime.sh)"
```

运行后先问你「装输入法还是显卡驱动」，直接回车就是装输入法。

> 打不开 raw.githubusercontent.com？用下面的「离线用法」，或者先把文件下载下来再运行。

---

## 它现在能做两件事

运行脚本后，它会先问你想做什么：

```
你想做什么？
  1) 安装 / 修复中文输入法（推荐先做这个）
  2) 安装 / 修复显卡驱动（NVIDIA 40/50 系、AMD 全系列）
  3) 两个都做（先输入法，再显卡驱动）
  4) 只体检，不修改系统
```

也可以直接用参数跳过提问：

```bash
bash install-zh-ime.sh --ime     # 只弄中文输入法
bash install-zh-ime.sh --gpu     # 只弄显卡驱动
bash install-zh-ime.sh --both    # 两个都弄
bash install-zh-ime.sh --status  # 只体检（输入法 + 显卡都看）
```

---

## 显卡驱动部分

### 能解决什么

| 你的情况 | 脚本会做什么 |
| --- | --- |
| **N 卡 RTX 40/50 系，没装驱动** | 自动识别型号，选出对应版本的驱动装上（50 系必须用 `-open` 内核模块，脚本自动选） |
| **装了好几个版本的驱动**（最常见！） | 先全部彻底 `purge` 掉，再只装一个干净版本 —— 多版本并存是「时好时坏 / 黑屏 / 分辨率不对」的头号原因 |
| **装了驱动但 `nvidia-smi` 报错**（couldn't communicate / API mismatch） | 判定为版本冲突，重装一遍并检查内核模块是否真的加载 |
| **以前用 NVIDIA 官方 `.run` 装过** | 检测出 `.run` 残留（它和 apt 装的一起用必坏），引导你先卸掉 |
| **A 卡新卡（RX 9000 系）没驱动** | AMD 驱动在内核里，真正缺的是**内核版本 + Mesa + 固件**，脚本按需升级 HWE 内核、`linux-firmware`、Mesa |
| **A 卡加载了老 `radeon` 驱动** | 改成 `amdgpu`（新卡必须用这个，否则性能差一半） |
| **Secure Boot 开着** | 提前告诉你可能加载不了模块，并给出关闭步骤 |
| **笔记本双显卡** | 说明装完怎么用 `prime-select` 切性能 / 省电 |

### 怎么用

```bash
bash install-zh-ime.sh --gpu                 # 自动检测 + 自动选驱动
bash install-zh-ime.sh --gpu --dry-run       # 先看它会做什么，不动系统
bash install-zh-ime.sh --gpu --nvidia-branch 580   # 指定驱动大版本
bash install-zh-ime.sh --gpu-undo-mesa       # 撤销 kisak-mesa 软件源
```

流程永远是这样的：**检测 → 打印报告 → 告诉你要做什么 → 你确认 → 才动手**。
装完只提示你重启，**不会自动重启**。

### 各代 N 卡的驱动对应关系

| 显卡 | 架构 | 需要的驱动 | 说明 |
| --- | --- | --- | --- |
| RTX 50 系（5060~5090） | Blackwell | **570 以上 + 必须 `-open`** | 闭源模块在 50 系上会报 `No devices were found` |
| RTX 40 系（4060~4090） | Ada | 525 以上，`-open` 也可以 | 脚本优先选普通版（Zorin 官方也推荐 proprietary） |
| RTX 30 / 20 系、GTX 16 系 | Ampere / Turing | 470 以上 | |
| GTX 10 系 | Pascal | 470 ~ 580 | 580 之后不再支持，脚本自动设上限 |

### A 卡各代的要求

| 显卡 | 架构 | 内核 | Mesa |
| --- | --- | --- | --- |
| RX 9000 系（9070 / 9060） | RDNA4 | **≥ 6.12** | **≥ 25.0** |
| RX 7000 系 | RDNA3 | ≥ 6.0 | ≥ 22.2 |
| RX 6000 / 5000 系 | RDNA2 / 1 | 系统自带即可 | 系统自带即可 |

> RX 9000 系在 Mint 22 / Zorin 17 这种老底子上**必须要新内核**。
> 脚本会装 HWE 内核；如果仓库里的 Mesa 还不够新，会问你要不要加 `kisak-mesa` PPA
> （可以随时 `--gpu-undo-mesa` 撤销）。

### 安全说明

- 驱动操作全部支持 `--dry-run` 预演
- 卸载会先列清单、再执行，已装的包名记录在 `~/.local/state/linuxchines-ime/gpu-removed-pkgs.txt`
- 不做 `.run` 安装（它和 apt 混装最容易坏），只引导你自己删
- 卸载脚本**不会**卸载显卡驱动（那样可能直接黑屏），只清理脚本加的软件源

---

## 支持的发行版

| 发行版 | 输入法 | 显卡驱动 | 备注 |
| --- | --- | --- | --- |
| **Linux Mint 21.x / 22.x** | ✅ | ✅ | Cinnamon / MATE / XFCE |
| **Zorin OS 16 / 17 / 18.x** | ✅ | ✅ | GNOME 定制桌面，已按 GNOME 处理快捷键；自家 `packages.zorinos.com` 源不会被改 |
| **Ubuntu 22.04 / 24.04** | ✅ | ✅ | 同源代码 |
| Pop!\_OS、其它 Ubuntu 衍生版 | ✅ 理论可用 | ✅ | 按 `ID_LIKE=ubuntu` 识别 |
| Debian | ⚠️ 未充分测试 | ⚠️ | 软件包名可能不同 |

Zorin 上特别处理了这些点：

- `/etc/os-release` 里 `ID=zorin`，脚本能正确识别并显示「Zorin OS」
- Zorin 用 `XDG_CURRENT_DESKTOP=zorin:GNOME`，会走 **GNOME 的快捷键冲突处理**（禁用 `Super+Space` 切输入源）
- Zorin 的软件源是 `sources.list.d/zorin.list` + `archive.ubuntu.com`，换国内镜像时**只改 Ubuntu 源，不动 Zorin 自家源**
- Zorin 的「语言支持」可能弹窗要把框架改回 ibus，脚本会提示你忽略
- Zorin 的「附加驱动」和本脚本的 `--gpu` 是同一件事，用其中一个就行

---

## 为什么需要它

在 Linux Mint 上装中文输入法，官方和网上教程几乎都会让人踩坑：

| 常见坑 | 后果 | 本脚本怎么处理 |
| --- | --- | --- |
| 用「输入法」设置面板装 fcitx4 | Mint 22.x 上会装出 **fcitx4**，切键盘布局直接卡死 | 装 fcitx5，并把 fcitx4 残留清干净 |
| 同时装了 fcitx4 和 fcitx5 | 互相抢键、候选框不出现 | 自动检测并卸载 fcitx4 |
| 装了搜狗输入法 | 依赖 fcitx4，装完打不出字 | 询问后卸载，清掉 `~/.config/SogouPY*` |
| 抄了旧教程的 `GTK_IM_MODULE=ibus` | 环境变量互相打架，输入法永远起不来 | 统一改成 fcitx5 的正确变量，并清掉旧变量 |
| 忘了配置自启动 / 环境变量 | 重启后输入法不见了 | 环境变量 + 自启动 + im-config 一次配齐 |
| Wayland 下照抄 X11 教程 | 候选框乱飘或者打不出字 | 根据 X11 / Wayland 自动写不同配置 |
| 中文候选框显示方块 | 缺中文字体 | 自动装 `fonts-noto-cjk` 并生成 `zh_CN.UTF-8` |
| 用的是 Flatpak 版微信 / QQ / Chrome | 打不出中文 | 自动给 Flatpak 打通输入法 |
| 装完发现和 Windows 手感不一样 | Ctrl+空格 / Shift 用不顺手 | **最后会问你是不是 Windows 用户，要不要改成 Windows 习惯** |

（以上是输入法部分。显卡驱动部分见上一节。）

所有被改动的文件都会先备份，`--uninstall` 可以一键还原。

---

## 三种用法

### 1. 在线一键（推荐）

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/elysianki4225-png/LinuxChines/main/install-zh-ime.sh)"
```

脚本会自己请求 `sudo` 权限，然后**全程只需要按回车**（最后会问你两个问题）。

### 2. 下载后运行（更稳妥，能看清代码）

```bash
curl -fLo install-zh-ime.sh \
  https://raw.githubusercontent.com/elysianki4225-png/LinuxChines/main/install-zh-ime.sh
bash install-zh-ime.sh
```

### 3. 完全离线

把 `install-zh-ime.sh` 拷到 U 盘，在目标机器上：

```bash
bash install-zh-ime.sh
```

脚本只依赖系统自带的 `bash` / `apt`，不需要 Git、不需要 Python。

---

## 它会问你什么

全程只有两个问题（都有推荐答案，直接回车即可）：

1. **「顺便安装增强词库吗？」** —— 约 36MB 的维基百科中文词库，装了好处是生僻词、人名、地名更容易打出来。默认询问。
2. **「你是从 Windows 过来的吗？要不要把切换习惯改成和 Windows 一样？」** —— 这是本脚本的必备功能，见下一节。

其它时候它都在自己干活。

---

## Windows 用户请注意

安装到最后，脚本会问你：

```
你以前是用 Windows 打字的吗？
要不要把「切换中英文 / 输入法」的快捷键改成 Windows 的习惯？
  1) 要，改成 Windows 习惯（推荐给 Windows 用户）
  2) 不用，保持 Linux 默认
```

选「要」之后会变成：

| 操作 | Windows 习惯（本脚本设置） | Linux 默认 |
| --- | --- | --- |
| 中英文切换 | **Shift** | Ctrl+空格 |
| 呼出输入法列表 | Ctrl+空格 | Ctrl+空格 |
| 上/下一页候选词 | ↑ / ↓（也可以 - / =） | ↑ / ↓ |
| 候选词个数 | 7 个 | 7 个 |

同时会把 Cinnamon 自带的「切换键盘布局」快捷键（`Super+Space`）禁用掉，
因为那个快捷键会和 fcitx5 抢按键——**这是 Mint 上「按了没反应」最常见的原因**。

选择会被记住：以后运行 `--repair` 不会把你改回 Linux 风格；
想换回来随时可以 `bash install-zh-ime.sh --style default`。

---

## 装完之后

1. **注销一次再登录**（或者重启）。环境变量只在登录时读取，这一步不能省。
2. 屏幕右下角出现一个小键盘图标，说明 fcitx5 已经在跑了。
3. 点托盘图标 →「配置」可以加输入法（默认已经加好「英语键盘」+「中文拼音」）。
4. 第一次登录还会弹一个一次性提示，告诉你按什么键切换。

> 如果装完还是打不出中文，**先运行 `bash install-zh-ime.sh --repair`**，
> 90% 的情况它能自己修好。

---

## 所有参数

```
bash install-zh-ime.sh                交互式安装（推荐）
bash install-zh-ime.sh --repair       装完不能打字？一键自动修复
bash install-zh-ime.sh --status       只体检，不修改任何东西
bash install-zh-ime.sh --uninstall    卸载本脚本做的修改（从备份还原）
bash install-zh-ime.sh --help         查看全部参数
bash install-zh-ime.sh --version      查看版本
```

| 参数 | 作用 |
| --- | --- |
| `--ime` / `--input` / `--chinese` | 只处理中文输入法（原来的默认行为） |
| `--gpu` / `--driver` / `--nvidia` | 只处理显卡驱动 |
| `--both` / `--all` | 先输入法，再显卡驱动 |
| `--nvidia-branch N` | 强制指定 NVIDIA 驱动大版本（如 `580`） |
| `--gpu-undo-mesa` | 撤销脚本添加的 kisak-mesa 软件源 |
| `-y`, `--yes` | 无人值守，全部用推荐选项（适合批量装机） |
| `--dry-run` | 只演示会做什么，不真正改系统 |
| `--style windows` | 安装时直接用 Windows 切换习惯，不再询问 |
| `--style default` | 保持 Linux 默认习惯 |
| `--windows` | 等价于 `--style windows` |
| `--dict` / `--no-dict` | 装 / 不装增强词库 |
| `--no-start` | 装完不自动启动 fcitx5 |
| `--force` | 即使检测到已装好也重新配置一遍 |
| `--verbose` | 显示每条命令的详细输出 |
| `-h`, `--help` | 帮助 |

### 常见组合

```bash
# 帮别人装，全程不用管
bash install-zh-ime.sh --yes --style windows

# 先看看它会改什么
bash install-zh-ime.sh --dry-run

# 修好之后不想重启
bash install-zh-ime.sh --repair --no-start

# 彻底还原
bash install-zh-ime.sh --uninstall
```

---

## 常用命令（装好以后）

```bash
fcitx5-remote -o      # 打开输入法
fcitx5-remote -c      # 关闭输入法（回到英文）
fcitx5-remote -r      # 重新加载配置
fcitx5-remote -t      # 中英文切换
fcitx5-configtool     # 图形化配置（加输入法、改快捷键）
```

---

## 备份与卸载

- 脚本改动任何已有文件前，都会备份到：
  `~/.local/state/linuxchines-ime/backup-<时间戳>/`
  并在 `backup-manifest.txt` 里记下清单，脚本新增的文件记在 `new-files.txt`。
- 只保留最近 3 份备份（自动清理更老的），不会一直占空间。
- `--uninstall` 会逐个文件从**最早的那份备份**还原（也就是装之前的样子），
  再删掉脚本新增的文件、去掉写进 `/etc/environment` 的标记块、停掉输入法。
- 备份目录不会自动删除，确认没问题后可以自己删掉省空间。

---

## 支持范围

| 项目 | 支持情况 |
| --- | --- |
| Linux Mint 21.x（Ubuntu 22.04 底子） | ✅ 完整支持 |
| Linux Mint 22.x / 22.3（Ubuntu 24.04 底子） | ✅ 完整支持 |
| Cinnamon / MATE / XFCE | ✅ 都支持（Cinnamon 额外做快捷键冲突处理） |
| X11 | ✅ 已验证 |
| Wayland | ✅ 支持（写不同的环境变量，并补 Xwayland 配置） |
| Ubuntu 22.04 / 24.04 | ✅ 理论可用（同一套软件包） |
| Zorin OS 16 / 17 / 18.x | ✅ 支持 |
| Debian | ⚠️ 未测试 |
| ARM64 | ✅ 会自动识别架构（GTK 缓存路径等） |

---

## 疑难 FAQ

<details>
<summary><b>Q1. 装完还是打不出中文？</b></summary>

按顺序试：

1. `bash install-zh-ime.sh --repair`
2. 注销再登录（不是重启输入法，是整个会话重登）
3. `bash install-zh-ime.sh --status` 看体检报告里哪一项是 ✘

</details>

<details>
<summary><b>Q2. 我在 Mint 的「输入法」设置里点过安装，现在好像是 fcitx4？</b></summary>

Mint 22.x 自带的「输入法」面板（mintlocale）在很长一段时间里会把 fcitx4 装上，
而 fcitx4 在 Mint 22 上切键盘布局会卡死。本脚本会自动检测并清掉 fcitx4，
你不用手动处理；如果它没发现，运行 `--repair` 再检测一次。

**不要**再用「输入法」面板切换框架，用 `fcitx5-configtool` 或本脚本即可。

</details>

<details>
<summary><b>Q3. 之前装过搜狗输入法，现在一开机就卡住？</b></summary>

搜狗 Linux 版依赖 fcitx4，和 fcitx5 一起装必定打架。脚本会检测并询问是否卸载，
并清理 `~/.config/SogouPY`、`~/.config/sogou*` 这些残留配置。

</details>

<details>
<summary><b>Q4. 用的是 Flatpak 版微信 / QQ / 飞书，打不出中文？</b></summary>

脚本会给 Flatpak 全局加上输入法环境变量。如果还有个别程序不行：

```bash
flatpak override --user --env=GTK_IM_MODULE=fcitx --env=QT_IM_MODULE=fcitx --env=XMODIFIERS=@im=fcitx
```

QQ 的 Flatpak 版还需要 X11 后端（Wayland 下输入法支持不全）：

```bash
flatpak override --user --socket=x11 --nosocket=wayland com.qq.QQ
```

</details>

<details>
<summary><b>Q5. 候选框是方块 / 问号？</b></summary>

缺中文字体。脚本会自动装 `fonts-noto-cjk`，如果没装上：

```bash
sudo apt install fonts-noto-cjk fonts-noto-cjk-extra
fc-cache -fv
```

</details>

<details>
<summary><b>Q6. 按 Shift 不能切中英文？</b></summary>

说明当前不是 Windows 风格。运行：

```bash
bash install-zh-ime.sh --style windows
```

或者打开 `fcitx5-configtool` →「全局选项」→「切换键」自己设。

</details>

<details>
<summary><b>Q7. 按 Super+空格 什么都没发生 / 反而卡住？</b></summary>

Cinnamon 的「切换键盘布局」快捷键和 fcitx5 抢键。脚本会在安装时禁用掉它：
`系统设置 → 键盘 → 快捷键 → 切换键盘布局`（应该显示为空）。

如果还是卡，说明你还有多个键盘布局在 Cinnamon 里：打开「键盘 → 布局」，
只保留一个（比如 English (US)），其它语言用 fcitx5 里添加的「键盘-XX」输入法代替。

</details>

<details>
<summary><b>Q8. 远程 SSH 里能装吗？</b></summary>

能装，但桌面快捷键那一步会跳过（没有图形会话，`gsettings` 改不了）。
装完**在桌面上登录之后**再运行一次 `bash install-zh-ime.sh --repair` 即可。

</details>

<details>
<summary><b>Q9. 公司内网 / 国内网络很慢，apt 下载不动？</b></summary>

脚本会先测 `archive.ubuntu.com` 的连通性，然后依次尝试
**清华 TUNA、中科大 USTC、阿里云、华为云** 镜像，并问你要不要换源。
换了源之后如果 `apt update` 失败，会自动还原原来的源文件。

</details>

<details>
<summary><b>Q10. 怎么彻底删掉、回到装之前？</b></summary>

```bash
bash install-zh-ime.sh --uninstall
```

它会：还原所有被改过的文件 → 删掉脚本新建的文件 → 撤销 Flatpak 配置 →
停掉 fcitx5 → `im-config -n REMOVE`。

fcitx5 软件包本身**不会**卸载（别的程序可能要用），需要的话：

```bash
sudo apt remove fcitx5 fcitx5-chinese-addons
```

</details>

<details>
<summary><b>Q11. 脚本安全吗？会不会偷偷改我的东西？</b></summary>

脚本是纯 bash，2600 行左右，没有混淆、没有网络上传。
所有系统改动只集中在这几处，并且全部有备份/记录：

- `~/.config/environment.d/fcitx5.conf`、`~/.xprofile`、`~/.bashrc`（加标记块）
- `~/.config/fcitx5/*`（输入法列表和快捷键）
- `~/.config/autostart/`、`~/.config/systemd/user/`（自启动）
- `im-config` 的选择（`~/.xinputrc`）
- `sudo apt install` 安装软件包
- 可选：`/etc/environment`、`/etc/apt/sources.list.d/`（加标记块，可撤销）

不想要的都可以 `--uninstall` 还原。

</details>

<details>
<summary><b>Q12. 我是 RTX 50 系，装完黑屏 / nvidia-smi 报 No devices were found？</b></summary>

50 系（Blackwell）**必须用 open 内核模块**，闭源版装上了也不认卡。运行：

```bash
bash install-zh-ime.sh --gpu
```

脚本会自动选 `nvidia-driver-5xx-open`。如果已经装错了，它会先 purge 再装。
还不行的话：

- 开机时在 GRUB 选「Advanced options」→ 旧内核进系统
- 检查 `bash install-zh-ime.sh --status` 里「显卡 / 驱动」那段

</details>

<details>
<summary><b>Q13. 显卡驱动装了好几个版本，现在动不动黑屏？</b></summary>

这是最典型的情况。运行 `bash install-zh-ime.sh --gpu`，它会：

1. 列出所有已装的 `nvidia-*` / `libnvidia-*` 包
2. 全部 purge（记录清单到状态目录）
3. 重新生成 initramfs
4. 只装一个正确版本

</details>

<details>
<summary><b>Q14. 我的 AMD RX 9070 装完系统很卡 / 分辨率不对？</b></summary>

RX 9000 系（RDNA4）需要**内核 ≥ 6.12 + Mesa ≥ 25.0**，而 Mint 22 / Zorin 17 自带的内核太老。
运行 `bash install-zh-ime.sh --gpu`，脚本会装 HWE 内核、更新固件，
Mesa 不够新时会问你要不要加 `kisak-mesa` PPA。

重启后 `uname -r` 确认内核是新版本（6.14 / 6.17 之类）。

</details>

<details>
<summary><b>Q15. Zorin OS 上能用吗？</b></summary>

可以，和 Mint 一样用。Zorin 的桌面是 GNOME 定制的，脚本会自动走 GNOME 分支处理快捷键。
唯一要注意的是 Zorin 自带的「附加驱动」和本脚本的 `--gpu` 功能重复，**用其中一个就好**。

</details>

<details>
<summary><b>Q16. 和 fcitx5-rime / 中州韵 / 五笔冲突吗？</b></summary>

不冲突。脚本会优先保留你已经装好的中文输入法引擎（rime、五笔、双拼等），
没有的话才装拼音。`fcitx5-configtool` 里可以随时增删。

</details>

---

## 给开发者

```
install-zh-ime.sh      # 主脚本（单文件，无外部依赖）
tests/run-tests.sh     # 集成测试：在 mount namespace 里模拟一台 Mint 22.1
```

```bash
bash -n install-zh-ime.sh                        # 语法检查
shellcheck -S info install-zh-ime.sh             # 静态检查
sudo bash tests/run-tests.sh                     # 跑集成测试（71 项）
sudo KEEP=1 bash tests/run-tests.sh              # 保留现场，方便看日志
```

测试不碰真机：它用 `unshare -m` 造一个假根目录，把 `/etc/environment`、
`~/.config`、`/usr/share/fcitx5` 全换成假的，再用 stub 的 `apt`/`gsettings`/`fcitx5`
记录调用，最后断言配置内容是否正确。需要 root（mount namespace）。

当前状态：**71 / 71 通过**（含 Zorin OS 场景和 RTX 5070 / 多版本冲突 / RX 9070 三个显卡场景）。

许可证：MIT
