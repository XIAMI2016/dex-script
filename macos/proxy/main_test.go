package main

import (
	"bufio"
	"encoding/binary"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

func TestParseConnectivityDumpWithVPNAndCellular(t *testing.T) {
	sample := `
Active default network: 113
  NetworkAgentInfo{network{102} ni{MOBILE[LTE] CONNECTED extra: ims} lp{{InterfaceName: rmnet_data9 DnsAddresses: [ /2408:8000:aaaa:: ]}} nc{[ Transports: CELLULAR Capabilities: IMS&NOT_VPN ]}}
  NetworkAgentInfo{network{106} ni{VPN CONNECTED extra: VPN:com.github.metacubex.clash.meta} lp{{InterfaceName: tun0 DnsAddresses: [ /172.19.0.2 ]}} nc{[ Transports: CELLULAR|VPN Capabilities: INTERNET&VALIDATED IS_VPN ]}}
  NetworkAgentInfo{network{113} ni{MOBILE[NR] CONNECTED extra: 3gnet} lp{{InterfaceName: rmnet_data7 DnsAddresses: [ /58.240.57.33,/221.6.4.66,/2408:8000:aaaa:: ]}} nc{[ Transports: CELLULAR Capabilities: INTERNET&NOT_VPN ]}}
`
	info := parseConnectivityDump(sample)
	if info.ActiveDefaultNetID != 113 {
		t.Fatalf("expected ActiveDefaultNetID=113, got %d", info.ActiveDefaultNetID)
	}
	if info.NetworkType != NetworkTypeCellular {
		t.Fatalf("expected NetworkType=%q, got %q", NetworkTypeCellular, info.NetworkType)
	}
	if len(info.VpnDNS) != 1 || info.VpnDNS[0] != "172.19.0.2:53" {
		t.Fatalf("unexpected VpnDNS: %v", info.VpnDNS)
	}
	if len(info.DefaultDNS) != 3 || info.DefaultDNS[0] != "58.240.57.33:53" || info.DefaultDNS[1] != "221.6.4.66:53" {
		t.Fatalf("unexpected DefaultDNS: %v", info.DefaultDNS)
	}

	// Verify VPN vs Bypass DNS selection order
	nsUseVPN := &NetworkState{bypassVPN: false, info: info}
	dnsVPN := nsUseVPN.activeDNSServers()
	if dnsVPN[0] != "172.19.0.2:53" {
		t.Fatalf("expected VPN DNS first when useVPN=true, got %v", dnsVPN)
	}

	nsBypass := &NetworkState{bypassVPN: true, info: info}
	dnsBypass := nsBypass.activeDNSServers()
	if dnsBypass[0] != "58.240.57.33:53" {
		t.Fatalf("expected physical default DNS first when bypassVPN=true, got %v", dnsBypass)
	}
	for _, s := range dnsBypass {
		if s == "172.19.0.2:53" {
			t.Fatalf("VPN DNS must not appear when bypassVPN=true: %v", dnsBypass)
		}
	}
}

func TestParseConnectivityDumpNetworkTypes(t *testing.T) {
	cases := []struct {
		name string
		dump string
		want string
	}{
		{
			name: "wifi default",
			dump: `
Active default network: 120
  NetworkAgentInfo{network{120} ni{WIFI CONNECTED} lp{{InterfaceName: wlan0 DnsAddresses: [ /192.168.1.1 ]}} nc{[ Transports: WIFI Capabilities: INTERNET&NOT_VPN&VALIDATED ]}}
`,
			want: NetworkTypeWiFi,
		},
		{
			name: "wifi default with cellular ims",
			dump: `
Active default network: 120
  NetworkAgentInfo{network{102} ni{MOBILE[LTE] CONNECTED extra: ims} lp{{InterfaceName: rmnet_data9 DnsAddresses: [ /2408:8000:aaaa:: ]}} nc{[ Transports: CELLULAR Capabilities: IMS&NOT_VPN ]}}
  NetworkAgentInfo{network{120} ni{WIFI CONNECTED} lp{{InterfaceName: wlan0 DnsAddresses: [ /192.168.1.1 ]}} nc{[ Transports: WIFI Capabilities: INTERNET&NOT_VPN&VALIDATED ]}}
`,
			want: NetworkTypeWiFi,
		},
		{
			name: "vpn underlying wifi without default match",
			dump: `
Active default network: 106
  NetworkAgentInfo{network{106} ni{VPN CONNECTED} lp{{InterfaceName: tun0 DnsAddresses: [ /172.19.0.2 ]}} nc{[ Transports: WIFI|VPN Capabilities: INTERNET&VALIDATED IS_VPN ]}}
`,
			want: NetworkTypeWiFi,
		},
		{
			name: "ethernet default without dns",
			dump: `
Active default network: 130
  NetworkAgentInfo{network{130} ni{Ethernet CONNECTED} nc{[ Transports: ETHERNET Capabilities: INTERNET&NOT_VPN&VALIDATED ]}}
`,
			want: NetworkTypeEthernet,
		},
		{
			name: "empty dump",
			dump: "",
			want: NetworkTypeUnknown,
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := parseConnectivityDump(tc.dump).NetworkType
			if got != tc.want {
				t.Fatalf("%s: expected %q, got %q", tc.name, tc.want, got)
			}
		})
	}
}

