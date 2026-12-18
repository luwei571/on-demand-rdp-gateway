// rdp-agent is a single-file Windows service that replaces the home Linux
// bridge for the on-demand RDP gateway.
//
// It dials outbound to the VPS over SSH, asks the VPS to listen on
// 127.0.0.1:23389 (OpenSSH reverse forwarding), and forwards each incoming
// connection to the local Windows RDP port (127.0.0.1:3389).
//
// The VPS side is unchanged: the existing rdp-switch.py + Nginx stream switch
// still controls the public port and forwards to 127.0.0.1:23389.
//
// Build for Windows 7 SP1 x64 with Go 1.20.x (newer Go releases dropped
// Windows 7 support):
//
//	GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o rdp-agent.exe .
package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
	"golang.org/x/sys/windows/svc"
)

const (
	serviceName  = "RdpAgent"
	agentVersion = "0.1.0"
)

// Config is loaded from a JSON file. Missing fields keep defaults.
type Config struct {
	VPSHost             string `json:"vps_host"`
	VPSPort             int    `json:"vps_port"`
	VPSUser             string `json:"vps_user"`
	PrivateKeyPath      string `json:"private_key_path"`
	KnownHostsPath      string `json:"known_hosts_path"`
	RemoteBindHost      string `json:"remote_bind_host"`
	RemoteBindPort      int    `json:"remote_bind_port"`
	TargetHost          string `json:"target_host"`
	TargetPort          int    `json:"target_port"`
	ReconnectMinSeconds int    `json:"reconnect_min_seconds"`
	ReconnectMaxSeconds int    `json:"reconnect_max_seconds"`
	KeepaliveSeconds    int    `json:"keepalive_seconds"`
	MaxConnections      int    `json:"max_connections"`
	LogPath             string `json:"log_path"`
}

func defaultConfigPath() string {
	pd := os.Getenv("ProgramData")
	if pd == "" {
		pd = `C:\ProgramData`
	}
	return filepath.Join(pd, "RdpAgent", "agent.json")
}

func defaultConfig() Config {
	return Config{
		VPSPort:             22,
		VPSUser:             "rdptunnel",
		RemoteBindHost:      "127.0.0.1",
		RemoteBindPort:      23389,
		TargetHost:          "127.0.0.1",
		TargetPort:          3389,
		ReconnectMinSeconds: 3,
		ReconnectMaxSeconds: 60,
		KeepaliveSeconds:    30,
		MaxConnections:      16,
	}
}

func loadConfig(path string) (Config, error) {
	cfg := defaultConfig()
	absPath, err := filepath.Abs(path)
	if err != nil {
		return cfg, err
	}
	data, err := os.ReadFile(absPath)
	if err != nil {
		return cfg, fmt.Errorf("read config: %w", err)
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return cfg, fmt.Errorf("parse config: %w", err)
	}
	configDir := filepath.Dir(absPath)
	resolve := func(p string) string {
		if p == "" || filepath.IsAbs(p) {
			return p
		}
		return filepath.Join(configDir, p)
	}
	cfg.PrivateKeyPath = resolve(cfg.PrivateKeyPath)
	cfg.KnownHostsPath = resolve(cfg.KnownHostsPath)
	if cfg.LogPath == "" {
		cfg.LogPath = filepath.Join(configDir, "agent.log")
	} else {
		cfg.LogPath = resolve(cfg.LogPath)
	}

	if cfg.VPSHost == "" {
		return cfg, errors.New("vps_host is required")
	}
	if cfg.VPSPort < 1 || cfg.VPSPort > 65535 {
		return cfg, errors.New("vps_port must be 1-65535")
	}
	if cfg.VPSUser == "" {
		return cfg, errors.New("vps_user is required")
	}
	if cfg.PrivateKeyPath == "" {
		return cfg, errors.New("private_key_path is required")
	}
	if cfg.KnownHostsPath == "" {
		return cfg, errors.New("known_hosts_path is required")
	}
	if cfg.RemoteBindHost == "" {
		cfg.RemoteBindHost = "127.0.0.1"
	}
	if cfg.RemoteBindPort < 1 || cfg.RemoteBindPort > 65535 {
		return cfg, errors.New("remote_bind_port must be 1-65535")
	}
	if cfg.TargetHost == "" {
		cfg.TargetHost = "127.0.0.1"
	}
	if cfg.TargetPort < 1 || cfg.TargetPort > 65535 {
		return cfg, errors.New("target_port must be 1-65535")
	}
	if cfg.ReconnectMinSeconds < 1 {
		cfg.ReconnectMinSeconds = 3
	}
	if cfg.ReconnectMaxSeconds < cfg.ReconnectMinSeconds {
		cfg.ReconnectMaxSeconds = cfg.ReconnectMinSeconds
	}
	if cfg.KeepaliveSeconds < 0 {
		cfg.KeepaliveSeconds = 0
	}
	if cfg.MaxConnections < 1 {
		cfg.MaxConnections = 16
	}
	return cfg, nil
}

