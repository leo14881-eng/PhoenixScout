package com.phoenixscout.scan;

import com.phoenixscout.config.PsProperties;
import com.phoenixscout.notify.TelegramNotifier;
import com.phoenixscout.support.TestDb;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Path;
import java.time.Instant;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

/** 2026-12-16 审计修复：数据质量异常推送、“今日淘汰”的上一日、研究 14 天按研究日期。 */
class ScanAuditFixesTest {

    static class Capture extends TelegramNotifier {
        final List<String> sent = new ArrayList<>();
        boolean ok = true;

        Capture() {
            super(new PsProperties.Telegram("x", "y", false));
        }

        @Override
        public boolean send(String text) {
            sent.add(text);
            return ok;
        }
    }

    static final LocalDate DAY = LocalDate.of(2026, 12, 16);

    @Test
    void qualityAlertOncePerDayAndRetriesAfterFailedSend(@TempDir Path dir) {
        var db = new TestDb(dir);
        var tg = new Capture();
        Instant now = Instant.parse("2026-12-16T00:50:00Z");
        tg.ok = false;
        assertFalse(DailyScanService.qualityAlert(db.jdbc, tg, now, DAY, List.of("DefiLlama 收入概览获取失败（500），路径 B 今日未运行")));
        assertEquals(1, tg.sent.size());
        assertTrue(tg.sent.get(0).contains("数据质量异常") && tg.sent.get(0).contains("路径 B 今日未运行"), tg.sent.get(0));
        tg.ok = true;
        assertTrue(DailyScanService.qualityAlert(db.jdbc, tg, now, DAY, List.of("x")), "上次没发出去，同日再跑要补发");
        assertFalse(DailyScanService.qualityAlert(db.jdbc, tg, now, DAY, List.of("x")), "同一天已成功推送过不再推");
        assertEquals(2, tg.sent.size());
        assertTrue(DailyScanService.qualityAlert(db.jdbc, tg, now, DAY.plusDays(1), List.of("x")), "第二天照常推");
    }

    static void run(TestDb db, LocalDate d, String status) {
        db.jdbc.update("INSERT INTO scan_run(scan_day, started_at, status) VALUES (?,?,?)", d.toString(), "t", status);
    }

    @Test
    void previousDayIsLastCompletedScanNotLastDayWithRecs(@TempDir Path dir) {
        var db = new TestDb(dir);
        LocalDate d1 = DAY.minusDays(3), d2 = DAY.minusDays(2), d3 = DAY.minusDays(1);
        run(db, d1, "ok");
        db.jdbc.update("INSERT INTO rec_daily(scan_day, coin_id, name, grade, rank) VALUES (?, 'x', 'X', 'B', 1)", d1.toString());
        run(db, d2, "partial");     // 当天没有推荐
        run(db, d3, "failed");      // 失败的不算
        assertEquals(d2.toString(), DailyScanService.previousScanDay(db.jdbc, DAY),
                "上一日取上一次实际完成的扫描（d2 没有推荐），不回头取 d1，避免旧推荐反复出现在今日淘汰");
        assertEquals(d1.toString(), DailyScanService.previousScanDay(db.jdbc, d2));
        assertNull(DailyScanService.previousScanDay(db.jdbc, d1));
    }

    static void grade(TestDb db, String coin, String grade, String gradedAt, String researchedAt) {
        db.jdbc.update("INSERT INTO research_grade(coin_id, research_file, graded_at, researched_at, grade, failed_items, detail)"
                + " VALUES (?,?,?,?,?,?,?)", coin, "f.json", gradedAt, researchedAt, grade, "[]", "{}");
    }

    @Test
    void researchAValidityUsesResearchDate(@TempDir Path dir) {
        var db = new TestDb(dir);
        Instant now = Instant.parse("2026-12-16T00:50:00Z");
        grade(db, "old", "A", "2026-12-15T00:00:00Z", "2026-11-20T00:00:00Z");   // 昨天重评，但研究是 26 天前 → 过期
        grade(db, "fresh", "A", "2026-12-15T00:00:00Z", "2026-12-10T00:00:00Z");
        grade(db, "legacy", "A", "2026-12-14T00:00:00Z", null);                  // 老记录没有研究日期 → 退回 graded_at
        assertEquals(List.of("legacy", "fresh"), DailyScanService.latestResearchA(db.jdbc, now));
    }
}
