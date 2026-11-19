package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestReadMessageInput(t *testing.T) {
	secret, message, err := readMessageInput(strings.NewReader("secret\n\"\\n日报 · 2026-09-22\"\n"))
	if err != nil || secret != "secret" || message != "\n日报 · 2026-09-22" {
		t.Fatalf("secret=%q message=%q err=%v", secret, message, err)
	}
	if _, _, err := readMessageInput(strings.NewReader("secret\n\"\"")); err == nil {
		t.Fatal("expected empty report error")
	}
}

func TestNotifyUsersSendsStatus(t *testing.T) {
	var content string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/accessToken") {
			_, _ = w.Write([]byte(`{"accessToken":"test-token"}`))
			return
		}
		var request struct {
			MsgParam string `json:"msgParam"`
		}
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Errorf("decode request: %v", err)
		}
		var message map[string]string
		if err := json.Unmarshal([]byte(request.MsgParam), &message); err != nil {
			t.Errorf("decode message: %v", err)
		}
		content = message["content"]
		_, _ = w.Write([]byte(`{"processQueryKey":"test"}`))
	}))
	defer server.Close()

	cfg := config{ClientID: "client-id", AllowedStaffID: []string{"staff-a"}}
	for _, event := range []string{"status", "security"} {
		if err := notifyUsers(context.Background(), server.Client(), server.URL, cfg, "secret",
			event, "状态变化：显示器已熄屏，已锁屏"); err != nil {
			t.Fatalf("notifyUsers: %v", err)
		}
		if !strings.Contains(content, "状态变化：显示器已熄屏，已锁屏") || !strings.Contains(content, "通知时间：") {
			t.Errorf("content = %q", content)
		}
	}
}

func TestLaunchNotificationMessage(t *testing.T) {
	message, err := notificationMessage("launch")
	if err != nil || !strings.Contains(message, "已启动") {
		t.Fatalf("message=%q err=%v", message, err)
	}
}

func TestHelperLifecycleNotificationMessages(t *testing.T) {
	stopped, err := notificationMessage("helper-stopped")
	if err != nil || !strings.Contains(stopped, "私信接收已中断") {
		t.Fatalf("stopped=%q err=%v", stopped, err)
	}
	recovered, err := notificationMessage("helper-recovered")
	if err != nil || !strings.Contains(recovered, "私信接收已恢复") {
		t.Fatalf("recovered=%q err=%v", recovered, err)
	}
}

func TestNotifyUsersSendsReport(t *testing.T) {
	var content string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/accessToken") {
			_, _ = w.Write([]byte(`{"accessToken":"test-token"}`))
			return
		}
		var request struct {
			MsgParam string `json:"msgParam"`
		}
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Errorf("decode request: %v", err)
		}
		var message map[string]string
		if err := json.Unmarshal([]byte(request.MsgParam), &message); err != nil {
			t.Errorf("decode message: %v", err)
		}
		content = message["content"]
		_, _ = w.Write([]byte(`{"processQueryKey":"test"}`))
	}))
	defer server.Close()
	cfg := config{ClientID: "client-id", AllowedStaffID: []string{"staff-a"}}
	if err := notifyUsers(context.Background(), server.Client(), server.URL, cfg, "secret", "report", "\n日报 · 2026-09-22\n活跃时间：21 分钟"); err != nil {
		t.Fatalf("notifyUsers: %v", err)
	}
	if !strings.Contains(content, "日报 · 2026-09-22") || !strings.Contains(content, "活跃时间：21 分钟") ||
		!strings.Contains(content, "通知时间：") {
		t.Errorf("content = %q", content)
	}
}

func TestLaunchDoesNotClaimStreamIsAlreadyConnected(t *testing.T) {
	message, err := notificationMessage("launch")
	if err != nil || !strings.Contains(message, "正在连接") || strings.Contains(message, "远程控制已恢复") {
		t.Fatalf("launch message prematurely claims connectivity: %q, %v", message, err)
	}
}

