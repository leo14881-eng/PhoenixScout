package com.phoenixscout;

import org.junit.jupiter.api.Test;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.*;
import static org.junit.jupiter.api.Assumptions.assumeFalse;

/** 服务器脚本（scripts/linux/common.sh）离线测试：在临时目录运行 src/test/scripts/linux-scripts-test.sh，不联网、不碰系统目录。 */
class LinuxScriptsTest {

    @Test
    void commonShFunctions() throws Exception {
        assumeFalse(System.getProperty("os.name").toLowerCase().contains("win"), "服务器脚本只在 Linux 上测试");
        Path root = Path.of("").toAbsolutePath();
        Process p = new ProcessBuilder("bash", root.resolve("src/test/scripts/linux-scripts-test.sh").toString(), root.toString())
                .redirectErrorStream(true).start();
        assertTrue(p.waitFor(60, TimeUnit.SECONDS), "脚本测试超时");
        String out = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
        assertEquals(0, p.exitValue(), out);
        assertFalse(out.contains("FAIL"), out);
        assertTrue(Files.exists(root.resolve("scripts/linux/common.sh")));
    }
}
