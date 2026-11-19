package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/open-dingtalk/dingtalk-stream-sdk-go/chatbot"
)

func TestPrivateMessageCallsLocalAppAndReplies(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "screenguard-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socketPath := filepath.Join(dir, "command.sock")
	listener, err := net.Listen("unix", socketPath)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()

	commands := make(chan string, 1)
	go func() {
		connection, err := listener.Accept()
		if err != nil {
			return
		}
		defer connection.Close()
		command, _ := bufio.NewReader(connection).ReadString('\n')
		commands <- strings.TrimSpace(command)
		_, _ = connection.Write([]byte("OK 显示器亮屏，未锁屏\n"))
	}()

	replies := make(chan string, 1)
	webhook := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var message struct {
			Text struct {
				Content string `json:"content"`
			} `json:"text"`
		}
		if err := json.NewDecoder(r.Body).Decode(&message); err != nil {
			t.Errorf("decode reply: %v", err)
		}
		replies <- message.Text.Content
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"errcode":0}`))
	}))
	defer webhook.Close()

	router := &commandRouter{
		socketPath:  socketPath,
		replyClient: testDingTalkHTTPClient(webhook),
		allowed:     map[string]struct{}{"staff-a": {}},
		replay:      &replayGuard{seen: make(map[string]time.Time)},
	}
	message := &chatbot.BotCallbackDataModel{
		MsgId:          "message-1",
		SenderStaffId:  "staff-a",
		SessionWebhook: testDingTalkWebhook,
		CreateAt:       time.Now().UnixMilli(), SessionWebhookExpiredTime: time.Now().Add(time.Hour).UnixMilli(), ConversationType: "1", Msgtype: "text",
		Text: chatbot.BotCallbackDataTextModel{Content: "状态"},
	}
	if _, err := router.handle(context.Background(), message); err != nil {
		t.Fatalf("handle private message: %v", err)
	}
	select {
	case got := <-commands:
		if got != "remote dingTalk status" {
			t.Fatalf("local command = %q, want status", got)
		}
	case <-time.After(time.Second):
		t.Fatal("local command was not sent")
	}
	select {
	case got := <-replies:
		if got != "OK 显示器亮屏，未锁屏" {
			t.Fatalf("reply = %q", got)
		}
	case <-time.After(time.Second):
		t.Fatal("private reply was not sent")
	}
	router.lastCommandAt = nil
	if _, err := router.handle(context.Background(), message); err != nil {
		t.Fatalf("duplicate handling: %v", err)
	}
	select {
	case got := <-replies:
		if !strings.Contains(got, "为避免重复操作未再次执行") {
			t.Fatalf("duplicate reply = %q", got)
		}
	case <-time.After(time.Second):
		t.Fatal("duplicate reply missing")
	}
}

func TestParseCommand(t *testing.T) {
	tests := []struct {
		name    string
		input   string
		command string
		reply   string
	}{
		{name: "status", input: "状态", command: "status"},
		{name: "group mention", input: "@ScreenGuard 状态", command: "status"},
		{name: "lock and sleep", input: "锁屏并熄屏", command: "lock_sleep"},
		{name: "english threshold", input: "threshold 10 minutes", command: "threshold 10"},
		{name: "chinese threshold", input: "阈值 8 分钟", command: "threshold 8"},
		{name: "help", input: "帮助", reply: "支持命令"},
		{name: "report help", input: "报告", reply: "日报"},
		{name: "daily report", input: "日报", command: "report daily"},
		{name: "weekly report", input: "周报", command: "report weekly"},
		{name: "monthly report", input: "月报", command: "report monthly"},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			command, reply, err := parseCommand(tt.input)
			if err != nil {
				t.Fatalf("parseCommand returned error: %v", err)
			}
			if command != tt.command {
				t.Fatalf("command = %q, want %q", command, tt.command)
			}
			if tt.reply != "" && len(reply) < len(tt.reply) {
				t.Fatalf("reply = %q, want it to contain %q", reply, tt.reply)
			}
		})
	}
}

func TestParseCommandRejectsUnknown(t *testing.T) {
	_, reply, err := parseCommand("关机")
	if err != nil {
		t.Fatalf("parseCommand returned error: %v", err)
	}
	if reply == "" {
		t.Fatal("expected an explanatory reply")
	}
}

func TestReadSecret(t *testing.T) {
	secret, err := readSecret(strings.NewReader("  secret-value\n"))
	if err != nil {
		t.Fatalf("readSecret returned error: %v", err)
	}
	if secret != "secret-value" {
		t.Fatalf("secret = %q", secret)
	}
}

func TestReadSecretRejectsEmptyInput(t *testing.T) {
	if _, err := readSecret(strings.NewReader("\n")); err == nil {
		t.Fatal("expected empty secret error")
	}
}

func TestReadLocalResponsePreservesReport(t *testing.T) {
	want := "日报 · 2026-09-24\n活跃时间：50 分钟\n熄屏操作：3 次；锁屏操作：3 次"
	got, err := readLocalResponse(strings.NewReader(want + "\n"))
	if err != nil {
		t.Fatalf("readLocalResponse: %v", err)
	}
	if got != want {
		t.Fatalf("response = %q, want %q", got, want)
	}
}

func TestReadLocalResponseRejectsOversizedBody(t *testing.T) {
	if _, err := readLocalResponse(strings.NewReader(strings.Repeat("x", 16*1024+1))); err == nil {
		t.Fatal("expected oversized response error")
	}
}

func TestTimedPauseAndAwayQueries(t *testing.T) {
	tests := map[string]string{
		"暂停 30 分钟": "pause for 30", "暂停30分钟": "pause for 30",
		"pause for 1440": "pause for 1440", "暂停到 14:00": "pause until 14:00",
		"PAUSE UNTIL 00:01": "pause until 00:01", "本次离开": "guard report", "上次离开": "guard last",
	}
	for input, expected := range tests {
		got, _, err := parseCommand(input)
		if err != nil || got != expected {
			t.Errorf("%q = %q, %v; want %q", input, got, err, expected)
		}
	}
	for _, input := range []string{"pause for 0", "pause for 1441", "暂停-1分钟", "pause until 24:00", "pause until 12:60", "pause until 1:02", "pause for 30; reboot", "pause until 12:00 && whoami"} {
		got, reply, _ := parseCommand(input)
		if got != "" || reply == "" {
			t.Errorf("invalid control accepted: %q = %q", input, got)
		}
	}
	for _, command := range []string{"pause", "resume", "pause for 30", "pause until 14:00"} {
		if isReadCommand(command) {
			t.Errorf("read-only allows %q", command)
		}
	}
	if !isReadCommand("guard report") || !isReadCommand("guard last") {
		t.Fatal("away reports must be read-only queries")
	}
}

func TestApplicationReportsAreExactReadOnlyQueries(t *testing.T) {
	for input, expected := range map[string]string{"应用日报": "apps daily", "应用周报": "apps weekly", "应用月报": "apps monthly", "APPS DAILY": "apps daily"} {
		command, _, err := parseCommand(input)
		if err != nil || command != expected || !isReadCommand(command) {
			t.Fatalf("%q = %q (%v), must be a read-only report", input, command, err)
		}
	}
	for _, input := range []string{"apps daily; whoami", "apps weekly --all", "应用日报 && reboot"} {
		command, _, _ := parseCommand(input)
		if command != "" {
			t.Fatalf("invalid query accepted: %q", command)
		}
	}
}

const testDingTalkWebhook = "https://oapi.dingtalk.com/robot/sendBySession?session=fixture"

func testDingTalkHTTPClient(server *httptest.Server) *http.Client {
	base, _ := url.Parse(server.URL)
	client := dingTalkHTTPClient()
	client.Transport = mockPlatformTransport{base, server.Client().Transport}
	return client
}
