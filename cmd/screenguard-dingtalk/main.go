package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/open-dingtalk/dingtalk-stream-sdk-go/chatbot"
	"github.com/open-dingtalk/dingtalk-stream-sdk-go/client"
)

type config struct {
	Enabled        bool     `json:"enabled"`
	ClientID       string   `json:"client_id"`
	AllowedStaffID []string `json:"allowed_staff_ids"`
	ReadOnly       bool     `json:"read_only"`
}

type commandRouter struct {
	socketPath string
	allowed    map[string]struct{}

	mu            sync.Mutex
	replay        *replayGuard
	readOnly      bool
	lastCommandAt map[string]time.Time
	acceptAfter   time.Time
	replyClient   *http.Client
	call          func(string) (string, error)
}

func main() {
	parentPID := os.Getppid()
	defaultConfig := defaultConfigPath()
	defaultSocket := defaultSocketPath()
	configPath := flag.String("config", defaultConfig, "ScreenGuard configuration JSON")
	socketPath := flag.String("socket", defaultSocket, "ScreenGuard Unix socket")
	notifyEvent := flag.String("notify", "", "send a ScreenGuard notification and stop")
	remoteChannel := flag.String("remote-channel", "", "receive private commands on telegram, feishu or weCom")
	flag.Parse()
	if *remoteChannel != "" {
		if err := runRemoteControl(*remoteChannel, *socketPath, os.Stdin); err != nil {
			log.Fatal("Remote receiver stopped; check configuration, permissions and network")
		}
		return
	}

	cfg, err := loadConfig(*configPath)
	if err != nil {
		log.Fatalf("load config: %v", err)
	}
	if !cfg.Enabled {
		if *notifyEvent != "" {
			log.Fatal("DingTalk integration is disabled")
		}
		log.Print("DingTalk integration is disabled")
		return
	}
	if strings.TrimSpace(cfg.ClientID) == "" {
		log.Fatal("client_id is required")
	}
	if len(cfg.AllowedStaffID) == 0 {
		log.Fatal("allowed_staff_ids must contain at least one staff id")
	}

	var clientSecret, messageText string
	if *notifyEvent == "report" || *notifyEvent == "status" || *notifyEvent == "security" {
		clientSecret, messageText, err = readMessageInput(os.Stdin)
	} else {
		clientSecret, err = readSecret(os.Stdin)
	}
	if err != nil {
		log.Fatalf("read DingTalk client secret from parent app: %v", err)
	}
	if clientSecret == "" {
		log.Fatal("DingTalk client secret is empty")
	}
	if *notifyEvent != "" {
		ctx, cancel := context.WithTimeout(context.Background(), 9*time.Second)
		defer cancel()
		if err := notifyUsers(ctx, dingTalkHTTPClient(), "https://api.dingtalk.com", cfg, clientSecret, *notifyEvent, messageText); err != nil {
			log.Fatalf("send notification: %v", err)
		}
		return
	}

	allowed := make(map[string]struct{}, len(cfg.AllowedStaffID))
	for _, staffID := range cfg.AllowedStaffID {
		staffID = strings.TrimSpace(staffID)
		if staffID != "" {
			allowed[staffID] = struct{}{}
		}
	}
	if len(allowed) == 0 {
		log.Fatal("allowed_staff_ids must contain a non-empty staff id")
	}

	replay, err := newReplayGuard(filepath.Join(filepath.Dir(*socketPath), "replay.json"))
	if err != nil {
		log.Fatal("cannot load command replay protection")
	}
	router := &commandRouter{
		socketPath:    *socketPath,
		allowed:       allowed,
		replay:        replay,
		readOnly:      cfg.ReadOnly,
		lastCommandAt: make(map[string]time.Time),
		acceptAfter:   time.Now().Truncate(time.Second),
	}

	streamClient := client.NewStreamClient(client.WithAppCredential(client.NewAppCredentialConfig(cfg.ClientID, clientSecret)))
	streamClient.RegisterChatBotCallbackRouter(router.handle)
	log.Printf("DingTalk Stream client starting; allowed staff ids: %d", len(allowed))
	if err := streamClient.Start(context.Background()); err != nil {
		log.Fatal("DingTalk Stream connection failed; check network and app credentials")
	}
	_, _ = fmt.Fprintln(os.Stdout, "READY")
	defer streamClient.Close()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(stop)
	if parentPID > 1 {
		go func() {
			ticker := time.NewTicker(5 * time.Second)
			defer ticker.Stop()
			for range ticker.C {
				if os.Getppid() != parentPID {
					select {
					case stop <- syscall.SIGTERM:
					default:
					}
					return
				}
			}
		}()
	}
	<-stop
}

