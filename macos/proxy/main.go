package main

import (
	"bufio"
	"context"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

var (
	reActiveDefaultNet = regexp.MustCompile(`Active default network:\s*(\d+)`)
	reNetworkID        = regexp.MustCompile(`NetworkAgentInfo\{network\{(\d+)\}`)
	reDnsAddresses     = regexp.MustCompile(`DnsAddresses:\s*\[([^\]]*)\]`)
	reTransports       = regexp.MustCompile(`Transports:\s*([^\s\]]+)`)
)

// Phone network transport types reported to the macOS host over stdout.
const (
	NetworkTypeUnknown  = "unknown"
	NetworkTypeWiFi     = "wifi"
	NetworkTypeCellular = "cellular"
	NetworkTypeEthernet = "ethernet"
)

var fallbackDNSServers = []string{
	"223.5.5.5:53",
	"119.29.29.29:53",
	"8.8.8.8:53",
	"1.1.1.1:53",
}

// ConnectivityInfo holds parsed network routing, transport, and DNS details from `dumpsys connectivity`.
type ConnectivityInfo struct {
	ActiveDefaultNetID uint32
	NetworkType        string
	VpnDNS             []string
	DefaultDNS         []string
}

func parseNetworkType(line string) string {
	m := reTransports.FindStringSubmatch(line)
	if len(m) != 2 {
		return ""
	}
	for _, part := range strings.Split(m[1], "|") {
		switch strings.ToUpper(strings.TrimSpace(part)) {
		case "WIFI":
			return NetworkTypeWiFi
		case "CELLULAR":
			return NetworkTypeCellular
		case "ETHERNET":
			return NetworkTypeEthernet
		}
	}
	return ""
}

func parseConnectivityDump(dump string) ConnectivityInfo {
	var info ConnectivityInfo
	if m := reActiveDefaultNet.FindStringSubmatch(dump); len(m) == 2 {
		if id, err := strconv.ParseUint(m[1], 10, 32); err == nil {
			info.ActiveDefaultNetID = uint32(id)
		}
	}

	var fallbackPhysicalDNS []string
	var defaultNetType string
	var vpnUnderlyingType string
	var fallbackPhysicalType string

	for _, line := range strings.Split(dump, "\n") {
		if !strings.Contains(line, "NetworkAgentInfo{network{") {
			continue
		}
		mID := reNetworkID.FindStringSubmatch(line)
		if len(mID) != 2 {
			continue
		}
		netID64, err := strconv.ParseUint(mID[1], 10, 32)
		if err != nil {
			continue
		}
		netID := uint32(netID64)
		isVPN := strings.Contains(line, "IS_VPN") || strings.Contains(line, "Transports: VPN") || strings.Contains(line, "|VPN ")
		isDefaultNet := info.ActiveDefaultNetID != 0 && netID == info.ActiveDefaultNetID
		isPhysicalInternet := !isVPN && strings.Contains(line, "Capabilities:") && strings.Contains(line, "INTERNET") && strings.Contains(line, "NOT_VPN")

		if nt := parseNetworkType(line); nt != "" {
			if isVPN {
				if vpnUnderlyingType == "" {
					vpnUnderlyingType = nt
				}
			} else if isDefaultNet {
				defaultNetType = nt
			} else if isPhysicalInternet && fallbackPhysicalType == "" {
				fallbackPhysicalType = nt
			}
		}

		dnsList := parseDnsAddresses(line)
		if len(dnsList) == 0 {
			continue
		}

		if isVPN {
			info.VpnDNS = appendUnique(info.VpnDNS, dnsList...)
			continue
		}
		if isDefaultNet {
			info.DefaultDNS = appendUnique(info.DefaultDNS, dnsList...)
		} else if isPhysicalInternet {
			fallbackPhysicalDNS = appendUnique(fallbackPhysicalDNS, dnsList...)
		}
	}

	if len(info.DefaultDNS) == 0 && len(fallbackPhysicalDNS) > 0 {
		info.DefaultDNS = fallbackPhysicalDNS
	}
	switch {
	case defaultNetType != "":
		info.NetworkType = defaultNetType
	case fallbackPhysicalType != "":
		info.NetworkType = fallbackPhysicalType
	case vpnUnderlyingType != "":
		info.NetworkType = vpnUnderlyingType
	default:
		info.NetworkType = NetworkTypeUnknown
	}
	return info
}

func parseDnsAddresses(line string) []string {
	m := reDnsAddresses.FindStringSubmatch(line)
	if len(m) != 2 {
		return nil
	}
	var out []string
	for _, raw := range strings.Split(m[1], ",") {
		s := strings.TrimSpace(raw)
		s = strings.TrimPrefix(s, "/")
		if s == "" {
			continue
		}
		ip := net.ParseIP(s)
		if ip == nil {
			continue
		}
		out = appendUnique(out, net.JoinHostPort(ip.String(), "53"))
	}
	return out
}

func appendUnique(dst []string, items ...string) []string {
	seen := make(map[string]struct{}, len(dst))
	for _, v := range dst {
		seen[v] = struct{}{}
	}
	for _, item := range items {
		if _, ok := seen[item]; !ok {
			seen[item] = struct{}{}
			dst = append(dst, item)
		}
	}
	return dst
}

// NetworkState tracks Android's active network ID and DNS servers.
type NetworkState struct {
	bypassVPN bool

	mu              sync.RWMutex
	info            ConnectivityInfo
	lastRefresh     time.Time
	lastReportedNet string
	fwmarkSize      atomic.Int32 // 0 = auto, 16 = Android 12+, 12 = legacy
	onNetworkChange func(networkType string)
}

func newNetworkState(bypassVPN bool, onNetworkChange func(networkType string)) *NetworkState {
	ns := &NetworkState{
		bypassVPN:       bypassVPN,
		onNetworkChange: onNetworkChange,
	}
	ns.refresh(true)
	return ns
}

func (ns *NetworkState) networkType() string {
	ns.mu.RLock()
	nt := ns.info.NetworkType
	ns.mu.RUnlock()
	if nt == "" {
		return NetworkTypeUnknown
	}
	return nt
}

func (ns *NetworkState) refresh(force bool) {
	if runtime.GOOS != "linux" {
		return
	}
	ns.mu.RLock()
	tooSoon := !force && time.Since(ns.lastRefresh) < 2*time.Second
	ns.mu.RUnlock()
	if tooSoon {
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "dumpsys", "connectivity").Output()
	if err != nil {
		return
	}
	parsed := parseConnectivityDump(string(out))

	ns.mu.Lock()
	ns.info = parsed
	ns.lastRefresh = time.Now()
	changed := ns.lastReportedNet != parsed.NetworkType
	if changed {
		ns.lastReportedNet = parsed.NetworkType
	}
	cb := ns.onNetworkChange
	ns.mu.Unlock()

	if changed && cb != nil {
		cb(parsed.NetworkType)
	}
}

func (ns *NetworkState) startPeriodicRefresh(ctx context.Context) {
	if runtime.GOOS != "linux" {
		return
	}
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				ns.refresh(true)
			}
		}
	}()
}

