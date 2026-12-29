#!/usr/bin/env bash
# scripts/linux/status-push.sh 的离线测试：临时目录 + 本地裸仓库，不联网、不碰 /opt 和 systemd。
set -uo pipefail
ROOT=${1:?仓库根目录}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# shellcheck source=/dev/null
. "$ROOT/scripts/linux/status-push.sh"
RUN_USER=$(id -un); RUN_HOME=$T/home
APP_DIR=$T/app; BIN=$APP_DIR/app; LOG_FILE=$T/log.txt; DB=$APP_DIR/data/phoenixscout.db
VERSION_FILE=$BIN/version.txt; FAILED_FILE=$BIN/failed.txt; START_FAILED_FILE=$BIN/sfailed.txt
CONFIG=$APP_DIR/config/application-local.yml
STATUS_DIR=$T/status; STATUS_KEY=$T/key; STATUS_PUSH_URL=$T/remote.git
mkdir -p "$BIN" "$APP_DIR/data" "$APP_DIR/logs" "$APP_DIR/config"
git init --quiet --bare "$STATUS_PUSH_URL"
SECRET=SECRET-TOKEN-123
echo "bot-token: $SECRET" > "$CONFIG"
echo "$(date +%F) 01:00:00 ERROR x $SECRET" > "$APP_DIR/logs/phoenixscout.log"
printf '%040d' 0 | tr 0 a > "$VERSION_FILE"
systemctl() { echo active; }
HEALTH='{"ok":true,"startupDone":true,"scanRunning":false,"lastScanStatus":"ok","lastScanError":"'$SECRET'"}'
health_json() { echo "$HEALTH"; }

check "过滤：不认识的内容写成 ?" '[ "$(num "1; $SECRET")" = "?" ] && [ "$(word "$SECRET x")" = "?" ] && [ "$(when "$SECRET")" = "?" ] && [ "$(sha "$SECRET")" = "-" ]'
main
check "没有部署密钥时不推送" '! git -C "$STATUS_PUSH_URL" rev-parse -q --verify refs/heads/server-status >/dev/null'
touch "$STATUS_KEY"
check "数据库不存在时摘要也能生成" '[[ "$(main --print)" == *"版本：aaaaaaa"* ]]'

if command -v sqlite3 >/dev/null; then
    cat "$ROOT"/src/main/resources/db/migration/V[1-7]__*.sql | sqlite3 "$DB"
    sqlite3 "$DB" "INSERT INTO scan_run(scan_day,started_at,finished_at,status) VALUES ('2026-12-31','2026-12-31T02:00:00Z','2026-12-31T02:30:00Z','ok');
      INSERT INTO rec_daily(scan_day,coin_id,name,grade,rank) VALUES ('2026-12-31','x','X','B',1),('2026-12-31','y','Y','B',2);
      INSERT INTO research_grade(coin_id,research_file,graded_at,grade,failed_items,detail) VALUES ('x','f','2026-12-30','B','[]','{}'),('x','f2','2026-12-31','C','[]','{}');
      INSERT INTO sim_trade(book,coin_id,path,opened_day,entry_price,amount_usd,qty_initial,qty,risk_usd,stop_loss,reason,status,peak_close,min_close,last_price,last_day,pnl_usd)
        VALUES ('track','x','B','2026-12-01',1,1000,1000,0,350,0.65,'r','closed',1,1,0.9,'2026-12-20',-100),
               ('track','y','B','2026-12-31',1,1000,1000,1000,350,0.65,'r','open',1,1,1.2,'2026-12-31',NULL);" || { echo "FAIL 建测试数据"; fail=1; }
    out=$(main --print)
    check "扫描行：A/B 级数量" 'echo "$out" | grep -qF "| 2026-12-31 | ok | 2026-12-31T02:30:00 | 0 | 2 |"'
    check "C 级仍在推荐里会显示出来（取最新评级）" 'echo "$out" | grep -qF "的币数：1（应为 0）"'
    check "台账按修复日前后分开" 'echo "$out" | grep -qF "前入场） | 0 | 1 | 0 | -100.0 | 0.0 |" && echo "$out" | grep -qF "起入场） | 1 | 0 | 0 | 0.0 | 200.0 |"'
else
    echo "skip 没有 sqlite3，跳过数据库部分"
fi

main
remote() { git -C "$STATUS_PUSH_URL" show server-status:status.md; }
check "推送到 server-status 分支" '[[ "$(remote)" == *"版本：aaaaaaa"* ]]'
check "分支只有一个文件、一次提交" '[ "$(git -C "$STATUS_PUSH_URL" ls-tree --name-only server-status)" = status.md ] && [ "$(git -C "$STATUS_PUSH_URL" rev-list --count server-status)" = 1 ]'
check "没有推其他分支" '[ "$(git -C "$STATUS_PUSH_URL" for-each-ref | wc -l)" -eq 1 ]'
check "不含配置、日志和错误原文" '[[ "$(remote)" != *"$SECRET"* ]]'
c1=$(git -C "$STATUS_PUSH_URL" rev-parse server-status)
main
check "没有变化时不重复推" '[ "$(git -C "$STATUS_PUSH_URL" rev-parse server-status)" = "$c1" ]'
printf '%040d' 0 | tr 0 b > "$VERSION_FILE"
main
check "版本变化马上推，仍只有一次提交" '[[ "$(remote)" == *"版本：bbbbbbb"* ]] && [ "$(git -C "$STATUS_PUSH_URL" rev-list --count server-status)" = 1 ]'
HEALTH=''
systemctl() { echo inactive; }
main
check "服务停了也能推，并写明 inactive" '[[ "$(remote)" == *"服务：inactive"* ]]'
STATUS_PUSH_URL=$T/nowhere.git; printf '%040d' 0 | tr 0 c > "$VERSION_FILE"
check "推送失败不报错退出，只记日志" 'main; grep -q "状态摘要推送失败" "$LOG_FILE"'
check "auto-update.sh 更新前后都会调用" '[ "$(grep -c "^push_status_summary$" "$ROOT/scripts/linux/auto-update.sh")" -eq 2 ]'
exit $fail
