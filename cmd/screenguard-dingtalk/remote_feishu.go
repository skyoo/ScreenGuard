package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"sync"
	"time"

	larkcore "github.com/larksuite/oapi-sdk-go/v3/core"
	"github.com/larksuite/oapi-sdk-go/v3/event/dispatcher"
	larkim "github.com/larksuite/oapi-sdk-go/v3/service/im/v1"
	larkws "github.com/larksuite/oapi-sdk-go/v3/ws"
)

// SDK logs can contain authenticated URLs or message bodies; never forward them.
type quietRemoteLogger struct{}

func (quietRemoteLogger) Debug(context.Context, ...interface{}) {}
func (quietRemoteLogger) Info(context.Context, ...interface{})  {}
func (quietRemoteLogger) Warn(context.Context, ...interface{})  {}
func (quietRemoteLogger) Error(context.Context, ...interface{}) {}

func feishuCommand(event *larkim.P2MessageReceiveV1, appID string) (privateCommand, bool) {
	if event == nil || event.EventV2Base == nil || event.EventV2Base.Header == nil || event.EventV2Base.Header.AppID != appID || event.Event == nil || event.Event.Message == nil || event.Event.Sender == nil {
		return privateCommand{}, false
	}
	m, sender := event.Event.Message, event.Event.Sender
	if m.ChatType == nil || *m.ChatType != "p2p" || m.MessageType == nil || *m.MessageType != "text" || m.Content == nil || m.MessageId == nil || *m.MessageId == "" || m.CreateTime == nil || sender.SenderType == nil || *sender.SenderType != "user" || sender.SenderId == nil || sender.SenderId.OpenId == nil {
		return privateCommand{}, false
	}
	stamp, err := strconv.ParseInt(*m.CreateTime, 10, 64)
	if err != nil || stamp <= 0 {
		return privateCommand{}, false
	}
	var content struct {
		Text string `json:"text"`
	}
	if json.Unmarshal([]byte(*m.Content), &content) != nil || content.Text == "" {
		return privateCommand{}, false
	}
	return privateCommand{ID: *m.MessageId, Actor: *sender.SenderId.OpenId, Text: content.Text, Date: time.UnixMilli(stamp), Private: true}, true
}

type feishuReplyClient struct {
	config  remoteConfiguration
	client  *http.Client
	mu      sync.Mutex
	token   string
	expires time.Time
}

func (f *feishuReplyClient) reply(ctx context.Context, messageID, message string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.token == "" || time.Now().After(f.expires) {
		var auth struct {
			Code   *int   `json:"code"`
			Token  string `json:"tenant_access_token"`
			Expire int    `json:"expire"`
		}
		err := postRemoteJSON(ctx, f.client, "https://open.feishu.cn/open-apis/auth/v3/tenant_access_token/internal", "",
			map[string]string{"app_id": f.config.AppID, "app_secret": f.config.Secret}, &auth)
		if err != nil || auth.Code == nil || *auth.Code != 0 || auth.Token == "" || auth.Expire <= 0 {
			return errors.New("feishu authentication failed")
		}
		f.token = auth.Token
		f.expires = time.Now().Add(time.Duration(auth.Expire)*time.Second - time.Minute)
	}
	for index, part := range splitRemoteReply(message, 3000) {
		content, _ := json.Marshal(map[string]string{"text": part})
		hash := sha256.Sum256([]byte(fmt.Sprintf("%s:%d", messageID, index)))
		var result struct {
			Code *int `json:"code"`
		}
		err := postRemoteJSON(ctx, f.client, "https://open.feishu.cn/open-apis/im/v1/messages/"+url.PathEscape(messageID)+"/reply", f.token,
			map[string]string{"msg_type": "text", "content": string(content), "uuid": hex.EncodeToString(hash[:16])}, &result)
		if err != nil || result.Code == nil || *result.Code != 0 {
			f.token = ""
			return errors.New("feishu reply failed")
		}
	}
	return nil
}

func receiveFeishu(ctx context.Context, cfg remoteConfiguration, router *remoteCommandRouter) error {
	var queue remoteQueue
	queue.start(ctx)
	replier := &feishuReplyClient{config: cfg, client: remoteHTTPClient()}
	handler := dispatcher.NewEventDispatcher("", "")
	handler.Config.Logger = quietRemoteLogger{}
	handler.OnP2MessageReceiveV1(func(_ context.Context, event *larkim.P2MessageReceiveV1) error {
		message, ok := feishuCommand(event, cfg.AppID)
		if !ok || !router.admit(message) {
			return nil
		}
		queue.add(func() {
			reply := router.processAdmitted(message, time.Now())
			if reply == "" {
				return
			}
			requestCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
			defer cancel()
			if replier.reply(requestCtx, message.ID, reply) != nil {
				emitHelperEvent("reply_failed")
			} else {
				emitHelperEvent("replied")
			}
		})
		return nil // Acknowledge within the platform's 3-second event deadline.
	})
	client := larkws.NewClient(cfg.AppID, cfg.Secret, larkws.WithEventHandler(handler),
		larkws.WithDomain("https://open.feishu.cn"), larkws.WithHttpClient(remoteHTTPClient()),
		larkws.WithLogger(quietRemoteLogger{}), larkws.WithLogLevel(larkcore.LogLevelError),
		larkws.WithAutoReconnect(false), larkws.WithOnReady(func() { fmt.Fprintln(os.Stdout, "READY") }))
	return client.Start(ctx)
}