func TestMixedProxyHTTPAndSocks5(t *testing.T) {
	// Target test HTTP server
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "hello-from-backend")
	}))
	defer backend.Close()

	// Start mixed proxy on local TCP port
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer ln.Close()

	srv := &ProxyServer{netState: &NetworkState{}}
	go func() { _ = srv.serve(ln) }()

	// 1. Test plain HTTP proxy
	proxyURL, _ := url.Parse("http://" + ln.Addr().String())
	httpClient := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)}}
	resp, err := httpClient.Get(backend.URL)
	if err != nil {
		t.Fatalf("http proxy get failed: %v", err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "hello-from-backend" {
		t.Fatalf("unexpected http proxy body: %q", string(body))
	}

	// 2. Test HTTP CONNECT tunnel
	backendURL, _ := url.Parse(backend.URL)
	conn, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatalf("dial proxy: %v", err)
	}
	defer conn.Close()
	_, _ = io.WriteString(conn, "CONNECT "+backendURL.Host+" HTTP/1.1\r\nHost: "+backendURL.Host+"\r\n\r\n")
	br := bufio.NewReader(conn)
	statusLine, err := br.ReadString('\n')
	if err != nil || statusLine[:12] != "HTTP/1.1 200" {
		t.Fatalf("unexpected CONNECT response: %q (err=%v)", statusLine, err)
	}
	_, _ = br.ReadString('\n') // blank line
	_, _ = io.WriteString(conn, "GET / HTTP/1.1\r\nHost: "+backendURL.Host+"\r\nConnection: close\r\n\r\n")
	tunResp, err := http.ReadResponse(br, nil)
	if err != nil {
		t.Fatalf("read tunneled response: %v", err)
	}
	tunBody, _ := io.ReadAll(tunResp.Body)
	tunResp.Body.Close()
	if string(tunBody) != "hello-from-backend" {
		t.Fatalf("unexpected CONNECT body: %q", string(tunBody))
	}

	// 3. Test SOCKS5 CONNECT (IPv4)
	sConn, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatalf("dial socks5: %v", err)
	}
	defer sConn.Close()
	_, _ = sConn.Write([]byte{0x05, 0x01, 0x00})
	greet := make([]byte, 2)
	if _, err := io.ReadFull(sConn, greet); err != nil || greet[0] != 0x05 || greet[1] != 0x00 {
		t.Fatalf("socks5 greeting failed: %v %v", greet, err)
	}
	hostStr, portStr, _ := net.SplitHostPort(backendURL.Host)
	ip4 := net.ParseIP(hostStr).To4()
	var portNum uint16
	for _, ch := range portStr {
		portNum = portNum*10 + uint16(ch-'0')
	}
	reqBuf := []byte{0x05, 0x01, 0x00, 0x01, ip4[0], ip4[1], ip4[2], ip4[3], 0, 0}
	binary.BigEndian.PutUint16(reqBuf[8:10], portNum)
	_, _ = sConn.Write(reqBuf)
	rep := make([]byte, 10)
	if _, err := io.ReadFull(sConn, rep); err != nil || rep[1] != 0x00 {
		t.Fatalf("socks5 connect failed: %v %v", rep, err)
	}
	_, _ = io.WriteString(sConn, "GET / HTTP/1.1\r\nHost: "+backendURL.Host+"\r\nConnection: close\r\n\r\n")
	sbr := bufio.NewReader(sConn)
	sResp, err := http.ReadResponse(sbr, nil)
	if err != nil {
		t.Fatalf("read socks5 response: %v", err)
	}
	sBody, _ := io.ReadAll(sResp.Body)
	sResp.Body.Close()
	if string(sBody) != "hello-from-backend" {
		t.Fatalf("unexpected socks5 body: %q", string(sBody))
	}
}