func TestNotificationEnvelopeKeepsTitleFirstAndHostOnOneLine(t *testing.T) {
	at := time.Date(2026, 11, 7, 1, 23, 0, 0, time.FixedZone("Asia/Shanghai", 8*3600))
	message := notificationEnvelope("My Mac\n伪造标题", "⚠️ SSH 认证失败\n来源：203.0.113.1\n账号：root", at)
	if !strings.HasPrefix(message, "⚠️ SSH 认证失败\n设备：My Mac 伪造标题") ||
		!strings.Contains(message, "来源：203.0.113.1\n账号：root") ||
		strings.Contains(message, "\n伪造标题") || !strings.Contains(message, "通知时间：2026-11-07 01:23:00 +08:00") {
		t.Fatalf("message = %q", message)
	}
}

func TestEveryLifecycleNotificationHasADeviceAndTimestamp(t *testing.T) {
	for _, event := range []string{"pause", "resume", "exit", "launch", "test", "helper-stopped", "helper-recovered"} {
		message, err := notificationMessage(event)
		if err != nil || !strings.Contains(message, "\n设备：") || !strings.Contains(message, "\n通知时间：") {
			t.Fatalf("%s notification lacks context: %q, %v", event, message, err)
		}
	}
}

func TestNotifyUsersSendsToWhitelist(t *testing.T) {
	var sent int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1.0/oauth2/accessToken":
			var request map[string]string
			if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
				t.Errorf("decode token request: %v", err)
			}
			if request["appKey"] != "client-id" || request["appSecret"] != "secret" {
				t.Errorf("unexpected token request: %#v", request)
			}
			_, _ = w.Write([]byte(`{"accessToken":"test-token","expireIn":7200}`))
		case "/v1.0/robot/oToMessages/batchSend":
			sent++
			if got := r.Header.Get("x-acs-dingtalk-access-token"); got != "test-token" {
				t.Errorf("access token = %q", got)
			}
			var request struct {
				RobotCode string   `json:"robotCode"`
				UserIDs   []string `json:"userIds"`
				MsgKey    string   `json:"msgKey"`
				MsgParam  string   `json:"msgParam"`
			}
			if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
				t.Errorf("decode message request: %v", err)
			}
			if request.RobotCode != "client-id" || request.MsgKey != "sampleText" ||
				len(request.UserIDs) != 2 || request.UserIDs[0] != "staff-a" || request.UserIDs[1] != "staff-b" {
				t.Errorf("unexpected message request: %#v", request)
			}
			var message map[string]string
			if err := json.Unmarshal([]byte(request.MsgParam), &message); err != nil {
				t.Errorf("decode msgParam: %v", err)
			}
			if !strings.Contains(message["content"], "即将退出") {
				t.Errorf("message = %q", message["content"])
			}
			_, _ = w.Write([]byte(`{"processQueryKey":"test"}`))
		default:
			t.Errorf("unexpected path %q", r.URL.Path)
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	cfg := config{ClientID: "client-id", AllowedStaffID: []string{" staff-a ", "staff-b", "staff-a", ""}}
	if err := notifyUsers(context.Background(), server.Client(), server.URL, cfg, "secret", "exit", ""); err != nil {
		t.Fatalf("notifyUsers: %v", err)
	}
	if sent != 1 {
		t.Fatalf("message requests = %d, want 1", sent)
	}
}

func TestNotifyUsersReportsRecipientFailure(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/accessToken") {
			_, _ = w.Write([]byte(`{"accessToken":"test-token"}`))
			return
		}
		_, _ = w.Write([]byte(`{"invalidStaffIdList":["bad-id"]}`))
	}))
	defer server.Close()

	cfg := config{ClientID: "client-id", AllowedStaffID: []string{"bad-id"}}
	if err := notifyUsers(context.Background(), server.Client(), server.URL, cfg, "secret", "pause", ""); err == nil {
		t.Fatal("expected invalid recipient error")
	}
}

func TestNotifyUsersRejectsUnknownEventBeforeNetwork(t *testing.T) {
	cfg := config{ClientID: "client-id", AllowedStaffID: []string{"staff-a"}}
	if err := notifyUsers(context.Background(), http.DefaultClient, "http://127.0.0.1:1", cfg, "secret", "shutdown", ""); err == nil {
		t.Fatal("expected unsupported event error")
	}
}
