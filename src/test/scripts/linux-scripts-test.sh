#!/usr/bin/env bash
# scripts/linux/common.sh 的离线测试：在临时目录里运行，curl / systemctl 用函数替身，不联网、不碰 /opt、/etc、systemd。
# 用法：bash src/test/scripts/linux-scripts-test.sh <仓库根目录>
set -uo pipefail
ROOT=${1:?仓库根目录}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# shellcheck source=/dev/null
. "$ROOT/scripts/linux/common.sh"
# 全部路径改到临时目录
APP_DIR=$T/app; BIN=$APP_DIR/app; JAR=$BIN/phoenixscout.jar; PREV_JAR=$BIN/phoenixscout.prev.jar
CONFIG=$APP_DIR/config/application-local.yml; LOG_FILE=$T/log.txt
PREV_DIR=$BIN/prev; SYSTEMD_DIR=$T/systemd
mkdir -p "$BIN" "$APP_DIR/config" "$SYSTEMD_DIR"

CURL_RC=0; CURL_CALLS=0
curl() { CURL_CALLS=$((CURL_CALLS + 1)); return $CURL_RC; }
RELOADS=0
systemctl() { [ "$1" = daemon-reload ] && RELOADS=$((RELOADS + 1)); return 0; }

# ---- send_telegram_checked / send_telegram ----
check "没有配置文件：checked 返回失败" '! send_telegram_checked hi'
check "没有配置文件：send_telegram 仍返回 0" 'send_telegram hi'
printf 'phoenixscout:\n  telegram:\n    chat-id: "123"\n' > "$CONFIG"
check "缺 token：checked 返回失败且不调用 curl" '! send_telegram_checked hi && [ $CURL_CALLS -eq 0 ]'
printf 'phoenixscout:\n  telegram:\n    bot-token: "abc"\n    chat-id: "123"\n' > "$CONFIG"
CURL_RC=7
check "curl 失败：checked 返回失败" '! send_telegram_checked hi'
check "curl 失败：send_telegram 仍返回 0（其他调用方行为不变）" 'send_telegram hi'
check "curl 失败写日志" 'grep -q "Telegram 发送失败" "$LOG_FILE"'
CURL_RC=0
check "发送成功：checked 返回 0" 'send_telegram_checked hi'

# ---- relay.sh 的已通知标记：只在发送成功后写（与 relay.sh ensure_key 同样的写法） ----
NOTIFIED=$T/relay-key-notified.txt
notify_once() { if [ ! -f "$NOTIFIED" ]; then if send_telegram_checked "公钥"; then date > "$NOTIFIED"; fi; fi; }
CURL_RC=7; notify_once
check "发送失败不写已通知标记" '[ ! -f "$NOTIFIED" ]'
CURL_RC=0; notify_once
check "发送成功写已通知标记" '[ -f "$NOTIFIED" ]'
check "relay.sh 用 send_telegram_checked 判断后才写标记" \
    'grep -q "if send_telegram_checked" "$ROOT/scripts/linux/relay.sh"'

# ---- backup_deploy / restore_deploy ----
mkdir -p "$APP_DIR/scripts/linux" "$APP_DIR/docs"
echo old-jar > "$JAR"; echo old-script > "$APP_DIR/scripts/linux/a.sh"; echo old-doc > "$APP_DIR/docs/r.md"
echo old-unit > "$SYSTEMD_DIR/$SERVICE"
backup_deploy
# 模拟部署新版本：换 jar、覆盖脚本并新增文件、改文档、改单元
echo new-jar > "$JAR"; echo new-script > "$APP_DIR/scripts/linux/a.sh"; echo extra > "$APP_DIR/scripts/linux/new.sh"
echo new-doc > "$APP_DIR/docs/r.md"; echo new-unit > "$SYSTEMD_DIR/$SERVICE"; echo new-timer > "$SYSTEMD_DIR/$TIMER"
restore_deploy
check "回滚换回 jar" '[ "$(cat "$JAR")" = old-jar ]'
check "回滚换回 scripts/" '[ "$(cat "$APP_DIR/scripts/linux/a.sh")" = old-script ] && [ ! -e "$APP_DIR/scripts/linux/new.sh" ]'
check "回滚换回 docs/" '[ "$(cat "$APP_DIR/docs/r.md")" = old-doc ]'
check "回滚换回 systemd 单元" '[ "$(cat "$SYSTEMD_DIR/$SERVICE")" = old-unit ]'
check "回滚后 daemon-reload" '[ $RELOADS -eq 1 ]'
check "没有遗留临时目录" '[ ! -e "$APP_DIR/scripts.rollback" ] && [ ! -e "$APP_DIR/docs.rollback" ]'
check "auto-update.sh 部署前备份、失败时整套回滚" \
    'grep -q "^    backup_deploy" "$ROOT/scripts/linux/auto-update.sh" && grep -q "^        restore_deploy" "$ROOT/scripts/linux/auto-update.sh"'

exit $fail