func (ns *NetworkState) activeDNSServers() []string {
	ns.mu.RLock()
	info := ns.info
	ns.mu.RUnlock()

	var servers []string
	if !ns.bypassVPN && len(info.VpnDNS) > 0 {
		servers = appendUnique(servers, info.VpnDNS...)
	}
	if len(info.DefaultDNS) > 0 {
		servers = appendUnique(servers, info.DefaultDNS...)
	}
	servers = appendUnique(servers, fallbackDNSServers...)
	return servers
}

func (ns *NetworkState) bypassNetID() uint32 {
	if !ns.bypassVPN {
		return 0
	}
	ns.mu.RLock()
	id := ns.info.ActiveDefaultNetID
	ns.mu.RUnlock()
	return id
}

func (ns *NetworkState) selectNetworkForFD(fd uintptr, netID uint32) error {
	if netID == 0 || runtime.GOOS != "linux" {
		return nil
	}
	preferred := ns.fwmarkSize.Load()
	if preferred == 12 {
		return sendFwmarkSelectNetwork(fd, netID, 12)
	}
	err := sendFwmarkSelectNetwork(fd, netID, 16)
	if err == nil {
		ns.fwmarkSize.Store(16)
		return nil
	}
	var fwErr fwmarkErrnoError
	if errors.As(err, &fwErr) && fwErr.code == -74 { // -EBADMSG -> legacy 12-byte struct
		if err12 := sendFwmarkSelectNetwork(fd, netID, 12); err12 == nil {
			ns.fwmarkSize.Store(12)
			return nil
		}
	}
	return err
}