func newLogger(cfg Config, console bool) (*log.Logger, io.Closer) {
	var w io.Writer = os.Stderr
	if cfg.LogPath != "" {
		if err := os.MkdirAll(filepath.Dir(cfg.LogPath), 0755); err == nil {
			if f, err := os.OpenFile(cfg.LogPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0644); err == nil {
				if console {
					w = io.MultiWriter(f, os.Stdout)
				} else {
					w = f
				}
				return log.New(w, "", log.LstdFlags), f
			}
		}
	}
	if console {
		w = os.Stdout
	}
	return log.New(w, "", log.LstdFlags), nil
}

func dialSSH(ctx context.Context, cfg Config) (*ssh.Client, error) {
	keyData, err := os.ReadFile(cfg.PrivateKeyPath)
	if err != nil {
		return nil, fmt.Errorf("read private key: %w", err)
	}
	signer, err := ssh.ParsePrivateKey(keyData)
	if err != nil {
		return nil, fmt.Errorf("parse private key: %w", err)
	}
	hostKeyCallback, err := knownhosts.New(cfg.KnownHostsPath)
	if err != nil {
		return nil, fmt.Errorf("load known_hosts: %w", err)
	}
	clientConfig := &ssh.ClientConfig{
		User:            cfg.VPSUser,
		Auth:            []ssh.AuthMethod{ssh.PublicKeys(signer)},
		HostKeyCallback: hostKeyCallback,
		Timeout:         15 * time.Second,
	}
	addr := net.JoinHostPort(cfg.VPSHost, strconv.Itoa(cfg.VPSPort))
	dialer := &net.Dialer{Timeout: 15 * time.Second, KeepAlive: 30 * time.Second}
	conn, err := dialer.DialContext(ctx, "tcp", addr)
	if err != nil {
		return nil, err
	}
	_ = conn.SetDeadline(time.Now().Add(15 * time.Second))
	sshConn, chans, reqs, err := ssh.NewClientConn(conn, addr, clientConfig)
	if err != nil {
		_ = conn.Close()
		return nil, fmt.Errorf("ssh handshake: %w", err)
	}
	_ = conn.SetDeadline(time.Time{})
	return ssh.NewClient(sshConn, chans, reqs), nil
}

func keepaliveLoop(client *ssh.Client, interval int, done <-chan struct{}, logger *log.Logger, stop func()) {
	ticker := time.NewTicker(time.Duration(interval) * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-done:
			return
		case <-ticker.C:
			result := make(chan error, 1)
			go func() {
				_, _, err := client.SendRequest("keepalive@openssh.com", true, nil)
				result <- err
			}()
			select {
			case <-done:
				return
			case err := <-result:
				if err != nil {
					logger.Printf("keepalive failed: %v", err)
					stop()
					return
				}
			case <-time.After(10 * time.Second):
				logger.Printf("keepalive timed out")
				stop()
				return
			}
		}
	}
}

func forwardConn(clientConn net.Conn, cfg Config, logger *log.Logger) {
	defer clientConn.Close()
	targetAddr := net.JoinHostPort(cfg.TargetHost, strconv.Itoa(cfg.TargetPort))
	target, err := net.DialTimeout("tcp", targetAddr, 10*time.Second)
	if err != nil {
		logger.Printf("dial target %s failed: %v", targetAddr, err)
		return
	}
	defer target.Close()
	if tcp, ok := target.(*net.TCPConn); ok {
		_ = tcp.SetKeepAlive(true)
		_ = tcp.SetKeepAlivePeriod(30 * time.Second)
	}
	logger.Printf("forwarding connection to %s", targetAddr)
	copyDone := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(target, clientConn)
		copyDone <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(clientConn, target)
		copyDone <- struct{}{}
	}()
	<-copyDone
	_ = clientConn.Close()
	_ = target.Close()
	<-copyDone
}

