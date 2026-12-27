#!/usr/bin/env bash
set -uo pipefail

# ==========================================================
#  EasyTier 管理脚本（启动 / 重启 / 停止 / 本地更新 / 在线更新）
#
#  用法：把本脚本放到 EasyTier 程序所在目录，然后：
#        sudo ./easytier.sh
#
#  程序目录与脚本不同时，可临时指定：
#        sudo ET_DIR=/opt/easytier ./easytier.sh
# ==========================================================

# ===== 可调整配置 =====
# 自身路径推断：常规执行取脚本所在目录；
# 通过管道执行（curl ... | bash）或进程替换时退化为当前目录。
_self="${BASH_SOURCE[0]:-}"
if [[ -z "$_self" || "$_self" == /dev/fd/* || "$_self" == "-" ]]; then
    SCRIPT_DIR="$(pwd)"
else
    SCRIPT_DIR="$(cd "$(dirname "$_self")" && pwd)"
fi
APP_DIR="${ET_DIR:-$SCRIPT_DIR}"
SERVICE="${ET_SERVICE:-easytier@default}"
GH_REPO="EasyTier/EasyTier"
GH_PROXY="${GH_PROXY:-}"          # 国内加速示例：https://ghfast.top/
BACKUP_ROOT="$APP_DIR/backup"
EXTRACT_ROOT="$APP_DIR/.update-tmp"
EXPECTED_DIR="easytier-linux-x86_64"
KEEP_BACKUPS=10
# =====================

FILES=(
    easytier-cli
    easytier-core
    easytier-web
    easytier-web-embed
)

if [[ "$(id -u)" -ne 0 ]]; then
    echo "请使用 root 运行：sudo $0"
    exit 1
fi

cd "$APP_DIR" || { echo "无法进入目录：$APP_DIR"; exit 1; }

# ---------- 基础信息 ----------
get_status() {
    systemctl is-active --quiet "$SERVICE" && echo "运行中" || echo "未运行"
}

get_version_raw() {
    [[ -x "$APP_DIR/easytier-core" ]] || { echo ""; return; }
    "$APP_DIR/easytier-core" --version 2>/dev/null | head -n 1
}

get_version_num() {
    local raw
    raw="$(get_version_raw)"
    printf '%s' "$raw" | sed -nE 's/^[^0-9]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/p'
}

version_gt() {  # $1 是否大于 $2
    [[ "$1" == "$2" ]] && return 1
    [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" == "$1" ]]
}

show_header() {
    clear
    local raw
    raw="$(get_version_raw)"
    echo "=========================================="
    echo "          EasyTier 管理脚本"
    echo "=========================================="
    echo "脚本目录：$SCRIPT_DIR"
    echo "程序目录：$APP_DIR"
    echo "服务名称：$SERVICE"
    if [[ -n "$raw" ]]; then
        echo "当前版本：$raw"
    else
        echo "当前版本：未安装或文件缺失"
    fi
    echo "运行状态：$(get_status)"
    echo "=========================================="
}

pause_return() {
    echo
    read -r -p "按回车键返回主菜单..." _
}

# ---------- 服务操作 ----------
service_start() {
    echo; echo "[启动] $SERVICE ..."
    systemctl start "$SERVICE"
    sleep 2
    if systemctl is-active --quiet "$SERVICE"; then
        echo "✅ 启动成功。"
    else
        echo "❌ 启动失败，最近日志："
        journalctl -u "$SERVICE" -n 50 --no-pager
    fi
}

service_restart() {
    echo; echo "[重启] $SERVICE ..."
    systemctl restart "$SERVICE"
    sleep 2
    if systemctl is-active --quiet "$SERVICE"; then
        echo "✅ 重启成功。"
    else
        echo "❌ 重启失败，最近日志："
        journalctl -u "$SERVICE" -n 50 --no-pager
    fi
}

service_stop() {
    echo; echo "[停止] $SERVICE ..."
    systemctl stop "$SERVICE"
    sleep 1
    if systemctl is-active --quiet "$SERVICE"; then
        echo "❌ 停止失败。"
    else
        echo "✅ 已停止。"
    fi
}

show_status() {
    echo; echo "当前版本：$(get_version_raw)"
    echo "运行状态：$(get_status)"
    echo
    systemctl status "$SERVICE" --no-pager
}

show_logs() {
    echo; journalctl -u "$SERVICE" -n 80 --no-pager
}

# ---------- 备份清理 ----------
prune_backups() {
    [[ -d "$BACKUP_ROOT" ]] || return 0
    local dirs=()
    while IFS= read -r d; do dirs+=("$d"); done < <(find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d | sort)
    local total="${#dirs[@]}"
    if (( total > KEEP_BACKUPS )); then
        local i
        for ((i = 0; i < total - KEEP_BACKUPS; i++)); do
            rm -rf "${dirs[$i]}"
        done
    fi
}

# ---------- 通用更新流程 ----------
apply_update_from_archive() {
    local archive_path="$1"
    local version_label="$2"

    echo
    echo "[1/7] 停止服务..."
    systemctl stop "$SERVICE"
    systemctl reset-failed "$SERVICE" >/dev/null 2>&1 || true
    sleep 1
    if pgrep -f 'easytier-core|easytier-web' >/dev/null 2>&1; then
        echo "❌ 仍有 EasyTier 进程运行，请先手动结束。"
        return 1
    fi

    local timestamp backup_dir
    timestamp="$(date +%Y%m%d%H%M%S)"
    backup_dir="$BACKUP_ROOT/${version_label}_${timestamp}"

    echo
    echo "[2/7] 备份旧文件到：$backup_dir"
    mkdir -p "$backup_dir"
    local f
    for f in "${FILES[@]}"; do
        [[ -f "$APP_DIR/$f" ]] && cp -a "$APP_DIR/$f" "$backup_dir/"
    done
    [[ -d "$APP_DIR/config" ]] && cp -a "$APP_DIR/config" "$backup_dir/config"
    [[ -f "$APP_DIR/easytier.sh" ]] && cp -a "$APP_DIR/easytier.sh" "$backup_dir/"

    echo
    echo "[3/7] 解压新版..."
    rm -rf "$EXTRACT_ROOT"
    mkdir -p "$EXTRACT_ROOT"
    case "$archive_path" in
        *.zip) unzip -q "$archive_path" -d "$EXTRACT_ROOT" ;;
        *.tar.gz) tar -xzf "$archive_path" -C "$EXTRACT_ROOT" ;;
        *) echo "❌ 不支持的格式：$archive_path"; return 1 ;;
    esac

    local new_dir=""
    if [[ -d "$EXTRACT_ROOT/$EXPECTED_DIR" ]]; then
        new_dir="$EXTRACT_ROOT/$EXPECTED_DIR"
    else
        new_dir="$(find "$EXTRACT_ROOT" -maxdepth 2 -type d -name "$EXPECTED_DIR" | head -n 1)"
        if [[ -z "$new_dir" ]]; then
            if [[ -f "$EXTRACT_ROOT/easytier-core" ]]; then
                new_dir="$EXTRACT_ROOT"
            else
                echo "❌ 解压后未找到 $EXPECTED_DIR 或 easytier-core。"
                return 1
            fi
        fi
    fi

    echo
    echo "[4/7] 校验文件..."
    if [[ ! -f "$new_dir/easytier-core" ]]; then
        echo "❌ 缺少 easytier-core，终止更新。"
        return 1
    fi
    for f in "${FILES[@]}"; do
        [[ -f "$new_dir/$f" ]] || echo "⚠️  压缩包内缺少 $f，将保留旧文件。"
    done

    echo
    echo "[5/7] 替换二进制..."
    for f in "${FILES[@]}"; do
        if [[ -f "$new_dir/$f" ]]; then
            cp -f "$new_dir/$f" "$APP_DIR/$f"
            chmod +x "$APP_DIR/$f"
        fi
    done

    echo
    echo "[6/7] 自动启动服务..."
    systemctl start "$SERVICE"
    sleep 2

    echo
    echo "[7/7] 检查结果..."
    echo "新版本：$(get_version_raw)"

    if systemctl is-active --quiet "$SERVICE"; then
        echo "✅ 更新并重启成功。"
        echo "备份目录：$backup_dir"
        rm -rf "$EXTRACT_ROOT"
        prune_backups
        return 0
    fi

    echo "❌ 更新后启动失败。"
    echo "备份目录：$backup_dir"
    echo
    echo "回滚命令："
    echo "  systemctl stop $SERVICE"
    echo "  cp -a $backup_dir/easytier-* $APP_DIR/"
    echo "  cp -a $backup_dir/config $APP_DIR/"
    echo "  systemctl start $SERVICE"
    echo
    journalctl -u "$SERVICE" -n 80 --no-pager
    return 1
}

# ---------- 本地更新 ----------
find_local_archive() {
    local archives=()
    while IFS= read -r f; do
        [[ -n "$f" ]] && archives+=("$f")
    done < <(
        find "$APP_DIR" -maxdepth 1 -type f \
            \( -name 'easytier-linux-x86_64-v*.zip' \
               -o -name 'easytier-linux-x86_64-v*.tar.gz' \
               -o -name 'easytier-linux-x86_64.zip' \
               -o -name 'easytier-linux-x86_64.tar.gz' \) \
            -printf '%f\n' | sort -V
    )
    [[ "${#archives[@]}" -eq 0 ]] && return 1
    printf '%s\n' "${archives[-1]}"
}

local_update() {
    echo; echo "[本地更新] 查找压缩包..."
    if ! command -v unzip >/dev/null 2>&1; then
        echo "❌ 未安装 unzip：yum install -y unzip  或  apt install -y unzip"
        return 1
    fi

    local archive_name
    if ! archive_name="$(find_local_archive)"; then
        echo "❌ 目录中没有可用的更新包。"
        echo "   请上传：$APP_DIR/easytier-linux-x86_64-v<版本号>.zip"
        return 1
    fi

    echo "使用压缩包：$archive_name"
    local version
    version="$(printf '%s' "$archive_name" | sed -nE 's/.*-(v[0-9][0-9A-Za-z._-]*)\.(zip|tar\.gz)$/\1/p')"
    [[ -z "$version" ]] && version="local"

    apply_update_from_archive "$APP_DIR/$archive_name" "$version"
}

# ---------- 在线更新 ----------
online_update() {
    echo; echo "[在线更新] 正在检测最新版本..."

    command -v curl >/dev/null 2>&1 || { echo "❌ 未安装 curl。"; return 1; }
    command -v unzip >/dev/null 2>&1 || { echo "❌ 未安装 unzip。"; return 1; }

    local api="https://api.github.com/repos/$GH_REPO/releases/latest"
    local json
    if ! json="$(curl -fsSL --max-time 20 -H 'User-Agent: easytier-manager' "$api" 2>/dev/null)"; then
        echo "❌ 无法访问 GitHub API（可能超时或被拦截）。"
        echo "   可先试用「本地更新」，或设置代理后重试。"
        return 1
    fi

    local latest
    latest="$(printf '%s' "$json" | grep -m1 '"tag_name"' | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p')"
    latest="${latest#v}"

    if [[ -z "$latest" ]]; then
        echo "❌ 解析版本号失败。"
        return 1
    fi

    local current
    current="$(get_version_num)"
    [[ -z "$current" ]] && current="0.0.0"

    echo "当前版本：$current"
    echo "最新版本：$latest"

    if ! version_gt "$latest" "$current"; then
        echo "✅ 已是最新版，无需更新。"
        return 0
    fi

    local url
    url="$(printf '%s' "$json" \
        | grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' \
        | sed -nE 's/.*"(https:[^"]+)".*/\1/p' \
        | grep -E 'linux-x86_64.*\.zip$' | head -n 1)"

    if [[ -z "$url" ]]; then
        echo "❌ 未找到 linux-x86_64 的 zip 资源。"
        return 1
    fi

    echo "发现新版本 v$latest"
    local answer
    read -r -p "是否现在更新？[y/N]：" answer
    case "$answer" in
        [yY]|[yY][eE][sS]) ;;
        *) echo "已取消。"; return 0 ;;
    esac

    local archive_name="easytier-linux-x86_64-v${latest}.zip"
    local archive_path="$APP_DIR/$archive_name"
    local tmp_path="$archive_path.part"

    echo
    echo "开始下载：$archive_name"
    rm -f "$tmp_path"
    if ! curl -fL --max-time 900 --progress-bar -o "$tmp_path" "${GH_PROXY}${url}"; then
        rm -f "$tmp_path"
        echo "❌ 下载失败。可设置 GH_PROXY=https://ghfast.top/ 后重试。"
        return 1
    fi

    if ! unzip -tq "$tmp_path" >/dev/null 2>&1; then
        rm -f "$tmp_path"
        echo "❌ 压缩包校验失败，可能下载不完整。"
        return 1
    fi

    mv -f "$tmp_path" "$archive_path"
    echo "下载完成：$archive_path"

    apply_update_from_archive "$archive_path" "v$latest"
}

# ---------- 主菜单 ----------
main_menu() {
    while true; do
        show_header
        echo "请选择操作："
        echo "  1. 启动服务"
        echo "  2. 重启服务"
        echo "  3. 停止服务"
        echo "  4. 本地更新（使用目录中的压缩包）"
        echo "  5. 在线更新（检查 GitHub 最新版）"
        echo "  6. 查看状态"
        echo "  7. 查看日志"
        echo "  8. 退出脚本"
        echo
        read -r -p "请输入选项 [1-8]：" choice

        case "$choice" in
            1) service_start; pause_return ;;
            2) service_restart; pause_return ;;
            3) service_stop; pause_return ;;
            4) local_update; pause_return ;;
            5) online_update; pause_return ;;
            6) show_status; pause_return ;;
            7) show_logs; pause_return ;;
            8) echo "已退出。"; exit 0 ;;
            *) echo "无效选项，请输入 1-8。"; sleep 1 ;;
        esac
    done
}

main_menu