type fwmarkErrnoError struct {
	code int32
}

func (e fwmarkErrnoError) Error() string {
	return fmt.Sprintf("fwmarkd error code: %d", e.code)
}

func sendFwmarkSelectNetwork(fd uintptr, netID uint32, size int) error {
	c, err := net.DialUnix("unix", nil, &net.UnixAddr{Name: "/dev/socket/fwmarkd", Net: "unix"})
	if err != nil {
		return fmt.Errorf("dial fwmarkd: %w", err)
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(2 * time.Second))

	cmd := make([]byte, size)
	binary.LittleEndian.PutUint32(cmd[0:4], 2) // SELECT_NETWORK
	binary.LittleEndian.PutUint32(cmd[4:8], netID)
	binary.LittleEndian.PutUint32(cmd[8:12], 0)
	if size >= 16 {
		binary.LittleEndian.PutUint32(cmd[12:16], 0)
	}

	oob := syscall.UnixRights(int(fd))
	if _, _, err := c.WriteMsgUnix(cmd, oob, nil); err != nil {
		return fmt.Errorf("write fwmarkd: %w", err)
	}
	var resp [4]byte
	if _, err := io.ReadFull(c, resp[:]); err != nil {
		return fmt.Errorf("read fwmarkd: %w", err)
	}
	code := int32(binary.LittleEndian.Uint32(resp[:]))
	if code != 0 {
		return fwmarkErrnoError{code: code}
	}
	return nil
}

func (ns *NetworkState) controlFunc(netID uint32) func(network, address string, c syscall.RawConn) error {
	if netID == 0 || runtime.GOOS != "linux" {
		return nil
	}
	return func(network, address string, c syscall.RawConn) error {
		var ctrlErr error
		if err := c.Control(func(fd uintptr) {
			ctrlErr = ns.selectNetworkForFD(fd, netID)
		}); err != nil {
			return err
		}
		return ctrlErr
	}
}

func (ns *NetworkState) dialTarget(ctx context.Context, addr string) (net.Conn, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return nil, err
	}
	netID := ns.bypassNetID()
	ctrl := ns.controlFunc(netID)

	// If host is already an IP literal, dial directly without DNS.
	if net.ParseIP(host) != nil {
		d := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second, Control: ctrl}
		return d.DialContext(ctx, "tcp", net.JoinHostPort(host, port))
	}

	// On non-Linux (e.g. macOS unit tests), use the OS resolver directly.
	if runtime.GOOS != "linux" {
		d := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}
		return d.DialContext(ctx, "tcp", net.JoinHostPort(host, port))
	}

	ips, err := ns.lookupHost(ctx, host, netID)
	if err != nil {
		// Refresh connectivity info once and retry on DNS failure (e.g. VPN toggled or network switched).
		ns.refresh(false)
		netID = ns.bypassNetID()
		ctrl = ns.controlFunc(netID)
		ips, err = ns.lookupHost(ctx, host, netID)
		if err != nil {
			return nil, err
		}
	}

	d := &net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second, Control: ctrl}
	var lastErr error
	for _, ip := range ips {
		conn, dialErr := d.DialContext(ctx, "tcp", net.JoinHostPort(ip, port))
		if dialErr == nil {
			return conn, nil
		}
		lastErr = dialErr
	}
	if lastErr == nil {
		lastErr = errors.New("no resolved addresses")
	}
	return nil, lastErr
}

