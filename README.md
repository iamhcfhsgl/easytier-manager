# EasyTier Manager

一个用于管理 [EasyTier](https://easytier.cn/) Linux 命令行程式的交互式脚本，基于官方一键安装的服务结构（`/opt/easytier` + `easytier@default` 服务）。

脚本本身不含 EasyTier 二进制，只负责组织日常运维动作：启动、重启、停止、本地更新、在线更新、查看状态与日志。

## 功能

| 序号 | 功能 | 说明 |
|---|---|---|
| 1 | 启动服务 | `systemctl start easytier@default` |
| 2 | 重启服务 | `systemctl restart easytier@default` |
| 3 | 停止服务 | `systemctl stop easytier@default` |
| 4 | 本地更新 | 自动匹配目录中版本号最高的更新包 |
| 5 | 在线更新 | 查询 GitHub 最新 Release，版本更高时询问是否更新 |
| 6 | 查看状态 | 版本 + 运行状态 + `systemctl status` |
| 7 | 查看日志 | 最近 80 行 `journalctl` 日志 |
| 8 | 退出 | — |

菜单顶部始终显示当前版本、服务名、程序目录与运行状态。每次操作结束后按回车回到菜单。

## 使用方法

脚本需要和 EasyTier 的 4 个二进制文件放在**同一个目录**：

```text
/opt/easytier/
├── easytier.sh          <- 本脚本
├── easytier-core
├── easytier-cli
├── easytier-web
├── easytier-web-embed
└── config/
    └── default.conf
```

安装与运行：

```bash
sudo cp easytier.sh /opt/easytier/
sudo chmod +x /opt/easytier/easytier.sh
cd /opt/easytier
sudo ./easytier.sh
```

脚本通过 `BASH_SOURCE` 自动定位自身所在目录，不写死路径。程序目录与脚本不同时，可临时指定：

```bash
sudo ET_DIR=/opt/easytier ./easytier.sh
```

服务名不是 `easytier@default` 时：

```bash
sudo ET_SERVICE=easytier@myconf ./easytier.sh
```

## 一行命令运行（在线执行）

脚本已放在本仓库根目录，可以直接从仓库地址下载执行，不必手动复制内容。

下载到程序目录后运行（推荐）：

```bash
sudo curl -fsSL https://raw.githubusercontent.com/iamhcfhsgl/easytier-manager/main/easytier.sh -o /opt/easytier/easytier.sh
sudo chmod +x /opt/easytier/easytier.sh
cd /opt/easytier && sudo ./easytier.sh
```

不落盘、直接执行（在程序目录内执行，脚本会把当前目录当作程序目录）：

```bash
cd /opt/easytier && curl -fsSL https://raw.githubusercontent.com/iamhcfhsgl/easytier-manager/main/easytier.sh | sudo bash
```

> 不要写成 `sudo bash <(curl ...)`。进程替换产生的是 `/dev/fd/63` 这类临时 fd，`sudo` 启动新进程时会关闭继承的 fd，导致 `bash: /dev/fd/63: No such file or directory` 和 `curl: (23) Failed writing body`。用管道 `| sudo bash` 即可。

国内网络访问 raw.githubusercontent.com 较慢时，加一个加速前缀即可：

```bash
sudo curl -fsSL https://ghfast.top/https://raw.githubusercontent.com/iamhcfhsgl/easytier-manager/main/easytier.sh -o /opt/easytier/easytier.sh
```

如果本机还没有 EasyTier 程序，先用官方一键脚本装好，再执行上面的命令：

```bash
wget -O /tmp/easytier.sh "https://raw.githubusercontent.com/EasyTier/EasyTier/main/script/install.sh" && sudo bash /tmp/easytier.sh install --gh-proxy https://ghfast.top/
```

## 更新机制

### 本地更新

把官方发布包上传到程序目录，文件名保持官方命名即可：

```text
easytier-linux-x86_64-v2.7.2.zip
```

脚本按 `sort -V` 选出目录中版本号最高的一个包，自动完成：

1. 停止服务并确认无残留进程
2. 备份 4 个二进制、`config/` 与脚本本身到 `backup/<版本>_<时间戳>/`
3. 解压到临时目录 `.update-tmp`
4. 校验文件完整性
5. 替换二进制并补执行权限
6. 自动启动服务
7. 输出新版本号；启动失败时打印回滚命令

配置目录只备份、不覆盖，`config/default.conf` 会原样保留。备份默认保留最近 10 份。

### 在线更新

读取 `https://api.github.com/repos/EasyTier/EasyTier/releases/latest`：

- 比较本地 `easytier-core --version` 的版本号与最新 tag（`v` 前缀会去掉）
- 已是最新版：直接提示，返回菜单
- 有新版本：显示版本号并询问 `y/N`
- 确认后下载 `linux-x86_64` 的 zip，校验通过再走同一套替换流程
- 下载下来的包会留存在目录里，之后也可用于本地更新

国内网络下载慢时，可设置 GitHub 加速前缀，只影响压缩包下载：

```bash
sudo GH_PROXY=https://ghfast.top/ ./easytier.sh
```

或直接改脚本顶部的 `GH_PROXY` 变量。

## 回滚

更新失败时脚本会打印备份路径，手动回滚：

```bash
sudo systemctl stop easytier@default
sudo cp -a /opt/easytier/backup/<版本>_<时间戳>/easytier-* /opt/easytier/
sudo cp -a /opt/easytier/backup/<版本>_<时间戳>/config /opt/easytier/
sudo systemctl start easytier@default
```

## 依赖

- Bash 4+（用到数组负索引）
- `systemctl`（systemd）
- `unzip`：`yum install -y unzip` 或 `apt install -y unzip`
- `curl`（仅在线更新需要）

## 注意

- 跨大版本升级时，旧配置中的字段可能已被废弃。例如 2.7.x 移除了 `flags.foreign_network_whitelist`，升级后若服务启动失败并报 `unknown field`，把该行注释掉即可，详见 [官方文档](https://easytier.cn/)。
- 脚本只做文件替换与服务控制，不修改配置内容。

## License

MIT