func serveOnce(ctx context.Context, cfg Config, logger *log.Logger) error {
	client, err := dialSSH(ctx, cfg)
	if err != nil {
		return err
	}
	listenAddr := net.JoinHostPort(cfg.RemoteBindHost, strconv.Itoa(cfg.RemoteBindPort))
	listener, err := client.Listen("tcp", listenAddr)
	if err != nil {
		_ = client.Close()
		return fmt.Errorf("remote listen %s: %w", listenAddr, err)
	}
	targetAddr := net.JoinHostPort(cfg.TargetHost, strconv.Itoa(cfg.TargetPort))
	logger.Printf("connected to %s@%s:%d; remote tunnel %s -> %s", cfg.VPSUser, cfg.VPSHost, cfg.VPSPort, listenAddr, targetAddr)

	done := make(chan struct{})
	var stopOnce sync.Once
	stop := func() {
		stopOnce.Do(func() {
			close(done)
			_ = listener.Close()
			_ = client.Close()
		})
	}
	defer stop()

	go func() {
		select {
		case <-ctx.Done():
			stop()
		case <-done:
		}
	}()

	if cfg.KeepaliveSeconds > 0 {
		go keepaliveLoop(client, cfg.KeepaliveSeconds, done, logger, stop)
	}

	sem := make(chan struct{}, cfg.MaxConnections)
	for {
		conn, err := listener.Accept()
		if err != nil {
			stop()
			if ctx.Err() != nil {
				return ctx.Err()
			}
			return fmt.Errorf("tunnel accept: %w", err)
		}
		select {
		case sem <- struct{}{}:
			go func(c net.Conn) {
				defer func() { <-sem }()
				forwardConn(c, cfg, logger)
			}(conn)
		default:
			logger.Printf("rejecting connection: max_connections (%d) reached", cfg.MaxConnections)
			_ = conn.Close()
		}
	}
}

func runAgent(ctx context.Context, cfg Config, logger *log.Logger) {
	minWait := time.Duration(cfg.ReconnectMinSeconds) * time.Second
	maxWait := time.Duration(cfg.ReconnectMaxSeconds) * time.Second
	wait := minWait
	for {
		if ctx.Err() != nil {
			return
		}
		started := time.Now()
		err := serveOnce(ctx, cfg, logger)
		if ctx.Err() != nil {
			return
		}
		if err != nil {
			logger.Printf("tunnel ended: %v", err)
		}
		if time.Since(started) > 30*time.Second {
			wait = minWait
		}
		logger.Printf("reconnecting in %s", wait)
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
		wait *= 2
		if wait > maxWait {
			wait = maxWait
		}
	}
}

type agentService struct {
	configPath string
}

func (s *agentService) Execute(args []string, r <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	const accepted = svc.AcceptStop | svc.AcceptShutdown
	status <- svc.Status{State: svc.StartPending}

	cfg, err := loadConfig(s.configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "rdp-agent config error: %v\n", err)
		status <- svc.Status{State: svc.Stopped}
		return false, 1
	}
	logger, closer := newLogger(cfg, false)
	if closer != nil {
		defer closer.Close()
	}
	logger.Printf("rdp-agent %s starting as service (config: %s)", agentVersion, s.configPath)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	runDone := make(chan struct{})
	go func() {
		defer close(runDone)
		runAgent(ctx, cfg, logger)
	}()

	status <- svc.Status{State: svc.Running, Accepts: accepted}
	for c := range r {
		switch c.Cmd {
		case svc.Interrogate:
			status <- c.CurrentStatus
		case svc.Stop, svc.Shutdown:
			logger.Printf("stop requested")
			cancel()
			status <- svc.Status{State: svc.StopPending}
			<-runDone
			return false, 0
		}
	}
	cancel()
	<-runDone
	return false, 0
}

func runKeygen(out, comment, listenAddr string) error {
	if out == "" {
		return errors.New("-out is required")
	}
	if _, err := os.Stat(out); err == nil {
		return fmt.Errorf("%s already exists; refusing to overwrite", out)
	} else if !os.IsNotExist(err) {
		return err
	}
	if listenAddr == "" {
		return errors.New("-listen-addr must not be empty")
	}
	if err := os.MkdirAll(filepath.Dir(out), 0700); err != nil {
		return err
	}
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	block, err := ssh.MarshalPrivateKey(priv, comment)
	if err != nil {
		return err
	}
	if err := os.WriteFile(out, pem.EncodeToMemory(block), 0600); err != nil {
		return err
	}
	sshPub, err := ssh.NewPublicKey(pub)
	if err != nil {
		return err
	}
	if comment == "" {
		comment = "rdp-agent"
	}
	authLine := fmt.Sprintf("restrict,port-forwarding,permitlisten=%q %s %s\n",
		listenAddr, strings.TrimSpace(string(ssh.MarshalAuthorizedKey(sshPub))), comment)
	pubPath := out + ".pub"
	if err := os.WriteFile(pubPath, []byte(authLine), 0600); err != nil {
		return err
	}
	fmt.Printf("Private key written to: %s\n", out)
	fmt.Printf("Authorized-keys line written to: %s\n", pubPath)
	fmt.Printf("Public key fingerprint: %s\n\n", ssh.FingerprintSHA256(sshPub))
	fmt.Println("Append the line in the .pub file to VPS ~rdptunnel/.ssh/authorized_keys, then fetch the host key.")
	return nil
}

