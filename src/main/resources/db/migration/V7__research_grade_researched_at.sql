-- 研究日期：“研究 14 天内有效”按研究本身的日期（研究文件里的 researched_at）算，不按入库/重评时间 graded_at 算
ALTER TABLE research_grade ADD COLUMN researched_at TEXT;
-- 回填：按 研究文件名 对应 research_raw；重新评级的记录文件名带“（V2.x 重新评级）”后缀
UPDATE research_grade SET researched_at = (
    SELECT r.researched_at FROM research_raw r
    WHERE r.coin_id = research_grade.coin_id
      AND (r.research_file = research_grade.research_file OR research_grade.research_file LIKE r.research_file || '（%')
    ORDER BY length(r.research_file) DESC LIMIT 1);
