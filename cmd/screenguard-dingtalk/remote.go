package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type remoteConfiguration struct {
	Channel      string   `json:"channel"`
	AppID        string   `json:"app_id"`
	Secret       string   `json:"secret"`
	Token        string   `json:"token"`
	AllowedUsers []string `json:"allowed_users"`
	ReadOnly     bool     `json:"read_only"`
}

type privateCommand struct {
	ID, Actor, Text string
	Date            time.Time
	Private         bool
}

type remoteCommandRouter struct {
	config      remoteConfiguration
	router      *commandRouter
	acceptAfter time.Time
	call        func(string) (string, error)
}

func readRemoteConfiguration(channel string, reader io.Reader) (remoteConfiguration, error) {
	cfg := remoteConfiguration{ReadOnly: true}
	decoder := json.NewDecoder(io.LimitReader(reader, 16*1024+1))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&cfg); err != nil {
		return cfg, errors.New("invalid receiver configuration")
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return cfg, errors.New("invalid receiver configuration")
	}
	if cfg.Channel != channel || (channel != "telegram" && channel != "feishu" && channel != "weCom") || len(cfg.AllowedUsers) == 0 || len(cfg.AllowedUsers) > 100 {
		return cfg, errors.New("invalid receiver configuration")
	}
	id := regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
	for _, actor := range cfg.AllowedUsers {
		if !id.MatchString(actor) {
			return cfg, errors.New("invalid allow list")
		}
		if channel == "telegram" {
			value, err := strconv.ParseInt(actor, 10, 64)
			if err != nil || value <= 0 {
				return cfg, errors.New("invalid user id")
			}
		}
		if channel == "feishu" && !strings.HasPrefix(actor, "ou_") {
			return cfg, errors.New("open id required")
		}
	}
	if channel == "telegram" {
		if !regexp.MustCompile(`^[0-9]+:[A-Za-z0-9_-]{10,256}$`).MatchString(cfg.Token) {
			return cfg, errors.New("invalid token")
		}
	} else if !id.MatchString(cfg.AppID) || cfg.Secret == "" || len(cfg.Secret) > 512 || strings.ContainsAny(cfg.Secret, "\r\n\t ") || (channel == "feishu" && !strings.HasPrefix(cfg.AppID, "cli_")) {
		return cfg, errors.New("invalid application credentials")
	}
	return cfg, nil
}

func runRemoteControl(channel, socket string, input io.Reader) error {
	cfg, err := readRemoteConfiguration(channel, input)
	if err != nil {
		return err
	}
	identity := cfg.AppID
	if channel == "telegram" {
		identity = strings.Split(cfg.Token, ":")[0]
	}
	digest := sha256.Sum256([]byte(channel + ":" + identity))
	replay, err := newReplayGuard(filepath.Join(filepath.Dir(socket), "remote-replay-"+hex.EncodeToString(digest[:8])+".json"))
	if err != nil {
		return err
	}
	allowed := make(map[string]struct{}, len(cfg.AllowedUsers))
	for _, id := range cfg.AllowedUsers {
		allowed[id] = struct{}{}
	}
	router := &remoteCommandRouter{config: cfg, acceptAfter: time.Now().Truncate(time.Second),
		router: &commandRouter{allowed: allowed, replay: replay, readOnly: cfg.ReadOnly, lastCommandAt: make(map[string]time.Time)}}
	router.call = func(command string) (string, error) { return callLocalApp(socket, "remote "+channel+" "+command) }
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	parent := os.Getppid()
	go func() {
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if os.Getppid() != parent {
					cancel()
					return
				}
			}
		}
	}()
	switch channel {
	case "telegram":
		return receiveTelegram(ctx, cfg, router, remoteHTTPClient())
	case "feishu":
		return receiveFeishu(ctx, cfg, router)
	case "weCom":
		return receiveWeCom(ctx, cfg, router)
	}
	return errors.New("unsupported channel")
}