func (r *commandRouter) handle(ctx context.Context, data *chatbot.BotCallbackDataModel) ([]byte, error) {
	if data == nil {
		return nil, nil
	}
	if _, ok := r.allowed[data.SenderStaffId]; !ok {
		if r.allowCommand("") {
			emitHelperEvent("denied", "whitelist", maskStaffID(data.SenderStaffId))
		}
		return nil, nil
	}
	if !r.allowCommand(data.SenderStaffId) {
		return nil, nil
	}
	emitHelperEvent("received")
	now := time.Now()
	if data.CreateAt <= 0 || !messageIsFresh(time.UnixMilli(data.CreateAt), r.acceptAfter, now) ||
		data.SessionWebhookExpiredTime <= now.UnixMilli() {
		emitHelperEvent("denied", "expired", maskStaffID(data.SenderStaffId))
		return nil, nil // Expired callbacks must not trigger even a reply request.
	}
	if len(data.Text.Content) > 1024 || (data.ConversationType != "1" && data.ConversationType != "2") || data.Msgtype != "text" {
		return nil, nil
	}
	if !validDingTalkReplyURL(data.SessionWebhook) {
		return nil, nil
	}
	duplicate, replayError := r.replay.remember(data.MsgId, time.Now())
	if replayError != nil {
		emitHelperEvent("denied", "replay_unavailable", maskStaffID(data.SenderStaffId))
		return nil, r.reply(ctx, data, "安全检查失败，命令未执行，请检查本机安全记录存储。")
	}
	if duplicate {
		emitHelperEvent("duplicate", "", maskStaffID(data.SenderStaffId))
		return nil, r.reply(ctx, data, "该消息已处理，为避免重复操作未再次执行。")
	}
	command, reply, err := parseCommand(data.Text.Content)
	if err != nil {
		return nil, r.reply(ctx, data, err.Error())
	}
	if reply != "" {
		return nil, r.reply(ctx, data, reply)
	}
	if r.readOnly && !isReadCommand(command) {
		emitHelperEvent("denied", "read_only", maskStaffID(data.SenderStaffId))
		return nil, r.reply(ctx, data, "只读模式已开启，仅允许查询状态、报告和审计。")
	}
	emitHelperEvent("command", command, maskStaffID(data.SenderStaffId))

	call := r.call
	if call == nil {
		call = func(command string) (string, error) { return callLocalApp(r.socketPath, command) }
	}
	result, err := call("remote dingTalk " + command)
	if err != nil {
		result = "执行失败：" + err.Error()
	}
	outcome := "completed"
	if err != nil || strings.HasPrefix(result, "ERR ") {
		outcome = "failed"
	}
	emitHelperEvent("result", command+":"+outcome, maskStaffID(data.SenderStaffId))
	return nil, r.reply(ctx, data, result)
}

func (r *commandRouter) reply(ctx context.Context, data *chatbot.BotCallbackDataModel, message string) error {
	client := r.replyClient
	if client == nil {
		client = dingTalkHTTPClient()
	}
	err := replyTextWithClient(ctx, client, data.SessionWebhook, message)
	if err != nil {
		emitHelperEvent("reply_failed", err.Error())
	} else {
		emitHelperEvent("replied")
	}
	return err
}

func emitHelperEvent(kind string, details ...string) {
	parts := []string{"EVENT", kind}
	for _, detail := range details {
		detail = strings.NewReplacer("\r", " ", "\n", " ", "\t", " ").Replace(strings.TrimSpace(detail))
		if len([]rune(detail)) > 200 {
			detail = string([]rune(detail)[:200])
		}
		parts = append(parts, detail)
	}
	_, _ = fmt.Fprintln(os.Stdout, strings.Join(parts, "\t"))
}

func (r *commandRouter) allowCommand(staffID string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.lastCommandAt == nil {
		r.lastCommandAt = make(map[string]time.Time)
	}
	now := time.Now()
	for actor, timestamp := range r.lastCommandAt {
		if now.Sub(timestamp) >= 2*time.Second {
			delete(r.lastCommandAt, actor)
		}
	}
	if len(r.lastCommandAt) >= 1000 {
		return false
	}
	if previous, ok := r.lastCommandAt[staffID]; ok && now.Sub(previous) < 2*time.Second {
		return false
	}
	r.lastCommandAt[staffID] = now
	return true
}

func maskStaffID(staffID string) string {
	staffID = strings.TrimSpace(staffID)
	if staffID == "" {
		return "未知账号"
	}
	runes := []rune(staffID)
	if len(runes) <= 4 {
		return "***"
	}
	return string(runes[:2]) + "***" + string(runes[len(runes)-2:])
}