func runFetchHostKey(host string, port int, out string) error {
	if host == "" || out == "" {
		return errors.New("-host and -out are required")
	}
	if port < 1 || port > 65535 {
		return errors.New("invalid -ssh-port")
	}
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	var captured ssh.PublicKey
	probeCfg := &ssh.ClientConfig{
		User: "rdp-agent-probe",
		HostKeyCallback: func(hostname string, remote net.Addr, key ssh.PublicKey) error {
			captured = key
			return nil
		},
		Timeout: 10 * time.Second,
	}
	conn, err := net.DialTimeout("tcp", addr, 10*time.Second)
	if err != nil {
		return err
	}
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	sshConn, _, _, hsErr := ssh.NewClientConn(conn, addr, probeCfg)
	if sshConn != nil {
		_ = sshConn.Close()
	}
	_ = conn.Close()
	if captured == nil {
		if hsErr != nil {
			return fmt.Errorf("SSH handshake failed: %w", hsErr)
		}
		return errors.New("no host key received")
	}
	if err := os.MkdirAll(filepath.Dir(out), 0700); err != nil {
		return err
	}
	line := knownhosts.Line([]string{knownhosts.Normalize(addr)}, captured)
	if !strings.HasSuffix(line, "\n") {
		line += "\n"
	}
	f, err := os.OpenFile(out, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	_, werr := f.Write([]byte(line))
	cerr := f.Close()
	if werr != nil {
		return werr
	}
	if cerr != nil {
		return cerr
	}
	fmt.Printf("SSH host %s key: %s\n", addr, ssh.FingerprintSHA256(captured))
	fmt.Printf("Wrote known_hosts entry to: %s\n", out)
	fmt.Println("IMPORTANT: compare this fingerprint with the VPS host-key fingerprint before starting the agent.")
	return nil
}

func main() {
	var (
		configPath   = flag.String("config", defaultConfigPath(), "path to agent JSON config")
		console      = flag.Bool("console", false, "run in foreground console mode")
		showVersion  = flag.Bool("version", false, "print version and exit")
		keygen       = flag.Bool("keygen", false, "generate ed25519 key pair and restricted authorized_keys line")
		outPath      = flag.String("out", "", "output path for -keygen or -fetch-hostkey")
		comment      = flag.String("comment", "rdp-agent", "key comment for -keygen")
		listenAddr   = flag.String("listen-addr", "127.0.0.1:23389", "permitlisten address for -keygen")
		fetchHostKey = flag.Bool("fetch-hostkey", false, "fetch VPS SSH host key into known_hosts (verify fingerprint!)")
		host         = flag.String("host", "", "VPS host for -fetch-hostkey")
		sshPort      = flag.Int("ssh-port", 22, "VPS SSH port for -fetch-hostkey")
	)
	flag.Parse()

	if *showVersion {
		fmt.Println("rdp-agent " + agentVersion)
		return
	}
	if *keygen {
		if err := runKeygen(*outPath, *comment, *listenAddr); err != nil {
			fmt.Fprintln(os.Stderr, "keygen error:", err)
			os.Exit(1)
		}
		return
	}
	if *fetchHostKey {
		if err := runFetchHostKey(*host, *sshPort, *outPath); err != nil {
			fmt.Fprintln(os.Stderr, "fetch-hostkey error:", err)
			os.Exit(1)
		}
		return
	}
	if *console {
		cfg, err := loadConfig(*configPath)
		if err != nil {
			fmt.Fprintln(os.Stderr, "config error:", err)
			os.Exit(1)
		}
		logger, closer := newLogger(cfg, true)
		if closer != nil {
			defer closer.Close()
		}
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, os.Interrupt)
		go func() {
			select {
			case <-sigCh:
				cancel()
			case <-ctx.Done():
			}
		}()
		logger.Printf("rdp-agent %s starting in console mode (config: %s)", agentVersion, *configPath)
		runAgent(ctx, cfg, logger)
		logger.Printf("rdp-agent stopped")
		return
	}

	isSvc, err := svc.IsWindowsService()
	if err != nil {
		fmt.Fprintln(os.Stderr, "service detection error:", err)
		os.Exit(1)
	}
	if !isSvc {
		fmt.Fprintln(os.Stderr, "rdp-agent must be started as a Windows service, or pass -console for foreground testing.")
		os.Exit(2)
	}
	if err := svc.Run(serviceName, &agentService{configPath: *configPath}); err != nil {
		fmt.Fprintln(os.Stderr, "service run error:", err)
		os.Exit(1)
	}
}