func (ns *NetworkState) lookupHost(ctx context.Context, host string, netID uint32) ([]string, error) {
	servers := ns.activeDNSServers()
	ctrl := ns.controlFunc(netID)

	var lastErr error
	for _, server := range servers {
		r := &net.Resolver{
			PreferGo: true,
			Dial: func(dialCtx context.Context, network, _ string) (net.Conn, error) {
				d := &net.Dialer{Timeout: 2500 * time.Millisecond, Control: ctrl}
				return d.DialContext(dialCtx, network, server)
			},
		}
		qCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
		addrs, err := r.LookupHost(qCtx, host)
		cancel()
		if err == nil && len(addrs) > 0 {
			return addrs, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("dns lookup failed for %s", host)
	}
	return nil, lastErr
}

// ProxyServer handles mixed HTTP/HTTPS and SOCKS5 connections on one listener.
type ProxyServer struct {
	netState *NetworkState
}

func (p *ProxyServer) serve(ln net.Listener) error {
	for {
		conn, err := ln.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		go p.handleConn(conn)
	}
}

func (p *ProxyServer) handleConn(client net.Conn) {
	defer client.Close()
	br := bufio.NewReaderSize(client, 32*1024)
	_ = client.SetReadDeadline(time.Now().Add(15 * time.Second))
	first, err := br.Peek(1)
	if err != nil {
		return
	}
	_ = client.SetReadDeadline(time.Time{})

	if first[0] == 0x05 {
		p.handleSocks5(client, br)
	} else {
		p.handleHTTP(client, br)
	}
}

func (p *ProxyServer) handleSocks5(client net.Conn, br *bufio.Reader) {
	// Greeting: VER(1) NMETHODS(1) METHODS(N)
	hdr := make([]byte, 2)
	if _, err := io.ReadFull(br, hdr); err != nil || hdr[0] != 0x05 {
		return
	}
	nMethods := int(hdr[1])
	methods := make([]byte, nMethods)
	if _, err := io.ReadFull(br, methods); err != nil {
		return
	}
	// Reply: NO AUTHENTICATION REQUIRED (0x00)
	if _, err := client.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	// Request: VER(1) CMD(1) RSV(1) ATYP(1)
	req := make([]byte, 4)
	if _, err := io.ReadFull(br, req); err != nil || req[0] != 0x05 {
		return
	}
	if req[1] != 0x01 { // Only CONNECT
		_, _ = client.Write([]byte{0x05, 0x07, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	var host string
	switch req[3] {
	case 0x01: // IPv4
		ipBuf := make([]byte, 4)
		if _, err := io.ReadFull(br, ipBuf); err != nil {
			return
		}
		host = net.IP(ipBuf).String()
	case 0x03: // Domain
		lenBuf := make([]byte, 1)
		if _, err := io.ReadFull(br, lenBuf); err != nil {
			return
		}
		domBuf := make([]byte, int(lenBuf[0]))
		if _, err := io.ReadFull(br, domBuf); err != nil {
			return
		}
		host = string(domBuf)
	case 0x04: // IPv6
		ipBuf := make([]byte, 16)
		if _, err := io.ReadFull(br, ipBuf); err != nil {
			return
		}
		host = net.IP(ipBuf).String()
	default:
		_, _ = client.Write([]byte{0x05, 0x08, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}

	portBuf := make([]byte, 2)
	if _, err := io.ReadFull(br, portBuf); err != nil {
		return
	}
	port := strconv.Itoa(int(binary.BigEndian.Uint16(portBuf)))
	targetAddr := net.JoinHostPort(host, port)

	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	upstream, err := p.netState.dialTarget(ctx, targetAddr)
	cancel()
	if err != nil {
		_, _ = client.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upstream.Close()

	if _, err := client.Write([]byte{0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0}); err != nil {
		return
	}
	pipeBidirectional(client, br, upstream)
}

func (p *ProxyServer) handleHTTP(client net.Conn, br *bufio.Reader) {
	req, err := http.ReadRequest(br)
	if err != nil {
		return
	}

	if req.Method == http.MethodConnect {
		targetAddr := ensurePort(req.Host, "443")
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		upstream, err := p.netState.dialTarget(ctx, targetAddr)
		cancel()
		if err != nil {
			_, _ = io.WriteString(client, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
			return
		}
		defer upstream.Close()

		if _, err := io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}
		pipeBidirectional(client, br, upstream)
		return
	}

	// Plain HTTP proxy request
	targetHost := req.URL.Host
	if targetHost == "" {
		targetHost = req.Host
	}
	if targetHost == "" {
		_, _ = io.WriteString(client, "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
		return
	}
	targetAddr := ensurePort(targetHost, "80")

	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	upstream, err := p.netState.dialTarget(ctx, targetAddr)
	cancel()
	if err != nil {
		_, _ = io.WriteString(client, "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
		return
	}
	defer upstream.Close()

	req.Header.Del("Proxy-Connection")
	req.Header.Del("Proxy-Authorization")
	req.Header.Set("Connection", "close")
	if req.Host == "" {
		req.Host = targetHost
	}
	// Write origin-form request to upstream server
	req.URL.Scheme = ""
	req.URL.Host = ""
	if err := req.Write(upstream); err != nil {
		return
	}
	_, _ = io.Copy(client, upstream)
}

func ensurePort(hostPort, defaultPort string) string {
	if _, _, err := net.SplitHostPort(hostPort); err == nil {
		return hostPort
	}
	return net.JoinHostPort(strings.Trim(hostPort, "[]"), defaultPort)
}

func pipeBidirectional(client net.Conn, clientReader *bufio.Reader, upstream net.Conn) {
	var wg sync.WaitGroup
	wg.Add(2)

	go func() {
		defer wg.Done()
		_, _ = io.Copy(upstream, clientReader)
		if cw, ok := upstream.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
		}
	}()

	go func() {
		defer wg.Done()
		_, _ = io.Copy(client, upstream)
		if cw, ok := client.(interface{ CloseWrite() error }); ok {
			_ = cw.CloseWrite()
		}
	}()

	wg.Wait()
}

func main() {
	socketName := flag.String("socket", "dexbar-proxy", "Linux abstract Unix socket name (without leading @)")
	tcpListen := flag.String("tcp", "", "Optional TCP listen address (e.g. 127.0.0.1:10808) instead of abstract socket")
	bypassVPN := flag.Bool("bypass-vpn", false, "Bypass Android VPN (tun0) using fwmarkd SELECT_NETWORK")
	flag.Parse()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	var stdoutMu sync.Mutex
	reportNetworkType := func(nt string) {
		if nt == "" {
			nt = NetworkTypeUnknown
		}
		stdoutMu.Lock()
		fmt.Printf("DEXBAR_NET:%s\n", nt)
		stdoutMu.Unlock()
	}

	netState := newNetworkState(*bypassVPN, reportNetworkType)
	netState.startPeriodicRefresh(ctx)

	var (
		ln  net.Listener
		err error
	)
	if *tcpListen != "" {
		ln, err = net.Listen("tcp", *tcpListen)
	} else {
		ln, err = net.Listen("unix", "@"+*socketName)
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "listen failed: %v\n", err)
		os.Exit(1)
	}
	defer ln.Close()

	go func() {
		<-ctx.Done()
		_ = ln.Close()
	}()

	stdoutMu.Lock()
	fmt.Println("DEXBAR_PROXY_READY")
	fmt.Printf("DEXBAR_NET:%s\n", netState.networkType())
	stdoutMu.Unlock()
	server := &ProxyServer{netState: netState}
	if err := server.serve(ln); err != nil {
		fmt.Fprintf(os.Stderr, "serve error: %v\n", err)
		os.Exit(1)
	}
}
