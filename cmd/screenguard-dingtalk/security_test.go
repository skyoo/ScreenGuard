package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/open-dingtalk/dingtalk-stream-sdk-go/chatbot"
)

func TestReplayPersistsHashesAcrossRestarts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "replay.json")
	guard, err := newReplayGuard(path)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	if duplicate, err := guard.remember("private-message-id", now); duplicate || err != nil {
		t.Fatalf("first admission: duplicate=%v err=%v", duplicate, err)
	}
	reloaded, err := newReplayGuard(path)
	if err != nil {
		t.Fatal(err)
	}
	if duplicate, err := reloaded.remember("private-message-id", now); !duplicate || err != nil {
		t.Fatalf("after restart: duplicate=%v err=%v", duplicate, err)
	}
	data, _ := os.ReadFile(path)
	if strings.Contains(string(data), "private-message-id") {
		t.Fatal("raw message ID persisted")
	}
	info, _ := os.Stat(path)
	if info.Mode().Perm() != 0600 {
		t.Fatalf("mode = %v", info.Mode())
	}
	if duplicate, err := reloaded.remember("private-message-id", now.Add(25*time.Hour)); duplicate || err != nil {
		t.Fatalf("expired message: duplicate=%v err=%v", duplicate, err)
	}
}

func TestReplayAdmitsConcurrentMessageOnlyOnce(t *testing.T) {
	guard, _ := newReplayGuard("")
	var group sync.WaitGroup
	results := make(chan bool, 10)
	for i := 0; i < 10; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			duplicate, err := guard.remember("same-message", time.Now())
			results <- !duplicate && err == nil
		}()
	}
	group.Wait()
	close(results)
	admitted := 0
	for result := range results {
		if result {
			admitted++
		}
	}
	if admitted != 1 {
		t.Fatalf("admitted %d times", admitted)
	}
}

func TestReplayFailsWhenPersistenceFails(t *testing.T) {
	guard, _ := newReplayGuard(filepath.Join(t.TempDir(), "missing", "replay.json"))
	if _, err := guard.remember("message", time.Now()); err == nil {
		t.Fatal("expected persistence error")
	}
	if _, err := guard.remember("", time.Now()); err == nil {
		t.Fatal("expected missing ID error")
	}
}

func TestRateLimitIsPerActor(t *testing.T) {
	router := &commandRouter{}
	if !router.allowCommand("actor-a") || router.allowCommand("actor-a") || !router.allowCommand("actor-b") {
		t.Fatal("rate limit must reject immediate repeat and allow another actor")
	}
	router.lastCommandAt["actor-a"] = time.Now().Add(-3 * time.Second)
	if !router.allowCommand("actor-a") {
		t.Fatal("expired rate limit still active")
	}
}

func TestActorMaskAndThresholdValidation(t *testing.T) {
	if maskStaffID("abcdefgh") != "ab***gh" || maskStaffID("abcd") != "***" {
		t.Fatal("actor mask leaks too much")
	}
	for _, input := range []string{"阈值 0", "threshold 121", "threshold 999"} {
		command, reply, _ := parseCommand(input)
		if command != "" || reply == "" {
			t.Fatalf("invalid threshold accepted: %s", input)
		}
	}
	if command, _, _ := parseCommand("审计"); command != "audit" {
		t.Fatal("audit command missing")
	}
}

func TestBlockedCommandsNeverReachLocalApp(t *testing.T) {
	for _, scenario := range []struct {
		name, actor, content, expected string
		readOnly                       bool
	}{
		{"unauthorized", "outsider", "锁屏", "", false},
		{"read only", "staff-a", "锁屏", "只读模式", true},
		{"read only cannot arm", "staff-a", "布防", "只读模式", true},
		{"read only cannot disarm", "staff-a", "撤防", "只读模式", true},
	} {
		t.Run(scenario.name, func(t *testing.T) {
			var reply string
			webhook := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var payload struct {
					Text struct {
						Content string `json:"content"`
					} `json:"text"`
				}
				_ = json.NewDecoder(r.Body).Decode(&payload)
				reply = payload.Text.Content
				_, _ = w.Write([]byte(`{"errcode":0}`))
			}))
			defer webhook.Close()
			guard, _ := newReplayGuard("")
			router := &commandRouter{socketPath: "/nonexistent", allowed: map[string]struct{}{"staff-a": {}},
				replay: guard, readOnly: scenario.readOnly, replyClient: testDingTalkHTTPClient(webhook)}
			_, err := router.handle(context.Background(), &chatbot.BotCallbackDataModel{
				MsgId: "message", SenderStaffId: scenario.actor, SessionWebhook: testDingTalkWebhook,
				CreateAt: time.Now().UnixMilli(), SessionWebhookExpiredTime: time.Now().Add(time.Hour).UnixMilli(), ConversationType: "1", Msgtype: "text",
				Text: chatbot.BotCallbackDataTextModel{Content: scenario.content},
			})
			if err != nil || !strings.Contains(reply, scenario.expected) {
				t.Fatalf("reply=%q err=%v", reply, err)
			}
		})
	}
	if !isReadCommand("audit") || isReadCommand("threshold 5") {
		t.Fatal("incorrect read-only policy")
	}
}

func TestSystemSecurityCommandsAndReadOnlyPolicy(t *testing.T) {
	for input, expected := range map[string]string{
		"安全": "security", "系统安全": "security", "安全记录": "security events",
		"登录尝试": "security logins",
		"界面登录": "security local-logins", "本机登录": "security local-logins",
		"SSH连接": "security connections", "连接时长": "security connections",
		"SECURITY LOCAL-LOGINS": "security local-logins", "SECURITY CONNECTIONS": "security connections",
		"布防": "guard arm", "撤防": "guard disarm",
	} {
		command, reply, err := parseCommand(input)
		if err != nil || reply != "" || command != expected {
			t.Fatalf("%q: command=%q reply=%q err=%v", input, command, reply, err)
		}
	}
	if !isReadCommand("security") || !isReadCommand("security events") || !isReadCommand("security logins") ||
		!isReadCommand("security local-logins") || !isReadCommand("security connections") ||
		isReadCommand("guard arm") || isReadCommand("guard disarm") {
		t.Fatal("system security command policy is incorrect")
	}
}

func TestReplyRejectsAPIErrorWithoutLeakingResponse(t *testing.T) {
	for _, response := range []string{`{"errcode":123,"errmsg":"private-message-secret"}`, `{}`, `invalid`} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_, _ = w.Write([]byte(response))
		}))
		err := replyTextWithClient(context.Background(), testDingTalkHTTPClient(server), testDingTalkWebhook, "status")
		server.Close()
		if err == nil || strings.Contains(err.Error(), "private-message-secret") {
			t.Fatalf("error = %v", err)
		}
	}
}
