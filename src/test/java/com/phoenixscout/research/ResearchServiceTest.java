package com.phoenixscout.research;

import com.phoenixscout.config.PsProperties;
import com.phoenixscout.notify.TelegramNotifier;
import com.phoenixscout.support.TestDb;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.util.ArrayList;
import java.util.List;

import static org.junit.jupiter.api.Assertions.*;

class ResearchServiceTest {

    static String item(boolean ok, String extra) {
        return "{\"ok\":" + ok + ",\"claim\":\"已核实\"" + extra
                + ",\"sources\":[{\"url\":\"https://example.org/a\",\"date\":\"2026-10-10\"}]}";
    }

    static String research(boolean liquidityOk) {
        return "{\"coin_id\":\"hero\",\"researched_at\":\"2026-10-17T03:00:00Z\",\"items\":{"
                + "\"identity\":" + item(true, "") + ","
                + "\"supply_verifiable\":" + item(true, "") + ","
                + "\"economic_activity\":" + item(true, "") + ","
                + "\"value_capture\":" + item(true, ",\"mechanism\":\"buyback\"") + ","
                + "\"liquidity\":" + item(liquidityOk, ",\"spot_volume_30d_usd\":5e7") + ","
                + "\"no_security_issue\":" + item(true, "") + ","
                + "\"data_consistent\":" + item(true, "") + ","
                + "\"supply_growth\":" + item(true, ",\"supply_growth_12m_pct\":10") + "},"
                + "\"scenario_inputs\":{\"price_usd\":1.0,\"circulating_supply\":1e8,\"total_supply\":2e8,"
                + "\"supply_by_month\":{\"12\":1.1e8,\"36\":1.2e8},\"annual_revenue_usd\":2e7,"
                + "\"revenue_growth\":{\"conservative\":0.0,\"base\":0.5,\"optimistic\":1.0},"
                + "\"peer_multiples\":{\"p25\":8,\"median\":15,\"p75\":25}},"
                + "\"risks\":[\"代币解锁\"],\"unverified\":[\"持币集中度\"],\"summary_reason\":\"收入增长且已执行回购\"}";
    }

    static class Capture extends TelegramNotifier {
        final List<String> sent = new ArrayList<>();

        Capture() {
            super(new PsProperties.Telegram("x", "y", false));
        }

        @Override
        public boolean send(String text) {
            sent.add(text);
            return true;
        }
    }

    @Test
    void gradesAThenDowngradeAndRejectsBadFile(@TempDir Path dir) throws Exception {
        var db = new TestDb(dir);
        db.jdbc.update("INSERT INTO market_snapshot(scan_day, coin_id, symbol, name, price, market_cap, fdv, requested_at)"
                + " VALUES ('2026-10-17','hero','hero','Hero',1.0,1e8,2e8,'t')");
        Path rd = Files.createDirectories(dir.resolve("research"));
        var tg = new Capture();
        var svc = new ResearchService(rd, db.jdbc, tg, Clock.systemUTC());

        Files.writeString(rd.resolve("research-2026-10-17-hero.json"), research(true));
        assertEquals(1, svc.ingest());
        assertEquals("A", svc.previousGrade("hero"));
        assertTrue(tg.sent.isEmpty(), "研究 9 项通过不直接推送，要等每日扫描核对推荐门槛");
        String msg = svc.aMessage("hero", new com.fasterxml.jackson.databind.ObjectMapper().readTree(research(true)),
                ChecklistEvaluator.evaluate(new com.fasterxml.jackson.databind.ObjectMapper().readTree(research(true)), "A", 1.0),
                svc.market("hero"), "A");
        assertTrue(msg.contains("新 A 级：Hero（HERO）"), msg);
        assertTrue(msg.contains("https://example.org/a"));
        assertTrue(msg.contains("情景推算，不是预测或承诺"));
        assertEquals(0, svc.ingest(), "同一文件只处理一次");

        // 真的作为 A 级推荐过，才推送降级
        db.jdbc.update("INSERT INTO rec_daily(scan_day, coin_id, name, grade, rank) VALUES (?, 'hero', 'Hero', 'A', 1)",
                java.time.LocalDate.now(java.time.ZoneOffset.UTC).toString());
        Files.writeString(rd.resolve("research-2026-10-18-hero.json"), research(false));
        svc.ingest();
        assertEquals("B", svc.previousGrade("hero"));
        assertTrue(tg.sent.get(0).contains("降级"));
        assertTrue(tg.sent.get(0).contains("现货流动性"));

        // 规则版本变了：最近一份研究按新规则重新评级（这里结果相同，不新增记录）
        db.jdbc.update("DELETE FROM kv WHERE k = 'research:regraded'");
        assertEquals(0, svc.regradeIfRulesChanged());

        Files.writeString(rd.resolve("research-bad.json"), "{not json");
        svc.ingest();
        assertTrue(tg.sent.get(tg.sent.size() - 1).contains("格式不对"));
    }

