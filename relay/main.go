// demuproxy：只监听 127.0.0.1 的极简正向代理，给 tailscaled 做出网中继用。
// 存在的原因：TUN 模式下 tailscaled 自己的 dial 带 0x80000 标记，会跟安卓当前路由冲突导致超时；
// 让它只连本机回环，真正的出网交给这个普通身份进程完成，问题就绕开了。
// 只支持 CONNECT（https）和绝对路径 GET/POST（http），无认证，只监听回环所以不对外暴露。
package main

import (
	"flag"
	"io"
	"log"
	"net"
	"strings"
	"time"
)

var (
	listen = flag.String("listen", "127.0.0.1:7899", "监听地址")
	quiet  = flag.Bool("q", true, "少打日志")
)

func main() {
	flag.Parse()
	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatalf("listen %s: %v", *listen, err)
	}
	log.Printf("demuproxy 监听 %s", *listen)
	for {
		c, err := ln.Accept()
		if err != nil {
			continue
		}
		go handle(c)
	}
}

func handle(c net.Conn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(60 * time.Second))
	br := make([]byte, 0)
	buf := make([]byte, 4096)
	n, err := c.Read(buf)
	if err != nil || n == 0 {
		return
	}
	br = append(br, buf[:n]...)
	head := string(br)
	line := strings.SplitN(head, "\r\n", 2)[0]
	parts := strings.Fields(line)
	if len(parts) < 2 {
		return
	}
	method, target := parts[0], parts[1]

	if strings.EqualFold(method, "CONNECT") {
		up, err := net.DialTimeout("tcp", target, 12*time.Second)
		if err != nil {
			c.Write([]byte("HTTP/1.1 502 Bad Gateway\r\n\r\n"))
			return
		}
		defer up.Close()
		c.Write([]byte("HTTP/1.1 200 Connection established\r\n\r\n"))
		c.SetDeadline(time.Time{})
		go io.Copy(up, c)
		io.Copy(c, up)
		return
	}

	// 普通 http 代理请求：target 是绝对 URL
	if !strings.HasPrefix(target, "http://") {
		c.Write([]byte("HTTP/1.1 400 Bad Request\r\n\r\n"))
		return
	}
	hostport := strings.TrimPrefix(target, "http://")
	if i := strings.IndexByte(hostport, '/'); i >= 0 {
		hostport = hostport[:i]
	}
	if !strings.Contains(hostport, ":") {
		hostport += ":80"
	}
	up, err := net.DialTimeout("tcp", hostport, 12*time.Second)
	if err != nil {
		c.Write([]byte("HTTP/1.1 502 Bad Gateway\r\n\r\n"))
		return
	}
	defer up.Close()
	// 把请求行改回相对路径，其余头部原样转发
	rest := ""
	if i := strings.Index(head, "\r\n"); i >= 0 {
		rest = head[i+2:]
		path := "/"
		if j := strings.Index(strings.TrimPrefix(target, "http://"), "/"); j >= 0 {
			path = strings.TrimPrefix(target, "http://")[j:]
		}
		head = method + " " + path + " HTTP/1.1\r\n" + rest
	}
	up.Write([]byte(head))
	c.SetDeadline(time.Time{})
	go io.Copy(up, c)
	io.Copy(c, up)
}
