// demudns —— 极简 DNS 转发器。
//
// 背景：安卓没有 /etc/resolv.conf，而 Go 写的程序（tailscaled、tsupdater）解析域名
// 只认这个文件；文件不存在时 Go 会退回问 127.0.0.1:53 和 [::1]:53（见 net/dnsconfig.go）。
// 本程序就占住这两个地址，把查询转发给国内公共 DNS，不需要改任何系统文件。
//
// 只用标准库，静态编译，无外部依赖。
package main

import (
	"flag"
	"io"
	"log"
	"net"
	"os"
	"strings"
	"time"
)

var (
	upstreams []string
	logger    *log.Logger
	noAAAA    bool
)

func main() {
	listen := flag.String("listen", "127.0.0.1:53,[::1]:53", "监听地址，逗号分隔")
	up := flag.String("upstream", "223.5.5.5:53,119.29.29.29:53,114.114.114.114:53", "上游 DNS，逗号分隔")
	logFile := flag.String("log", "", "日志文件，留空则只输出到 stdout")
	na := flag.Bool("noaaaa", true, "对 AAAA 查询直接回空答案（安卓/移动网络多数没有可用 IPv6，留着会让程序先撞 IPv6 再超时）")
	flag.Parse()
	noAAAA = *na

	for _, s := range strings.Split(*up, ",") {
		if s = strings.TrimSpace(s); s != "" {
			if !strings.Contains(s, ":") {
				s += ":53"
			}
			upstreams = append(upstreams, s)
		}
	}
	if len(upstreams) == 0 {
		log.Fatal("没有可用的上游 DNS")
	}

	if *logFile != "" {
		f, err := os.OpenFile(*logFile, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0644)
		if err == nil {
			logger = log.New(f, "", log.LstdFlags)
		}
	}
	if logger == nil {
		logger = log.New(os.Stdout, "", log.LstdFlags)
	}

	logger.Printf("demudns 启动，上游：%v", upstreams)

	ok := 0
	for _, addr := range strings.Split(*listen, ",") {
		addr = strings.TrimSpace(addr)
		if addr == "" {
			continue
		}
		if udpAddr, err := net.ResolveUDPAddr("udp", addr); err == nil {
			if pc, err := net.ListenUDP("udp", udpAddr); err == nil {
				go serveUDP(pc)
				logger.Printf("UDP 监听 %s", addr)
				ok++
			} else {
				logger.Printf("UDP 监听 %s 失败：%v", addr, err)
			}
		}
		if ln, err := net.Listen("tcp", addr); err == nil {
			go serveTCP(ln)
			logger.Printf("TCP 监听 %s", addr)
			ok++
		}
	}
	if ok == 0 {
		logger.Fatal("一个监听都没起来")
	}
	select {}
}

// 只保留 A 记录：查询类型是 AAAA 时直接回一个「没有任何记录」的答案。
// 移动网络普遍没有可用 IPv6，而 Go 的解析器会同时问 A 和 AAAA，
// 拿到 IPv6 就会优先去拨，结果是 network is unreachable。
func emptyAAAA(q []byte) []byte {
	if len(q) < 12 {
		return nil
	}
	off := 12
	for off < len(q) {
		l := int(q[off])
		if l == 0 {
			off++
			break
		}
		if l&0xC0 == 0xC0 { // 压缩指针
			off += 2
			break
		}
		off += 1 + l
	}
	if off+4 > len(q) {
		return nil
	}
	if int(q[off])<<8|int(q[off+1]) != 28 { // 28 = AAAA
		return nil
	}
	end := off + 4
	resp := make([]byte, end)
	copy(resp, q[:end])
	resp[2] = 0x81 // QR=1, RD=1
	resp[3] = 0x80 // RA=1, RCODE=NOERROR
	resp[6], resp[7] = 0, 0
	resp[8], resp[9] = 0, 0
	resp[10], resp[11] = 0, 0
	return resp
}

func serveUDP(pc *net.UDPConn) {
	buf := make([]byte, 4096)
	for {
		n, raddr, err := pc.ReadFromUDP(buf)
		if err != nil {
			return
		}
		q := make([]byte, n)
		copy(q, buf[:n])
		if noAAAA {
			if r := emptyAAAA(q); r != nil {
				pc.WriteToUDP(r, raddr)
				continue
			}
		}
		go func(q []byte, raddr *net.UDPAddr) {
			if r := forwardUDP(q); r != nil {
				pc.WriteToUDP(r, raddr)
			}
		}(q, raddr)
	}
}

func forwardUDP(q []byte) []byte {
	for _, up := range upstreams {
		c, err := net.DialTimeout("udp", up, 2*time.Second)
		if err != nil {
			continue
		}
		c.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := c.Write(q); err != nil {
			c.Close()
			continue
		}
		buf := make([]byte, 4096)
		n, err := c.Read(buf)
		c.Close()
		if err != nil || n < 12 {
			continue
		}
		return buf[:n]
	}
	return nil
}

func serveTCP(ln net.Listener) {
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go handleTCP(c)
	}
}

// handleTCP 支持同一条 TCP 连接上连续多条查询（DNS over TCP 的标准做法）。
func handleTCP(c net.Conn) {
	defer c.Close()
	for {
		var l [2]byte
		if _, err := io.ReadFull(c, l[:]); err != nil {
			return
		}
		n := int(l[0])<<8 | int(l[1])
		if n == 0 {
			return
		}
		msg := make([]byte, n)
		if _, err := io.ReadFull(c, msg); err != nil {
			return
		}
		if noAAAA {
			if r := emptyAAAA(msg); r != nil {
				out := make([]byte, 2+len(r))
				out[0] = byte(len(r) >> 8)
				out[1] = byte(len(r))
				copy(out[2:], r)
				if _, err := c.Write(out); err != nil {
					return
				}
				continue
			}
		}
		reply := forwardTCP(msg)
		if reply == nil {
			return
		}
		out := make([]byte, 2+len(reply))
		out[0] = byte(len(reply) >> 8)
		out[1] = byte(len(reply))
		copy(out[2:], reply)
		if _, err := c.Write(out); err != nil {
			return
		}
	}
}

func forwardTCP(q []byte) []byte {
	for _, up := range upstreams {
		c, err := net.DialTimeout("tcp", up, 3*time.Second)
		if err != nil {
			continue
		}
		c.SetDeadline(time.Now().Add(5 * time.Second))
		pkt := make([]byte, 2+len(q))
		pkt[0] = byte(len(q) >> 8)
		pkt[1] = byte(len(q))
		copy(pkt[2:], q)
		if _, err := c.Write(pkt); err != nil {
			c.Close()
			continue
		}
		var l [2]byte
		if _, err := io.ReadFull(c, l[:]); err != nil {
			c.Close()
			continue
		}
		rn := int(l[0])<<8 | int(l[1])
		msg := make([]byte, rn)
		if _, err := io.ReadFull(c, msg); err != nil {
			c.Close()
			continue
		}
		c.Close()
		return msg
	}
	return nil
}
