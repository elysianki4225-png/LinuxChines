# LinuxChines · Linux Mint 中文输入法一键安装

> 给 **Linux Mint**（以及 Ubuntu 22.04 / 24.04）新装系统用的中文输入法脚本。
> 一条命令，装好就能打中文；装歪了能一键修复，不想要了能一键还原。

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/elysianki4225-png/LinuxChines/main/install-zh-ime.sh)"
```

> 打不开 raw.githubusercontent.com？用下面的「离线用法」，或者先把文件下载下来再运行。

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
<summary><b>Q12. 和 fcitx5-rime / 中州韵 / 五笔冲突吗？</b></summary>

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
sudo bash tests/run-tests.sh                     # 跑集成测试（56 项）
sudo KEEP=1 bash tests/run-tests.sh              # 保留现场，方便看日志
```

测试不碰真机：它用 `unshare -m` 造一个假根目录，把 `/etc/environment`、
`~/.config`、`/usr/share/fcitx5` 全换成假的，再用 stub 的 `apt`/`gsettings`/`fcitx5`
记录调用，最后断言配置内容是否正确。需要 root（mount namespace）。

当前状态：**56 / 56 通过**。

许可证：MIT
