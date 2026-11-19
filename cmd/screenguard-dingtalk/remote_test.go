package main

import (
	"context"
	"encoding/json"
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"
	"time"

	larkevent "github.com/larksuite/oapi-sdk-go/v3/event"
	larkim "github.com/larksuite/oapi-sdk-go/v3/service/im/v1"
)

func testRemoteRouter(t *testing.T, channel string, readOnly bool) (*remoteCommandRouter, *int) {
	t.Helper()
	replay, err := newReplayGuard(filepath.Join(t.TempDir(), "replay.json"))
	if err != nil {
		t.Fatal(err)
	}
	calls := new(int)
	r := &remoteCommandRouter{config: remoteConfiguration{Channel: channel, ReadOnly: readOnly}, acceptAfter: time.Now().Add(-time.Minute),
		router: &commandRouter{allowed: map[string]struct{}{"123": {}}, replay: replay},
		call:   func(command string) (string, error) { *calls++; return "OK " + command, nil }}
	return r, calls
}

type mockPlatformTransport struct {
	base     *url.URL
	original http.RoundTripper
}

func (m mockPlatformTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if request.URL.Scheme != "https" || (request.URL.Host != "api.telegram.org" && request.URL.Host != "open.feishu.cn" && request.URL.Host != "oapi.dingtalk.com") {
		return nil, fmt.Errorf("unexpected official endpoint")
	}
	copy := request.Clone(request.Context())
	endpoint := *request.URL
	endpoint.Scheme = m.base.Scheme
	endpoint.Host = m.base.Host
	copy.URL = &endpoint
	return m.original.RoundTrip(copy)
}

func TestTelegramPollingProcessesPrivateCommandAndRepliesWithoutWebhookChanges(t *testing.T) {
	router, _ := testRemoteRouter(t, "telegram", true)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	commands := make(chan string, 1)
	router.call = func(command string) (string, error) { commands <- command; return "OK mock-status", nil }
	replies := make(chan string, 1)
	polls := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case strings.HasSuffix(r.URL.Path, "/getMe"):
			io.WriteString(w, `{"ok":true}`)
		case strings.HasSuffix(r.URL.Path, "/getUpdates"):
			polls++
			if polls == 1 {
				fmt.Fprintf(w, `{"ok":true,"result":[{"update_id":10,"message":{"message_id":1,"date":%d,"text":"状态","from":{"id":123},"chat":{"id":123,"type":"private"}}}]}`, time.Now().Unix())
			} else {
				<-r.Context().Done()
			}
		case strings.HasSuffix(r.URL.Path, "/sendMessage"):
			var body struct {
				ChatID int64  `json:"chat_id"`
				Text   string `json:"text"`
			}
			json.NewDecoder(r.Body).Decode(&body)
			if body.ChatID != 123 {
				t.Error("reply escaped original private chat")
			}
			replies <- body.Text
			io.WriteString(w, `{"ok":true}`)
		default:
			t.Error("unexpected API, including webhook mutation", r.URL.Path)
			http.Error(w, "unexpected", 400)
		}
	}))
	defer server.Close()
	base, _ := url.Parse(server.URL)
	client := remoteHTTPClient()
	client.Transport = mockPlatformTransport{base, server.Client().Transport}
	done := make(chan error, 1)
	go func() {
		done <- receiveTelegram(ctx, remoteConfiguration{Token: "123:fake_test_token"}, router, client)
	}()
	select {
	case command := <-commands:
		if command != "status" {
			t.Fatal(command)
		}
	case <-ctx.Done():
		t.Fatal("command not received")
	}
	select {
	case reply := <-replies:
		if reply != "OK mock-status" {
			t.Fatal(reply)
		}
	case <-ctx.Done():
		t.Fatal("reply not received")
	}
	cancel()
	<-done
}

func TestFeishuTokenExchangeAndOriginalMessageReply(t *testing.T) {
	auths, replies := 0, 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.Path, "/auth/") {
			auths++
			io.WriteString(w, `{"code":0,"tenant_access_token":"fake-access-token","expire":7200}`)
			return
		}
		if r.URL.Path != "/open-apis/im/v1/messages/om_original/reply" || r.Header.Get("Authorization") != "Bearer fake-access-token" {
			t.Error("invalid reply destination or authentication")
		}
		var body map[string]string
		json.NewDecoder(r.Body).Decode(&body)
		if body["msg_type"] != "text" || body["content"] != `{"text":"mock reply"}` || len(body["uuid"]) != 32 {
			t.Error("invalid reply body")
		}
		replies++
		io.WriteString(w, `{"code":0}`)
	}))
	defer server.Close()
	base, _ := url.Parse(server.URL)
	client := remoteHTTPClient()
	client.Transport = mockPlatformTransport{base, server.Client().Transport}
	replier := feishuReplyClient{config: remoteConfiguration{AppID: "cli_fake", Secret: "fake"}, client: client}
	for i := 0; i < 2; i++ {
		if err := replier.reply(context.Background(), "om_original", "mock reply"); err != nil {
			t.Fatal(err)
		}
	}
	if auths != 1 || replies != 2 {
		t.Fatal("token cache or reply failed")
	}
}