    @Test
    void gradeKeepsResearchDateAcrossRegrade(@TempDir Path dir) throws Exception {
        var db = new TestDb(dir);
        Path rd = Files.createDirectories(dir.resolve("research"));
        var svc = new ResearchService(rd, db.jdbc, new Capture(), Clock.systemUTC());
        Files.writeString(rd.resolve("research-2026-10-17-hero.json"), research(true));
        assertEquals(1, svc.ingest());
        assertEquals("2026-10-17T03:00:00Z", db.jdbc.queryForObject("SELECT researched_at FROM research_grade ORDER BY id DESC LIMIT 1", String.class),
                "研究日期取研究文件里的 researched_at");
        // 规则版本变化后重评，结果不同（新增一条）：研究日期沿用原研究，不用重评时间
        db.jdbc.update("UPDATE research_raw SET json = ?", research(false));
        db.jdbc.update("DELETE FROM kv WHERE k = 'research:regraded'");
        assertEquals(1, svc.regradeIfRulesChanged());
        var last = db.jdbc.queryForMap("SELECT grade, researched_at, graded_at FROM research_grade ORDER BY id DESC LIMIT 1");
        assertEquals("B", last.get("grade"));
        assertEquals("2026-10-17T03:00:00Z", last.get("researched_at"));
        assertNotEquals("2026-10-17T03:00:00Z", last.get("graded_at"));
    }

    @Test
    void missingSourceDateFailsItem() throws Exception {
        var om = new com.fasterxml.jackson.databind.ObjectMapper();
        var r = om.readTree(research(true).replace("\"date\":\"2026-10-10\"", "\"date\":\"recent\""));
        var res = ChecklistEvaluator.evaluate(r, "A", 1.0);
        assertEquals("B", res.grade());
        assertTrue(res.failed().contains("identity"));
        assertFalse(res.failed().contains("valuation_5x"), "第 7 项由代码计算，不依赖来源");
    }

    @Test
    void pathCRequiresAudit() throws Exception {
        var om = new com.fasterxml.jackson.databind.ObjectMapper();
        var res = ChecklistEvaluator.evaluate(om.readTree(research(true)), "C", 1.0);
        assertTrue(res.failed().contains("audit"));
    }

    @Test
    void lowCirculatingRatioFailsWithoutEvidence() throws Exception {
        var om = new com.fasterxml.jackson.databind.ObjectMapper();
        var res = ChecklistEvaluator.evaluate(om.readTree(research(true).replace("\"total_supply\":2e8", "\"total_supply\":5e8")), "A", 1.0);
        assertTrue(res.failed().contains("supply_growth"), "流通量只占 20%");
    }

    @Test
    void highSupplyGrowthWithoutEvidenceFails() throws Exception {
        var om = new com.fasterxml.jackson.databind.ObjectMapper();
        var res = ChecklistEvaluator.evaluate(om.readTree(research(true).replace("\"supply_growth_12m_pct\":10", "\"supply_growth_12m_pct\":30")), "A", 1.0);
        assertTrue(res.failed().contains("supply_growth"));
    }
}
