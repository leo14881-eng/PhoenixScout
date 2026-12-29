#!/usr/bin/env bash
# 把固定格式的状态摘要推到公开仓库的 server-status 分支（用户 2026-12-30 同意），不登录服务器也能看版本和运行情况。
# 由 auto-update.sh 每 3 分钟调用：版本、服务、健康或扫描状态有变化时马上推，没有变化时约 15 分钟推一次。
# 字段事先固定，只有数字、时间、状态词和提交号：不含日志原文、错误原文、配置、地址或任何密钥。
# 用中转已有的部署密钥（relay_key，私钥不离开服务器）；分支只保留最新一次提交（强制推送，只推这一个分支）。
# 推送失败只记日志，不影响服务和更新。
# 用法：bash status-push.sh           生成并按需推送
#       bash status-push.sh --print   只打印摘要，不推送
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
. "$HERE/common.sh"

STATUS_BRANCH=server-status
STATUS_DIR=${STATUS_DIR:-/opt/phoenixscout-status}
STATUS_KEY=${STATUS_KEY:-$RUN_HOME/.ssh/relay_key}
STATUS_PUSH_URL=${STATUS_PUSH_URL:-$REPO_SSH}
STATUS_EVERY=${STATUS_EVERY:-840}
DB=${DB:-$APP_DIR/data/phoenixscout.db}
# 修复“研究 C 级仍被推荐”后的第一天：台账成绩按这天前后分开看
SPLIT_DAY=2026-12-30

as_user() {
    if [ "$(id -un)" = "$RUN_USER" ]; then "$@"; else sudo -u "$RUN_USER" -H "$@"; fi
}

