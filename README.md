# tern-wsl

Tern 的 WSL 桥：从 Tern 里开出**真正的 `wsl.exe` 窗格**，并把 Tern 的窗格上下文带进 WSL。

## 安装

```sh
tern plugin install github.com/zhenyu-cpu/tern-wsl
# 或开发时：
tern plugin link C:\path\to\tern-wsl
tern plugin list
```

只支持 Windows 上的 Tern（WSL 只存在于 Windows）。非 Windows 平台不注册命令、路由或 spawn 过滤器；仪表盘 block 仍会打开，并显示“仅 Windows 可用”。

## 命令

| 命令 | 作用 |
|---|---|
| `WSL: New tab…` | 选发行版，在新标签页里打开一个 WSL 窗格 |
| `WSL: Split right…` | 选发行版，在当前窗格右边分一个 WSL 窗格 |
| `WSL: Set default distribution…` | 记住默认发行版，之后开 WSL 窗格时使用 |
| `WSL: Refresh distributions` | 重新读取 `wsl -l -v` |
| `WSL: Copy focused path as…` | 把当前目录复制成 Linux 路径或 Windows 路径 |
| `WSL: Open native WSL pane here` | 在手动进入 WSL 的窗格里，另开一个真正的 WSL 窗格 |

## WSL 仪表盘

`WSL: Open dashboard` 打开 block `wsl.distros`：

| 按键 / 操作 | 作用 |
|---|---|
| `j` / `k`，方向键 | 移动选择 |
| `Enter`，点击行 | 在选中发行版里打开 WSL 标签页 |
| `d` | 把选中发行版设为插件默认 |
| `s`，再按一次 `s` | 两段确认后停止该发行版 |
| `r` | 刷新列表 |
| `q` / `Escape` | 关闭 block（有确认时先取消确认） |

仪表盘通过自定义链接 `tern-wsl://open/<base64url>` 请求 window half 开标签页，因为 block 的 host half 不直接操作窗口布局。

## 在其他 shell 里进入 WSL

在 PowerShell/cmd 窗格里手动运行 `wsl` 时，Tern 不会把它当作原生 WSL 窗格。插件会：

- 在每个 shell 窗格启动时合并 `WSLENV`，所以手动进入的 WSL 仍能看到 `TERN_PANE`、`TERN_PANE_SOCKET`、`TERN_EXE`、`TERN_LENSES`、`TERN_COMPLETE` 等变量；
- 识别 `wsl` 命令并提示，用 `WSL: Open native WSL pane here` 开一个真正的 WSL 窗格。

这不会把已有的子进程变成原生 WSL 窗格，也不会复刻 Tern 的原生 WSL shell integration；在 Tern 之外运行时，插件根本不会加载。

## 它怎么工作

- **host half** 监听 `spawn`：window half 先用 `cx.hosts:send` 向宿主发送带序号的 `arm` 消息，宿主在内存里记下发行版后再创建窗格；过滤器把这次 shell 启动改成 `%SystemRoot%\System32\wsl.exe`，并补上 `-d <发行版>` 和 `--cd <当前目录>`。旧版 Tern 不支持消息时仍回退到 `tern.kv` 的一次性 `pending` 请求。
  这样 Tern 会像对待原生 WSL shell 一样，在发行版里注入 shell integration。
- 当用户本来就把 `shell` 设成 `wsl.exe` 时，过滤器只补缺失的 `-d` / `--cd`；传入 `wsl.exe` 的 `--cd` 会去掉 `\\?\UNC\` 前缀（WSL 不接受扩展路径）。
- 过滤器把 `TERN_PANE`、`TERN_PANE_SOCKET`、`TERN_WINDOW_KEY`、`TERN_IDENTITY`、`TERN_LENSES`、`TERN_LENSES_OFF`、`TERN_COMPLETE`、`TERN_ACP`、`TERN_EXE`、`TERN_BLOB_DIR` 以及终端身份变量（`TERM_PROGRAM`、`COLORTERM`、`KITTY_WINDOW_ID` 等）合并进 `WSLENV`，所以 WSL 里的命令补全、命令透镜、agent 和 Windows `tern` 程序都能获取当前窗格上下文。
- 发行版列表来自 `wsl.exe -l -v`。它的输出是 UTF-16LE，`lib/wsl.luau` 负责解码和解析。
- **路由**（window half）：`tern.route.open` / `tern.route.link` 把 WSL 里的 Linux 路径和 `file://` 链接映射到 `\\wsl.localhost\<发行版>\...` 或盘符路径。只在本地 host、且焦点窗格属于 WSL 时生效，不会接管普通 Windows 路径。
- 打开 WSL 窗格时记录窗格对应的发行版；窗格启动 3 秒后读取该发行版的 `/etc/wsl.conf`，缓存 `[automount] root` 和 `enabled`，供路径转换与路由使用。
- **Chrome**：WSL 标签页的标题和状态栏会显示发行版；状态栏片段可点击打开仪表盘。

## 选项

目前没有 settings 页面，选项存在插件数据目录的 `kv.json` 里（`tern.kv`）：

| 键 | 默认 | 说明 |
|---|---|---|
| `options.defaultDistro` | WSL 默认发行版 | `WSL: Set default distribution…` 写入 |
| `options.autoForward` | `true` | 是否合并 `WSLENV` |
| `options.forward` | 见 `host.luau` | 自定义要转发的 `WSLENV` 条目 |
| `options.forwardInAllShells` | `true` | 是否在所有 shell 窗格（不只 WSL 窗格）设置 `WSLENV` |

## 已知限制

- 如果某个发行版的 `/etc/wsl.conf` 还没被缓存，路径转换按 WSL 默认的 `/mnt` 处理。打开一次该发行版的 WSL 窗格，或在发行版运行时执行 `WSL: Refresh distributions`，即可缓存。
- 纯 Linux 路径（`/home/...`）本身不包含发行版信息；复制成 Windows 路径时使用默认发行版。
- 打开 WSL 窗格先在宿主内存里完成 `arm`（带序号，失败会 `disarm`），旧版 Tern 才回退到 `tern.kv`；回退路径仍有 5 秒清理兜底。
- WSL 原生目录（`/home/...`）在 Tern 中显示为 `\\wsl.localhost\<发行版>\...` UNC 路径。Tern 在 Windows 上不能对 WSL 共享目录做实时文件监听（日志为 `cannot watch the tree ... os error 1`），文件面板会退化为轮询并显示“未实时更新”；打开、编辑、保存文件和 Git 组件仍可用。这是 Tern 本体限制（stencil-hq/tern-sdk#63），现有插件 API 不能修改文件面板的监听方式。
- 深色/浅色主题和更多 block 行内动作还可以继续做。

## 结构

```text
plugin.toml
host.luau        spawn 过滤器、发行版刷新、仪表盘 block 定义
window.luau      palette 命令、路由、交接请求
lib/wsl.luau     wsl.exe 定位、UTF-16LE 解码、-l -v 解析
lib/state.luau   kv 键、选项、pending 序号
lib/path.luau    Windows <-> WSL 纯路径转换
lib/dashboard.luau  WSL 仪表盘 block
```

## 开发

```sh
tern plugin link .
tern plugin types .   # 生成 tern.d.luau 给 luau-lsp
tern plugin reload
```

`tern.d.luau` 是生成文件，已在 `.gitignore` 里。

## 许可

MIT，见 [LICENSE](LICENSE)。