func TestWeComAuthenticationPrivateCommandAndReplyAcknowledgment(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	router, _ := testRemoteRouter(t, "weCom", true)
	commands := make(chan string, 1)
	router.call = func(command string) (string, error) { commands <- command; return "OK mock-status", nil }
	replies := make(chan bool, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		connection, err := (&websocket.Upgrader{}).Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer connection.Close()
		var auth weComFrame
		if err := connection.ReadJSON(&auth); err != nil {
			t.Error(err)
			return
		}
		if auth.Command != "aibot_subscribe" || !strings.Contains(string(auth.Body), `"bot_id":"bot1"`) {
			t.Error("invalid auth frame")
		}
		connection.WriteJSON(map[string]any{"headers": auth.Headers, "errcode": 0})
		connection.WriteJSON(map[string]any{"cmd": "aibot_msg_callback", "headers": map[string]string{"req_id": "request1"}, "body": map[string]any{
			"msgid": "m1", "aibotid": "bot1", "chattype": "single", "msgtype": "text", "from": map[string]string{"userid": "123"}, "text": map[string]string{"content": "状态"}, "create_time": time.Now().Unix()}})
		var reply weComFrame
		if err := connection.ReadJSON(&reply); err != nil {
			t.Error(err)
			return
		}
		var body struct {
			Type   string `json:"msgtype"`
			Stream struct {
				Content string `json:"content"`
				Finish  bool   `json:"finish"`
			} `json:"stream"`
		}
		json.Unmarshal(reply.Body, &body)
		replies <- reply.Command == "aibot_respond_msg" && reply.Headers.RequestID == "request1" && body.Type == "stream" && body.Stream.Finish && body.Stream.Content == "OK mock-status"
		connection.WriteJSON(map[string]any{"headers": reply.Headers, "errcode": 0})
		<-ctx.Done()
	}))
	defer server.Close()
	connection, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() {
		done <- handleWeComConnection(ctx, remoteConfiguration{AppID: "bot1", Secret: "fake"}, router, connection)
	}()
	select {
	case command := <-commands:
		if command != "status" {
			t.Fatal(command)
		}
	case <-ctx.Done():
		t.Fatal("command not received")
	}
	select {
	case valid := <-replies:
		if !valid {
			t.Fatal("invalid response frame")
		}
	case <-ctx.Done():
		t.Fatal("reply not received")
	}
	cancel()
	<-done
}

func clearRemoteRateLimit(r *remoteCommandRouter) {
	r.router.mu.Lock()
	r.router.lastCommandAt = nil
	r.router.mu.Unlock()
}

func TestRemoteControlsRequirePrivateWhitelistedFreshUniqueMessages(t *testing.T) {
	for _, channel := range []string{"telegram", "feishu", "weCom"} {
		t.Run(channel, func(t *testing.T) {
			r, calls := testRemoteRouter(t, channel, false)
			now := time.Now()
			valid := privateCommand{ID: "a", Actor: "123", Text: "锁屏", Date: now, Private: true}
			invalid := []privateCommand{valid, valid, valid, valid, valid}
			invalid[0].Private = false
			invalid[1].Actor = "999"
			invalid[2].Date = now.Add(-10 * time.Minute)
			invalid[3].Date = now.Add(time.Minute)
			invalid[4].ID = ""
			for _, message := range invalid {
				clearRemoteRateLimit(r)
				r.process(message, now)
			}
			if *calls != 0 {
				t.Fatal("unsafe command executed")
			}
			clearRemoteRateLimit(r)
			if got := r.process(valid, now); got != "OK lock" {
				t.Fatal(got)
			}
			clearRemoteRateLimit(r)
			r.process(valid, now)
			if *calls != 1 {
				t.Fatal("duplicate executed")
			}
			persisted, err := newReplayGuard(r.router.replay.path)
			if err != nil {
				t.Fatal(err)
			}
			r.router.replay = persisted
			clearRemoteRateLimit(r)
			r.process(valid, now)
			if *calls != 1 {
				t.Fatal("duplicate executed after restart")
			}
		})
	}
}

func TestRemoteReadOnlyAndMissingTimestampFailClosed(t *testing.T) {
	r, calls := testRemoteRouter(t, "telegram", true)
	now := time.Now()
	r.process(privateCommand{ID: "a", Actor: "123", Text: "暂停 30 分钟", Date: now, Private: true}, now)
	if *calls != 0 {
		t.Fatal("read-only control executed")
	}
	clearRemoteRateLimit(r)
	if got := r.process(privateCommand{ID: "b", Actor: "123", Text: "设备", Date: now, Private: true}, now); got != "OK devices" {
		t.Fatal(got)
	}
	r, calls = testRemoteRouter(t, "weCom", false)
	r.process(privateCommand{ID: "c", Actor: "123", Text: "锁屏", Private: true}, now)
	if *calls != 0 {
		t.Fatal("untimed control executed")
	}
	clearRemoteRateLimit(r)
	if got := r.process(privateCommand{ID: "d", Actor: "123", Text: "状态", Private: true}, now); got != "OK status" {
		t.Fatal(got)
	}
}

