#!/usr/bin/env bash
# PhoenixScout 服务器（Ubuntu）共用设置和函数。被 install.sh / auto-update.sh / migrate-in.sh / status.sh 引用。
# 同一台服务器上还跑着 TrendPilot（/opt/trendpilot、端口 8080、trendpilot.service）：这里的名字全部不同，从不改动它。
# 从不输出 config/application-local.yml 的内容。

APP_DIR=/opt/phoenixscout
SRC_DIR=/opt/phoenixscout-src
# 仓库公开时和 TrendPilot 一样匿名 HTTPS 拉取；私有时用只读 deploy key 走 SSH 的 443 端口（有些机房封 22 端口）
REPO_HTTPS=https://github.com/leo14881-eng/PhoenixScout.git
REPO_SSH=ssh://git@ssh.github.com:443/leo14881-eng/PhoenixScout.git
BRANCH=main
RUN_USER=phoenixscout
RUN_HOME=/home/$RUN_USER
DEPLOY_KEY=$RUN_HOME/.ssh/deploy_key
PORT=8100
BASE="http://127.0.0.1:$PORT"
JAVA_XMX=700m          # 三个项目共用 4G 内存（TrendPilot 约 0.9G），本项目上限 700M
BIN="$APP_DIR/app"
JAR="$BIN/phoenixscout.jar"
PREV_JAR="$BIN/phoenixscout.prev.jar"
VERSION_FILE="$BIN/version.txt"
FAILED_FILE="$BIN/failed-commit.txt"
START_FAILED_FILE="$BIN/startup-failed-commit.txt"
CONFIG="$APP_DIR/config/application-local.yml"
LOG_FILE="$APP_DIR/logs/auto-update.log"
SERVICE=phoenixscout.service
TIMER=phoenixscout-update.timer

log() {
    mkdir -p "$(dirname "$LOG_FILE")"
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"
}

read_text() {
    [ -f "$1" ] && tr -d '\r\n ' < "$1" || true
}

# 以运行用户执行 git（带 deploy key；公开仓库时 deploy key 用不到，不影响）
git_src() {
    sudo -u "$RUN_USER" -H env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -i $DEPLOY_KEY -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$RUN_HOME/.ssh/known_hosts" \
        git -C "$SRC_DIR" "$@"
}

# 构建（含全部测试）。内存紧：Maven 本身限 512M，测试 JVM 限 512M
build_src() {
    sudo -u "$RUN_USER" -H bash -c "cd '$SRC_DIR' && MAVEN_OPTS='-Xmx512m' sh ./mvnw -B -q clean package -DargLine='-Xmx512m'" \
        > "$APP_DIR/logs/build.log" 2>&1
}

# Telegram 通知：从本机配置读取机器人 token 和 chat id（不输出）。读不到就不发。只发消息，不收消息。
# 真正发送成功返回 0；配置缺失（没有配置文件 / token / chat id）或 curl 失败返回 1。
# 需要“确实发出去了”才继续的调用方（如 relay.sh 写已通知标记）用它。
send_telegram_checked() {
    [ -f "$CONFIG" ] || return 1
    local token chat text
    token=$(sed -n 's/^[[:space:]]*bot-token:[[:space:]]*["'\'']\{0,1\}\([^"'\''[:space:]#]*\).*/\1/p' "$CONFIG" | head -1)
    chat=$(sed -n 's/^[[:space:]]*chat-id:[[:space:]]*["'\'']\{0,1\}\([^"'\''[:space:]#]*\).*/\1/p' "$CONFIG" | head -1)
    [ -n "$token" ] && [ -n "$chat" ] || return 1
    text="【PhoenixScout】$1"
    curl -fsS -m 20 -o /dev/null "https://api.telegram.org/bot${token}/sendMessage" \
        --data-urlencode "chat_id=${chat}" --data-urlencode "text=${text}" 2>/dev/null \
        || { log "Telegram 发送失败"; return 1; }
}

# 尽力发送：结果不影响调用方（总是返回 0，保持原有行为；install.sh 等用 set -e 的脚本也不会因此退出）
send_telegram() {
    send_telegram_checked "$1" || true
}

# auto-update.sh 部署前备份：jar、scripts/、docs/、systemd 单元；新版本启动检查没通过时整套换回
PREV_DIR="$BIN/prev"
UNITS="$SERVICE phoenixscout-update.service $TIMER"
SYSTEMD_DIR=/etc/systemd/system

backup_deploy() {
    rm -rf "$PREV_DIR"
    mkdir -p "$PREV_DIR/units"
    [ -f "$JAR" ] && cp -f "$JAR" "$PREV_JAR"
    [ -d "$APP_DIR/scripts" ] && cp -a "$APP_DIR/scripts" "$PREV_DIR/scripts"
    [ -d "$APP_DIR/docs" ] && cp -a "$APP_DIR/docs" "$PREV_DIR/docs"
    local u
    for u in $UNITS; do
        [ -f "$SYSTEMD_DIR/$u" ] && cp -a "$SYSTEMD_DIR/$u" "$PREV_DIR/units/"
    done
    return 0
}

# 目录整体换回：先复制到临时目录再改名替换（新 inode），正在运行的本脚本仍读旧文件，不会读到一半被改的内容
restore_dir() {
    local name=$1
    [ -d "$PREV_DIR/$name" ] || return 0
    rm -rf "$APP_DIR/$name.rollback"
    cp -a "$PREV_DIR/$name" "$APP_DIR/$name.rollback" || return 1
    rm -rf "$APP_DIR/$name"
    mv "$APP_DIR/$name.rollback" "$APP_DIR/$name"
}

restore_deploy() {
    [ -f "$PREV_JAR" ] && cp -f "$PREV_JAR" "$JAR"
    restore_dir scripts || log "回滚 scripts/ 失败"
    restore_dir docs || log "回滚 docs/ 失败"
    local u restored=0
    for u in $UNITS; do
        if [ -f "$PREV_DIR/units/$u" ]; then cp -f "$PREV_DIR/units/$u" "$SYSTEMD_DIR/$u" && restored=1; fi
    done
    [ "$restored" -eq 1 ] && systemctl daemon-reload
    return 0
}

health_json() {
    curl -fsS -m 15 "$BASE/api/health" 2>/dev/null
}

healthy() {
    health_json >/dev/null
}

# 健康接口里的字段（取不到输出空）
health_field() {
    health_json | jq -r ".$1 // empty" 2>/dev/null
}

# 最近一次扫描完成时间（epoch 秒），以及状态；取不到输出 0
last_scan_ok() {
    local fin st
    fin=$(health_field lastScanFinish)
    st=$(health_field lastScanStatus)
    if [ -n "$fin" ] && { [ "$st" = ok ] || [ "$st" = partial ]; }; then date -d "$fin" +%s 2>/dev/null || echo 0; else echo 0; fi
}