// Reject groups, non-whitelisted senders, messages queued before this receiver
// started, stale timestamps, duplicates and control commands in read-only mode.
func (r *remoteCommandRouter) process(message privateCommand, now time.Time) string {
	if !r.admit(message) {
		return ""
	}
	return r.processAdmitted(message, now)
}

// Filter before entering platform queues. Excess traffic produces no reply or
// per-message audit event; otherwise the rejection path itself is a DoS vector.
func (r *remoteCommandRouter) admit(message privateCommand) bool {
	if !message.Private {
		return false
	}
	if _, allowed := r.router.allowed[message.Actor]; !allowed {
		if r.router.allowCommand("") {
			emitHelperEvent("denied", "whitelist", maskStaffID(message.Actor))
		}
		return false
	}
	if !r.router.allowCommand(message.Actor) {
		return false
	}
	emitHelperEvent("received")
	return true
}

func (r *remoteCommandRouter) processAdmitted(message privateCommand, now time.Time) string {
	// WeCom documents create_time as optional. Without it, permit only queries;
	// do not treat arrival time as proof that a control command is fresh.
	if message.Date.IsZero() && r.config.Channel != "weCom" || !message.Date.IsZero() && !messageIsFresh(message.Date, r.acceptAfter, now) {
		emitHelperEvent("denied", "expired", maskStaffID(message.Actor))
		return "消息已过期或早于接收器启动，未执行，请重新发送。"
	}
	duplicate, err := r.router.replay.remember(message.ID, now)
	if err != nil {
		emitHelperEvent("denied", "replay_unavailable", maskStaffID(message.Actor))
		return "安全检查失败，命令未执行。"
	}
	if duplicate {
		emitHelperEvent("duplicate", "", maskStaffID(message.Actor))
		return "该消息已处理，未重复执行。"
	}
	if len(message.Text) > 1024 {
		return "命令过长，未执行。"
	}
	command, reply, err := parseCommand(message.Text)
	if err != nil {
		return "命令格式错误。"
	}
	if reply != "" {
		return reply
	}
	if message.Date.IsZero() && !isReadCommand(command) {
		emitHelperEvent("denied", "missing_timestamp", maskStaffID(message.Actor))
		return "平台未提供消息时间，仅允许查询；控制命令未执行。"
	}
	if r.config.ReadOnly && !isReadCommand(command) {
		emitHelperEvent("denied", "read_only", maskStaffID(message.Actor))
		return "只读模式已开启，仅允许查询。"
	}
	emitHelperEvent("command", command, maskStaffID(message.Actor))
	result, err := r.call(command)
	if err != nil {
		result = "执行失败：无法联系 ScreenGuard 应用。"
	}
	outcome := "completed"
	if err != nil || strings.HasPrefix(result, "ERR ") {
		outcome = "failed"
	}
	emitHelperEvent("result", command+":"+outcome, maskStaffID(message.Actor))
	return result
}

func remoteHTTPClient() *http.Client {
	return &http.Client{Timeout: 40 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return errors.New("redirect refused") }}
}

func postRemoteJSON(ctx context.Context, client *http.Client, endpoint, token string, payload any, output any) error {
	body, err := json.Marshal(payload)
	if err != nil {
		return errors.New("invalid request")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return errors.New("invalid endpoint")
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := client.Do(req)
	if err != nil {
		return errors.New("platform request failed")
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return errors.New("platform request rejected")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 2*1024*1024+1))
	if err != nil || len(data) > 2*1024*1024 {
		return errors.New("platform response too large")
	}
	if json.Unmarshal(data, output) != nil {
		return errors.New("invalid platform response")
	}
	return nil
}

