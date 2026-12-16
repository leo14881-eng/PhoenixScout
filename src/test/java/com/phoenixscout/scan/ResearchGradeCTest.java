package com.phoenixscout.scan;

import com.phoenixscout.support.TestDb;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Path;
import java.util.Set;

import static org.junit.jupiter.api.Assertions.*;

/** 第十七条：最新研究评级为 C 的币 = 淘汰，不进入 A/B 推荐与选币台账。 */
class ResearchGradeCTest {

    static void grade(TestDb db, String coin, String g) {
        db.jdbc.update("INSERT INTO research_grade(coin_id, research_file, graded_at, grade, failed_items, detail) VALUES (?,?,?,?,?,?)",
                coin, "f.md", "2026-12-01T00:00:00Z", g, "[]", "{}");
    }

    @Test
    void onlyLatestGradeCounts(@TempDir Path dir) {
        var db = new TestDb(dir);
        grade(db, "x", "B");
        grade(db, "x", "C");      // 最新为 C → 淘汰
        grade(db, "y", "C");
        grade(db, "y", "A");      // 后来又评 A → 不算
        grade(db, "z", "B");
        assertEquals(Set.of("x"), DailyScanService.latestResearchC(db.jdbc));
        assertTrue(DailyScanService.RESEARCH_C_FAIL.contains("C"));
    }
}