q() { sqlite3 -readonly -cmd '.timeout 3000' -separator ' ' "$DB" "$1" 2>/dev/null || echo "?"; }
# 只放行数字 / 状态词 / 时间，其他一律写成 ?（防止意外内容进公开仓库）
num() { if [[ "${1:-}" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then echo "$1"; else echo "?"; fi; }
word() { if [[ "${1:-}" =~ ^[A-Za-z-]{1,20}$ ]]; then echo "$1"; else echo "?"; fi; }
when() { if [[ "${1:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.]+Z?)?$ ]]; then echo "${1:0:19}"; else echo "?"; fi; }
sha() { if [[ "${1:-}" =~ ^[0-9a-f]{40}$ ]]; then echo "${1:0:7}"; else echo "-"; fi; }

ledger_line() {  # ledger_line <名称> <账本> <附加条件>
    local open closed win real unreal
    open=$(num "$(q "SELECT COUNT(*) FROM sim_trade WHERE book='$2' AND status='open' $3;")")
    closed=$(num "$(q "SELECT COUNT(*) FROM sim_trade WHERE book='$2' AND status='closed' $3;")")
    win=$(num "$(q "SELECT COUNT(*) FROM sim_trade WHERE book='$2' AND status='closed' AND pnl_usd > 0 $3;")")
    real=$(num "$(q "SELECT ROUND(IFNULL(SUM(CASE WHEN status='closed' THEN pnl_usd ELSE realized_usd END),0),2) FROM sim_trade WHERE book='$2' $3;")")
    unreal=$(num "$(q "SELECT ROUND(IFNULL(SUM(qty*last_price - amount_usd*qty/qty_initial),0),2) FROM sim_trade WHERE book='$2' AND status='open' $3;")")
    echo "| $1 | $open | $closed | $win | $real | $unreal |"
}

# 会触发“马上推送”的关键状态（不含时间，避免每次都推）
status_key() {
    local health=$1
    echo "$(sha "$(read_text "$VERSION_FILE")") $(sha "$(read_text "$FAILED_FILE")") $(sha "$(read_text "$START_FAILED_FILE")")" \
        "$(word "$(systemctl is-active $SERVICE 2>/dev/null)")" \
        "$(echo "$health" | jq -r '[.ok, .startupDone, .scanRunning, .lastScanStatus] | map(tostring) | join(" ")' 2>/dev/null)"
}

build_status() {
    local health=$1 log_file="$APP_DIR/logs/phoenixscout.log"
    hv() { echo "$health" | jq -r ".$1 | if . == null then \"?\" else tostring end" 2>/dev/null; }
    echo "# PhoenixScout 服务器状态摘要"
    echo
    echo "- 生成时间：$(TZ=Asia/Ho_Chi_Minh date '+%Y-%m-%d %H:%M:%S +07')"
    echo "- 版本：$(sha "$(read_text "$VERSION_FILE")")"
    echo "- 构建失败的提交：$(sha "$(read_text "$FAILED_FILE")")，启动失败已换回的提交：$(sha "$(read_text "$START_FAILED_FILE")")"
    echo "- 服务：$(word "$(systemctl is-active $SERVICE 2>/dev/null)")，自动更新：$(word "$(systemctl is-active $TIMER 2>/dev/null)")"
    echo "- 健康：ok=$(word "$(hv ok)")，启动检查完成=$(word "$(hv startupDone)")，正在扫描=$(word "$(hv scanRunning)")"
    echo "- 内存：$(num "$(free -m 2>/dev/null | awk 'NR==2{print $3}')")M / $(num "$(free -m 2>/dev/null | awk 'NR==2{print $2}')")M，硬盘已用 $(num "$(df -P / 2>/dev/null | awk 'NR==2{sub("%","",$5); print $5}')")%"
    echo "- 今天日志 WARN/ERROR 条数：$(num "$(grep -E "^$(date +%F)" "$log_file" 2>/dev/null | grep -cE ' (WARN|ERROR) ')")"
    echo
    echo "## 最近 7 次扫描（时间为 UTC）"
    echo
    echo "| 扫描日 | 状态 | 完成时间 | A 级 | B 级 |"
    echo "|---|---|---|---:|---:|"
    q "SELECT s.scan_day, s.status, IFNULL(s.finished_at,'-'),
              (SELECT COUNT(*) FROM rec_daily r WHERE r.scan_day = s.scan_day AND r.grade='A'),
              (SELECT COUNT(*) FROM rec_daily r WHERE r.scan_day = s.scan_day AND r.grade='B')
       FROM scan_run s ORDER BY s.scan_day DESC LIMIT 7;" | while read -r d st fin a b; do
        echo "| $(when "$d") | $(word "$st") | $(when "$fin") | $(num "$a") | $(num "$b") |"
    done
    echo
    echo "## 推荐核对"
    echo
    echo "- 最近一次扫描的推荐里，研究最新评级为 C（淘汰）的币数：$(num "$(q "SELECT COUNT(*) FROM rec_daily r WHERE r.scan_day = (SELECT MAX(scan_day) FROM scan_run WHERE status IN ('ok','partial')) AND r.coin_id IN (SELECT g.coin_id FROM research_grade g JOIN (SELECT coin_id, MAX(id) mid FROM research_grade GROUP BY coin_id) l ON g.id = l.mid WHERE g.grade = 'C');")")（应为 0）"
    echo "- 研究过的币：$(num "$(q "SELECT COUNT(DISTINCT coin_id) FROM research_raw;")")，最近研究时间：$(when "$(q "SELECT MAX(researched_at) FROM research_raw;")")"
    echo
    echo "## 模拟台账（只记账，美元）"
    echo
    echo "| 账本 | 持仓 | 已平仓 | 其中赚钱 | 已实现 | 未实现（未扣卖出费） |"
    echo "|---|---:|---:|---:|---:|---:|"
    ledger_line "选币台账（$SPLIT_DAY 前入场）" track "AND opened_day < '$SPLIT_DAY'"
    ledger_line "选币台账（$SPLIT_DAY 起入场）" track "AND opened_day >= '$SPLIT_DAY'"
    ledger_line "模拟组合" portfolio ""
}

push_status() {  # push_status <摘要文件>
    local blob tree commit
    if [ ! -d "$STATUS_DIR/.git" ]; then
        install -d -o "$RUN_USER" -g "$RUN_USER" "$STATUS_DIR" 2>/dev/null || mkdir -p "$STATUS_DIR"
        as_user git init --quiet "$STATUS_DIR" || return 1
    fi
    blob=$(as_user git -C "$STATUS_DIR" hash-object -w --stdin < "$1") || return 1
    tree=$(printf '100644 blob %s\tstatus.md\n' "$blob" | as_user git -C "$STATUS_DIR" mktree) || return 1
    commit=$(as_user git -C "$STATUS_DIR" -c user.name="PhoenixScout server" \
        -c user.email="phoenixscout-server@users.noreply.github.com" commit-tree "$tree" -m "服务器状态摘要") || return 1
    as_user env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -i $STATUS_KEY -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$RUN_HOME/.ssh/known_hosts -o ConnectTimeout=20" \
        git -C "$STATUS_DIR" push --quiet --force "$STATUS_PUSH_URL" "$commit:refs/heads/$STATUS_BRANCH" 2>>"$LOG_FILE" || return 1
    as_user git -C "$STATUS_DIR" prune --expire=1.day.ago 2>/dev/null
    return 0
}

main() {
    local health key tmp stamp="$BIN/status-last.txt"
    health=$(health_json)
    if [ "${1:-}" = --print ]; then build_status "$health"; return 0; fi
    [ -f "$STATUS_KEY" ] || return 0
    key=$(status_key "$health")
    if [ "$(cat "$stamp" 2>/dev/null)" = "$key" ] \
        && [ $(( $(date +%s) - $(stat -c %Y "$stamp") )) -lt "$STATUS_EVERY" ]; then return 0; fi
    tmp=$(mktemp)
    build_status "$health" > "$tmp"
    if push_status "$tmp"; then echo "$key" > "$stamp"; else log "状态摘要推送失败，下一轮重试"; fi
    rm -f "$tmp"
}

# 被测试脚本 source 时只定义函数，不运行
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; exit 0; fi