type telegramUpdate struct {
	ID      int64 `json:"update_id"`
	Message *struct {
		ID   int64  `json:"message_id"`
		Date int64  `json:"date"`
		Text string `json:"text"`
		From *struct {
			ID  int64 `json:"id"`
			Bot bool  `json:"is_bot"`
		} `json:"from"`
		Chat struct {
			ID   int64  `json:"id"`
			Type string `json:"type"`
		} `json:"chat"`
	} `json:"message"`
}

func telegramCommand(update telegramUpdate) (privateCommand, int64, bool) {
	m := update.Message
	if update.ID <= 0 || m == nil || m.From == nil || m.From.Bot || m.Chat.Type != "private" || m.Chat.ID != m.From.ID || m.From.ID <= 0 || m.ID <= 0 || m.Text == "" {
		return privateCommand{}, 0, false
	}
	text := m.Text
	if strings.HasPrefix(text, "/") {
		fields := strings.Fields(text)
		if len(fields) > 0 {
			fields[0] = strings.TrimPrefix(strings.Split(fields[0], "@")[0], "/")
			text = strings.Join(fields, " ")
		}
	}
	return privateCommand{ID: strconv.FormatInt(update.ID, 10), Actor: strconv.FormatInt(m.From.ID, 10), Text: text, Date: time.Unix(m.Date, 0), Private: true}, m.Chat.ID, true
}

func receiveTelegram(ctx context.Context, cfg remoteConfiguration, router *remoteCommandRouter, client *http.Client) error {
	base := "https://api.telegram.org/bot" + cfg.Token + "/"
	var me struct {
		OK bool `json:"ok"`
	}
	if err := postRemoteJSON(ctx, client, base+"getMe", "", map[string]any{}, &me); err != nil || !me.OK {
		return errors.New("telegram authentication failed")
	}
	offset := int64(0)
	ready := false
	for ctx.Err() == nil {
		var response struct {
			OK     bool             `json:"ok"`
			Result []telegramUpdate `json:"result"`
		}
		if err := postRemoteJSON(ctx, client, base+"getUpdates", "", map[string]any{"offset": offset, "timeout": 25, "limit": 100, "allowed_updates": []string{"message"}}, &response); err != nil || !response.OK {
			return errors.New("telegram receive failed")
		}
		if !ready {
			fmt.Fprintln(os.Stdout, "READY")
			ready = true
		}
		for _, update := range response.Result {
			if update.ID >= offset {
				offset = update.ID + 1
			} else {
				continue
			}
			message, chat, valid := telegramCommand(update)
			if !valid {
				continue
			}
			reply := router.process(message, time.Now())
			if reply == "" {
				continue
			}
			for _, part := range splitRemoteReply(reply, 3500) {
				var result struct {
					OK bool `json:"ok"`
				}
				err := postRemoteJSON(ctx, client, base+"sendMessage", "", map[string]any{"chat_id": chat, "text": part, "link_preview_options": map[string]bool{"is_disabled": true}}, &result)
				if err != nil || !result.OK {
					emitHelperEvent("reply_failed")
					break
				}
				emitHelperEvent("replied")
			}
		}
	}
	return ctx.Err()
}

func splitRemoteReply(text string, limit int) []string {
	runes := []rune(text)
	var result []string
	for len(runes) > 0 {
		count := len(runes)
		if count > limit {
			count = limit
		}
		result = append(result, string(runes[:count]))
		runes = runes[count:]
	}
	return result
}

// Serializes command workers independently of platform callback acknowledgments.
type remoteQueue struct {
	once     sync.Once
	messages chan func()
}

func (q *remoteQueue) start(ctx context.Context) {
	q.once.Do(func() {
		q.messages = make(chan func(), 32)
		go func() {
			for {
				select {
				case <-ctx.Done():
					return
				case work := <-q.messages:
					if ctx.Err() == nil {
						work()
					}
				}
			}
		}()
	})
}
func (q *remoteQueue) add(work func()) bool {
	select {
	case q.messages <- work:
		return true
	default:
		return false
	}
}