func TestRemoteConfigurationDoesNotAcceptMissingAllowListOrInjectedTokens(t *testing.T) {
	for _, raw := range []string{
		`{"channel":"telegram","token":"123:valid_test_token","allowed_users":[]}`,
		`{"channel":"telegram","token":"123:valid_test_token","allowed_users":["-1001"]}`,
		`{"channel":"telegram","token":"123:valid/test_token","allowed_users":["123"]}`,
		`{"channel":"feishu","app_id":"cli_test","secret":"test","allowed_users":["someone"]}`,
	} {
		var obj map[string]any
		json.Unmarshal([]byte(raw), &obj)
		if _, err := readRemoteConfiguration(obj["channel"].(string), strings.NewReader(raw)); err == nil {
			t.Fatal("accepted invalid configuration")
		}
	}
}

func TestTelegramAndWeComOnlyConvertHumanPrivateTextMessages(t *testing.T) {
	var update telegramUpdate
	json.Unmarshal([]byte(`{"update_id":1,"message":{"message_id":2,"date":1800000000,"text":"/status","from":{"id":123},"chat":{"id":123,"type":"private"}}}`), &update)
	command, chat, ok := telegramCommand(update)
	if !ok || command.Text != "status" || chat != 123 {
		t.Fatal("valid telegram private message rejected")
	}
	update.Message.Chat.Type = "group"
	if _, _, ok := telegramCommand(update); ok {
		t.Fatal("group accepted")
	}
	update.Message.Chat.Type = "private"
	update.Message.From.Bot = true
	if _, _, ok := telegramCommand(update); ok {
		t.Fatal("bot accepted")
	}
	var frame weComFrame
	json.Unmarshal([]byte(`{"cmd":"aibot_msg_callback","headers":{"req_id":"r1"},"body":{"msgid":"m1","aibotid":"bot1","chattype":"single","from":{"userid":"alice"},"msgtype":"text","text":{"content":"状态"},"create_time":1800000000}}`), &frame)
	if message, ok := weComCommand(frame, "bot1"); !ok || message.Date.Unix() != 1800000000 {
		t.Fatal("valid wecom message rejected")
	}
	if _, ok := weComCommand(frame, "other-bot"); ok {
		t.Fatal("wrong bot accepted")
	}
	frame.Body = []byte(strings.Replace(string(frame.Body), `"single"`, `"group"`, 1))
	if _, ok := weComCommand(frame, "bot1"); ok {
		t.Fatal("wecom group accepted")
	}
}

func TestFeishuChecksAppSenderChatAndMessageType(t *testing.T) {
	var event larkim.P2MessageReceiveV1
	event.EventV2Base = &larkevent.EventV2Base{}
	json.Unmarshal([]byte(`{"header":{"app_id":"cli_test"},"event":{"sender":{"sender_id":{"open_id":"ou_alice"},"sender_type":"user"},"message":{"message_id":"om_test","create_time":"1800000000000","chat_type":"p2p","message_type":"text","content":"{\"text\":\"状态\"}"}}}`), &event)
	if message, ok := feishuCommand(&event, "cli_test"); !ok || message.Actor != "ou_alice" {
		t.Fatal("private text rejected")
	}
	if _, ok := feishuCommand(&event, "cli_other"); ok {
		t.Fatal("wrong app accepted")
	}
	group := "group"
	event.Event.Message.ChatType = &group
	if _, ok := feishuCommand(&event, "cli_test"); ok {
		t.Fatal("group accepted")
	}
}

func TestPlatformHTTPRefusesRedirectAndOversizedOrInvalidBodies(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/redirect":
			http.Redirect(w, r, "/ok", http.StatusFound)
		case "/large":
			io.WriteString(w, strings.Repeat("x", 2*1024*1024+1))
		case "/ok":
			io.WriteString(w, `{"ok":true}`)
		default:
			io.WriteString(w, "invalid")
		}
	}))
	defer server.Close()
	client := remoteHTTPClient()
	var response map[string]any
	for _, path := range []string{"/redirect", "/large", "/invalid"} {
		if postRemoteJSON(context.Background(), client, server.URL+path, "", map[string]any{}, &response) == nil {
			t.Fatal("invalid response accepted", path)
		}
	}
	if err := postRemoteJSON(context.Background(), client, server.URL+"/ok", "", map[string]any{}, &response); err != nil {
		t.Fatal(err)
	}
}