func parseCommand(content string) (command, reply string, err error) {
	text := strings.TrimSpace(content)
	text = strings.ReplaceAll(text, "\n", " ")
	text = strings.TrimSpace(text)
	if strings.HasPrefix(text, "@") {
		parts := strings.Fields(text)
		if len(parts) > 1 {
			text = strings.TrimSpace(strings.Join(parts[1:], " "))
		}
	}

	switch {
	case text == "帮助" || strings.EqualFold(text, "help"):
		return "", "支持命令：状态、设备、熄屏、锁屏、锁屏并熄屏、暂停、暂停 N 分钟、暂停到 HH:mm、恢复、阈值 N 分钟、日报、周报、月报、应用日报、应用周报、应用月报、审计、安全、安全记录、登录尝试、界面登录、SSH连接、布防、撤防、本次离开、上次离开。", nil
	case text == "报告" || strings.EqualFold(text, "report"):
		return "", "发送“日报”“周报”或“月报”，可查看截至目前的使用情况。", nil
	case text == "状态" || strings.EqualFold(text, "status"):
		return "status", "", nil
	case text == "设备" || text == "设备状态" || strings.EqualFold(text, "devices"):
		return "devices", "", nil
	case text == "审计" || strings.EqualFold(text, "audit"):
		return "audit", "", nil
	case text == "安全" || text == "系统安全" || strings.EqualFold(text, "security"):
		return "security", "", nil
	case text == "安全记录" || strings.EqualFold(text, "security events"):
		return "security events", "", nil
	case text == "登录尝试" || text == "SSH登录" || strings.EqualFold(text, "security logins"):
		return "security logins", "", nil
	case text == "界面登录" || text == "本机登录" || strings.EqualFold(text, "security local-logins"):
		return "security local-logins", "", nil
	case text == "SSH连接" || text == "SSH 连接" || text == "连接时长" || strings.EqualFold(text, "security connections"):
		return "security connections", "", nil
	case text == "本次离开" || strings.EqualFold(text, "guard report"):
		return "guard report", "", nil
	case text == "上次离开" || strings.EqualFold(text, "guard last"):
		return "guard last", "", nil
	case text == "布防" || strings.EqualFold(text, "guard arm"):
		return "guard arm", "", nil
	case text == "撤防" || strings.EqualFold(text, "guard disarm"):
		return "guard disarm", "", nil
	case text == "应用日报" || strings.EqualFold(text, "apps daily"):
		return "apps daily", "", nil
	case text == "应用周报" || strings.EqualFold(text, "apps weekly"):
		return "apps weekly", "", nil
	case text == "应用月报" || strings.EqualFold(text, "apps monthly"):
		return "apps monthly", "", nil
	case text == "日报" || strings.EqualFold(text, "report daily"):
		return "report daily", "", nil
	case text == "周报" || strings.EqualFold(text, "report weekly"):
		return "report weekly", "", nil
	case text == "月报" || strings.EqualFold(text, "report monthly"):
		return "report monthly", "", nil
	case text == "熄屏" || strings.EqualFold(text, "sleep"):
		return "sleep", "", nil
	case text == "锁屏并熄屏" || strings.EqualFold(text, "lock_sleep"):
		return "lock_sleep", "", nil
	case text == "锁屏" || strings.EqualFold(text, "lock"):
		return "lock", "", nil
	case text == "暂停" || strings.EqualFold(text, "pause"):
		return "pause", "", nil
	case text == "恢复" || strings.EqualFold(text, "resume"):
		return "resume", "", nil
	}

	pauseMinutes := regexp.MustCompile(`(?i)^(?:暂停\s*([0-9]{1,4})\s*分钟|pause for ([0-9]{1,4}))$`)
	if match := pauseMinutes.FindStringSubmatch(text); len(match) == 3 {
		value := match[1]
		if value == "" {
			value = match[2]
		}
		minutes, _ := strconv.Atoi(value)
		if minutes < 1 || minutes > 1440 {
			return "", "暂停时长须为 1 至 1440 分钟。", nil
		}
		return "pause for " + strconv.Itoa(minutes), "", nil
	}
	pauseClock := regexp.MustCompile(`(?i)^(?:暂停到\s*|pause until )([0-9]{2}):([0-9]{2})$`)
	if match := pauseClock.FindStringSubmatch(text); len(match) == 3 {
		hour, _ := strconv.Atoi(match[1])
		minute, _ := strconv.Atoi(match[2])
		if hour > 23 || minute > 59 {
			return "", "暂停时刻须为有效的 HH:mm。", nil
		}
		return fmt.Sprintf("pause until %02d:%02d", hour, minute), "", nil
	}

	thresholdPattern := regexp.MustCompile(`^(?:阈值|threshold)\s*([0-9]{1,3})\s*(?:分钟|min(?:utes?)?)?$`)
	match := thresholdPattern.FindStringSubmatch(text)
	if len(match) == 2 {
		minutes, _ := strconv.Atoi(match[1])
		if minutes < 1 || minutes > 120 {
			return "", "阈值须为 1 至 120 分钟。", nil
		}
		return "threshold " + strconv.Itoa(minutes), "", nil
	}
	return "", "不支持的命令。发送“帮助”查看可用命令。", nil
}

