// tsupdater：手机端自动更新器
// 作用：查 GitHub 上最新 release，跟本地版本号比对，有新版就下载 tailscaled/tailscale、
//      校验 sha256、原子替换、重启守护进程。
// 为什么要自己写而不走 curl：Android 系统里通常没有 curl/wget，
//      模块拿不到下载工具，所以编一个 2MB 的静态二进制，自带 HTTP 和三路镜像回退。
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

var (
	repo    = envOr("TSUPD_REPO", "wjx2951874/tailscaled-magisk")
	dataDir = envOr("TSUPD_DATA", "/data/adb/tailscale")
	// 国内直连 GitHub 经常 0%，这几个镜像按顺序回退
	// 前缀形式：镜像域名 + 原始 github 地址
	mirrors = []string{
		"",
		"https://ghfast.top/",
		"https://gh-proxy.com/",
		"https://ghproxy.net/",
	}
	client = &http.Client{Timeout: 60 * time.Second}
)

func envOr(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func logf(format string, a ...any) {
	line := fmt.Sprintf("[%s] %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, a...))
	f, err := os.OpenFile(filepath.Join(dataDir, "update.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0644)
	if err == nil {
		defer f.Close()
		if st, _ := f.Stat(); st != nil && st.Size() > 256*1024 {
			os.Truncate(filepath.Join(dataDir, "update.log"), 0)
		}
		f.WriteString(line)
	}
	fmt.Print(line)
}

// get 先直连，失败后依次走镜像（只对 github.com 的地址套前缀）
func get(u string) ([]byte, error) {
	var lastErr error
	for _, m := range mirrors {
		target := u
		if m != "" {
			if !strings.HasPrefix(u, "https://github.com/") {
				continue // 镜像只代理 github.com
			}
			target = m + u
		}
		req, _ := http.NewRequest("GET", target, nil)
		req.Header.Set("User-Agent", "tsupdater/1.0")
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		body, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			lastErr = err
			continue
		}
		if resp.StatusCode != 200 {
			lastErr = fmt.Errorf("%s -> HTTP %d", target, resp.StatusCode)
			continue
		}
		return body, nil
	}
	return nil, lastErr
}

// release 标题可能是「tailscaled v1.106.8 (linux/arm64)」，所以不能死抠 <title>vX</title>
var atomTag = regexp.MustCompile(`(v[0-9]+\.[0-9]+\.[0-9]+)`)

// latestTag 取仓库最新 release 的 tag。API 挂了就退回 atom 订阅源。
func latestTag() (string, error) {
	apiURL := fmt.Sprintf("https://api.github.com/repos/%s/releases/latest", repo)
	if body, err := get(apiURL); err == nil {
		var r struct {
			TagName string `json:"tag_name"`
		}
		if json.Unmarshal(body, &r) == nil && r.TagName != "" {
			return r.TagName, nil
		}
	}
	feed := fmt.Sprintf("https://github.com/%s/releases.atom", repo)
	body, err := get(feed)
	if err != nil {
		return "", err
	}
	if m := atomTag.FindSubmatch(body); len(m) > 1 {
		return string(m[1]), nil
	}
	return "", fmt.Errorf("atom 里没找到版本号")
}

// 不走 API 取资产地址：GitHub 对匿名访问限流很凶（手机出口 IP 上尤其常见 403），
// releases/download 的地址是按 tag 拼出来的固定规律，直接拼更省事也更快。
func assetURL(tag, name string) string {
	return fmt.Sprintf("https://github.com/%s/releases/download/%s/%s", repo, tag, name)
}

func download(url, dst string) error {
	body, err := get(url)
	if err != nil {
		return err
	}
	return os.WriteFile(dst, body, 0755)
}

func sha256Of(path string) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	h := sha256.New()
	io.Copy(h, f)
	return hex.EncodeToString(h.Sum(nil))
}

func currentVersion() string {
	b, err := os.ReadFile(filepath.Join(dataDir, "version"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func restartDaemon() {
	if os.Getenv("TSUPD_NORESTART") == "1" {
		logf("跳过重启（调试模式）")
		return
	}
	script := "/data/adb/modules/demu_tailscaled/start.sh"
	exec.Command("pkill", "-f", filepath.Join(dataDir, "bin/tailscaled")).Run()
	time.Sleep(2 * time.Second)
	if _, err := os.Stat(script); err == nil {
		cmd := exec.Command("sh", script)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			logf("重启脚本执行失败：%v", err)
		}
		return
	}
	logf("找不到 %s，未能重启，下次开机会自动拉起", script)
}

func main() {
	checkOnly := false
	forced := false
	for _, a := range os.Args[1:] {
		switch a {
		case "-check", "--check":
			checkOnly = true
		case "-force", "--force":
			forced = true
		}
	}
	os.MkdirAll(filepath.Join(dataDir, "bin"), 0755)

	cur := currentVersion()
	tag, err := latestTag()
	if err != nil {
		logf("查询最新版本失败：%v", err)
		os.Exit(1)
	}
	if tag == cur && !forced {
		logf("已是最新 %s，无需更新", cur)
		return
	}
	logf("发现新版 %s（本地 %s）", tag, func() string {
		if cur == "" {
			return "未知"
		}
		return cur
	}())
	if checkOnly {
		return
	}

	tmp := filepath.Join(dataDir, "tmp")
	os.RemoveAll(tmp)
	os.MkdirAll(tmp, 0755)
	defer os.RemoveAll(tmp)

	sums := map[string]string{}
	{
		p := filepath.Join(tmp, "SHA256SUMS")
		if err := download(assetURL(tag, "SHA256SUMS"), p); err == nil {
			b, _ := os.ReadFile(p)
			for _, line := range strings.Split(string(b), "\n") {
				f := strings.Fields(line)
				if len(f) == 2 {
					sums[f[1]] = f[0]
				}
			}
		}
	}

	for _, name := range []string{"tailscaled", "tailscale"} {
		p := filepath.Join(tmp, name)
		if err := download(assetURL(tag, name), p); err != nil {
			logf("下载 %s 失败：%v", name, err)
			os.Exit(1)
		}
		if want, ok := sums[name]; ok {
			if got := sha256Of(p); got != want {
				logf("%s 校验失败：期望 %s 实得 %s", name, want, got)
				os.Exit(1)
			}
			logf("%s 校验通过", name)
		}
		final := filepath.Join(dataDir, "bin", name)
		if _, err := os.Stat(final); err == nil {
			os.Rename(final, final+".bak")
		}
		os.Chmod(p, 0755)
		if err := os.Rename(p, final); err != nil {
			logf("替换 %s 失败：%v", name, err)
			os.Exit(1)
		}
		logf("%s 已更新到 %s", name, tag)
	}

	os.WriteFile(filepath.Join(dataDir, "version"), []byte(tag+"\n"), 0644)
	logf("更新完成：%s", tag)
	restartDaemon()
}
