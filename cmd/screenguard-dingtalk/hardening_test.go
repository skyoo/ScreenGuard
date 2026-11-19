package main

import (
	"context"
	"fmt"
	"github.com/open-dingtalk/dingtalk-stream-sdk-go/chatbot"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestDingTalkRejectsStaleMissingFutureAndStartupQueuedControls(t *testing.T) {
	now := time.Now()
	for _, stamp := range []time.Time{now.Add(-25 * time.Hour), now.Add(-6 * time.Minute), now.Add(-time.Minute), now.Add(time.Minute), {}} {
		guard, _ := newReplayGuard("")
		calls := 0
		router := &commandRouter{allowed: map[string]struct{}{"owner": {}}, replay: guard, acceptAfter: now.Add(-10 * time.Second),
			call: func(string) (string, error) { calls++; return "OK", nil }}
		msg := &chatbot.BotCallbackDataModel{MsgId: "fixture", SenderStaffId: "owner", CreateAt: stamp.UnixMilli(),
			SessionWebhookExpiredTime: now.Add(time.Hour).UnixMilli(), SessionWebhook: testDingTalkWebhook,
			ConversationType: "1", Msgtype: "text", Text: chatbot.BotCallbackDataTextModel{Content: "暂停"}}
		router.handle(context.Background(), msg)
		if calls != 0 || len(guard.seen) != 0 {
			t.Fatal("stale callback reached command / replay admission")
		}
	}
}

func TestDingTalkFreshControlKeepsSourceAndExpiredWebhookCannotExecute(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, `{"errcode":0}`) }))
	defer server.Close()
	guard, _ := newReplayGuard("")
	calls := 0
	router := &commandRouter{allowed: map[string]struct{}{"owner": {}}, replay: guard, replyClient: testDingTalkHTTPClient(server), acceptAfter: time.Now().Add(-time.Minute),
		call: func(command string) (string, error) {
			if command != "remote dingTalk pause" {
				t.Fatal(command)
			}
			calls++
			return "OK", nil
		}}
	msg := &chatbot.BotCallbackDataModel{MsgId: "1", SenderStaffId: "owner", CreateAt: time.Now().UnixMilli(), SessionWebhookExpiredTime: time.Now().Add(time.Minute).UnixMilli(), SessionWebhook: testDingTalkWebhook, ConversationType: "1", Msgtype: "text", Text: chatbot.BotCallbackDataTextModel{Content: "暂停"}}
	router.handle(context.Background(), msg)
	if calls != 1 {
		t.Fatal("fresh control rejected")
	}
	router.lastCommandAt = nil
	msg.MsgId = "2"
	msg.SessionWebhookExpiredTime = time.Now().Add(-time.Second).UnixMilli()
	router.handle(context.Background(), msg)
	if calls != 1 {
		t.Fatal("expired webhook executed")
	}
}

func TestRemoteFloodIsSilentBeforeQueueAndDoesNotBlockAuthorizedActor(t *testing.T) {
	r, calls := testRemoteRouter(t, "telegram", false)
	now := time.Now()
	for i := 0; i < 2000; i++ {
		msg := privateCommand{ID: fmt.Sprint(i), Actor: fmt.Sprint("outsider", i), Private: true, Text: "lock", Date: now}
		if r.admit(msg) || r.process(msg, now) != "" {
			t.Fatal("unauthorized traffic admitted or generated reply")
		}
	}
	valid := privateCommand{ID: "valid", Actor: "123", Text: "状态", Private: true, Date: now}
	if r.process(valid, now) != "OK status" || *calls != 1 {
		t.Fatal("flood blocked authorized query")
	}
	for i := 0; i < 100; i++ {
		if r.process(valid, now) != "" {
			t.Fatal("rate-limited message generated reply")
		}
	}
	if len(r.router.lastCommandAt) > 2 {
		t.Fatal("unbounded unauthorized actor cache")
	}
}

func TestDingTalkRepliesRequireOfficialHTTPSAndNeverFollowRedirects(t *testing.T) {
	for _, endpoint := range []string{"http://oapi.dingtalk.com/robot/sendBySession?session=x", "https://oapi.dingtalk.com.evil.test/robot/sendBySession?session=x", strings.Replace(testDingTalkWebhook, "https://", "https://user@", 1), testDingTalkWebhook + "&next=x", testDingTalkWebhook + "#x", "http://127.0.0.1/"} {
		if validDingTalkReplyURL(endpoint) {
			t.Fatal("unsafe endpoint", endpoint)
		}
	}
	redirected := 0
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { redirected++ }))
	defer target.Close()
	first := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, target.URL, http.StatusTemporaryRedirect)
	}))
	defer first.Close()
	if err := replyTextWithClient(context.Background(), testDingTalkHTTPClient(first), testDingTalkWebhook, "fixture"); err == nil {
		t.Fatal("redirect accepted")
	}
	if redirected != 0 {
		t.Fatal("reply reached redirected endpoint")
	}
}