func callLocalApp(socketPath, command string) (string, error) {
	connection, err := net.DialTimeout("unix", socketPath, 3*time.Second)
	if err != nil {
		return "", errors.New("ScreenGuard 应用未运行")
	}
	defer connection.Close()
	_ = connection.SetDeadline(time.Now().Add(5 * time.Second))

	if _, err := fmt.Fprintf(connection, "%s\n", command); err != nil {
		return "", err
	}
	return readLocalResponse(connection)
}

func readLocalResponse(reader io.Reader) (string, error) {
	const maxResponseBytes = 16 * 1024
	response, err := io.ReadAll(io.LimitReader(reader, maxResponseBytes+1))
	if err != nil {
		return "", err
	}
	if len(response) > maxResponseBytes {
		return "", errors.New("ScreenGuard response is too large")
	}
	message := strings.TrimSpace(string(response))
	if message == "" {
		return "", errors.New("ScreenGuard returned an empty response")
	}
	return message, nil
}

func replyText(ctx context.Context, sessionWebhook, message string) error {
	return replyTextWithClient(ctx, dingTalkHTTPClient(), sessionWebhook, message)
}

func dingTalkHTTPClient() *http.Client {
	return &http.Client{Timeout: 5 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("redirect refused") }}
}

func validDingTalkReplyURL(endpoint string) bool {
	u, err := url.Parse(endpoint)
	if err != nil || u.Scheme != "https" || u.Host != "oapi.dingtalk.com" || u.User != nil || u.Fragment != "" || u.Path != "/robot/sendBySession" {
		return false
	}
	query, err := url.ParseQuery(u.RawQuery)
	return err == nil && len(query) == 1 && len(query["session"]) == 1 && query.Get("session") != "" && len(query.Get("session")) <= 4096
}

func replyTextWithClient(ctx context.Context, client *http.Client, sessionWebhook, message string) error {
	if !validDingTalkReplyURL(sessionWebhook) {
		return errors.New("invalid reply endpoint")
	}
	body, err := json.Marshal(map[string]any{"msgtype": "text", "text": map[string]string{"content": message}})
	if err != nil {
		return errors.New("reply encoding failed")
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, sessionWebhook, bytes.NewReader(body))
	if err != nil {
		return errors.New("invalid reply endpoint")
	}
	request.Header.Set("Content-Type", "application/json")
	response, err := client.Do(request)
	if err != nil {
		return errors.New("reply network request failed")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("reply HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 16*1024+1))
	if err != nil || len(data) > 16*1024 {
		return errors.New("invalid reply response")
	}
	var result struct {
		Code *int `json:"errcode"`
	}
	if err := json.Unmarshal(data, &result); err != nil {
		return errors.New("invalid reply response")
	}
	if result.Code == nil {
		return errors.New("invalid reply response")
	}
	if *result.Code != 0 {
		return fmt.Errorf("reply rejected (%d)", *result.Code)
	}
	return nil
}

func loadConfig(path string) (config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return config{}, err
	}
	var cfg config
	if err := json.Unmarshal(data, &cfg); err != nil {
		return config{}, err
	}
	return cfg, nil
}

func readSecret(reader io.Reader) (string, error) {
	limited := io.LimitReader(reader, 16*1024)
	data, err := io.ReadAll(limited)
	if err != nil {
		return "", err
	}
	secret := strings.TrimSpace(string(data))
	if secret == "" {
		return "", errors.New("empty secret")
	}
	return secret, nil
}

func defaultConfigPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Application Support", "ScreenGuard", "dingtalk.json")
}

func defaultSocketPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Application Support", "ScreenGuard", "command.sock")
}

// Keep deterministic output when this helper is extended to report its config.
func sortedStaffIDs(ids map[string]struct{}) []string {
	result := make([]string, 0, len(ids))
	for id := range ids {
		result = append(result, id)
	}
	sort.Strings(result)
	return result
}
