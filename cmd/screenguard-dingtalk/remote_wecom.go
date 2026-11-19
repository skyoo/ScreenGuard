package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/gorilla/websocket"
)

// Wire format follows WecomTeam/aibot-node-sdk. Only text single chats are used.
type weComFrame struct {
	Command string `json:"cmd,omitempty"`
	Headers struct {
		RequestID string `json:"req_id"`
	} `json:"headers"`
	Body      json.RawMessage `json:"body,omitempty"`
	ErrorCode *int            `json:"errcode,omitempty"`
}

func weComCommand(frame weComFrame, botID string) (privateCommand, bool) {
	if frame.Command != "aibot_msg_callback" || frame.Headers.RequestID == "" {
		return privateCommand{}, false
	}
	var body struct {
		ID       string `json:"msgid"`
		BotID    string `json:"aibotid"`
		ChatType string `json:"chattype"`
		Type     string `json:"msgtype"`
		From     struct {
			UserID string `json:"userid"`
		} `json:"from"`
		Text struct {
			Content string `json:"content"`
		} `json:"text"`
		CreateTime json.Number `json:"create_time"`
	}
	if json.Unmarshal(frame.Body, &body) != nil || body.ID == "" || body.BotID != botID || body.ChatType != "single" || body.Type != "text" || body.From.UserID == "" || body.Text.Content == "" {
		return privateCommand{}, false
	}
	var date time.Time
	if body.CreateTime != "" {
		stamp, err := strconv.ParseInt(string(body.CreateTime), 10, 64)
		if err != nil || stamp <= 0 {
			return privateCommand{}, false
		}
		if stamp > 1_000_000_000_000 {
			date = time.UnixMilli(stamp)
		} else {
			date = time.Unix(stamp, 0)
		}
	}
	return privateCommand{ID: body.ID, Actor: body.From.UserID, Text: body.Text.Content, Date: date, Private: true}, true
}

type weComConnection struct {
	connection *websocket.Conn
	writeMu    sync.Mutex
	ackMu      sync.Mutex
	acks       map[string]chan bool
}

func (w *weComConnection) write(command, requestID string, body any) error {
	w.writeMu.Lock()
	defer w.writeMu.Unlock()
	w.connection.SetWriteDeadline(time.Now().Add(5 * time.Second))
	return w.connection.WriteJSON(map[string]any{"cmd": command, "headers": map[string]string{"req_id": requestID}, "body": body})
}

func (w *weComConnection) reply(ctx context.Context, requestID, message string) error {
	ack := make(chan bool, 1)
	w.ackMu.Lock()
	w.acks[requestID] = ack
	w.ackMu.Unlock()
	defer func() { w.ackMu.Lock(); delete(w.acks, requestID); w.ackMu.Unlock() }()
	// The protocol's stream response is finalized in one frame. Keep UTF-8 under 20 KiB.
	if len([]byte(message)) > 18_000 {
		runes := []rune(message)
		for len([]byte(string(runes))) > 17_500 {
			runes = runes[:len(runes)-1]
		}
		message = string(runes) + "\n（回复过长，后续内容省略，请在本机查看。）"
	}
	err := w.write("aibot_respond_msg", requestID, map[string]any{"msgtype": "stream", "stream": map[string]any{"id": uuid.NewString(), "finish": true, "content": message}})
	if err != nil {
		return err
	}
	select {
	case success := <-ack:
		if success {
			return nil
		}
		return errors.New("wecom reply rejected")
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(5 * time.Second):
		return errors.New("wecom reply timeout")
	}
}

func receiveWeCom(ctx context.Context, cfg remoteConfiguration, router *remoteCommandRouter) error {
	dialer := *websocket.DefaultDialer
	dialer.HandshakeTimeout = 10 * time.Second
	connection, response, err := dialer.DialContext(ctx, "wss://openws.work.weixin.qq.com", nil)
	if response != nil && response.Body != nil {
		response.Body.Close()
	}
	if err != nil {
		return errors.New("wecom connection failed")
	}
	return handleWeComConnection(ctx, cfg, router, connection)
}

func handleWeComConnection(ctx context.Context, cfg remoteConfiguration, router *remoteCommandRouter, connection *websocket.Conn) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer connection.Close()
	connection.SetReadLimit(128 * 1024)
	w := &weComConnection{connection: connection, acks: make(map[string]chan bool)}
	go func() { <-ctx.Done(); connection.Close() }()
	authID := "aibot_subscribe_" + uuid.NewString()
	if w.write("aibot_subscribe", authID, map[string]string{"bot_id": cfg.AppID, "secret": cfg.Secret}) != nil {
		return errors.New("wecom auth failed")
	}
	connection.SetReadDeadline(time.Now().Add(10 * time.Second))
	var auth weComFrame
	if connection.ReadJSON(&auth) != nil || auth.Headers.RequestID != authID || auth.ErrorCode == nil || *auth.ErrorCode != 0 {
		return errors.New("wecom auth rejected")
	}
	fmt.Fprintln(os.Stdout, "READY")
	var queue remoteQueue
	queue.start(ctx)
	go func() {
		ticker := time.NewTicker(25 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if w.write("ping", "ping_"+uuid.NewString(), nil) != nil {
					cancel()
					return
				}
			}
		}
	}()
	for ctx.Err() == nil {
		connection.SetReadDeadline(time.Now().Add(75 * time.Second))
		var frame weComFrame
		if connection.ReadJSON(&frame) != nil {
			return errors.New("wecom receive failed")
		}
		if frame.Command == "" && strings.HasPrefix(frame.Headers.RequestID, "ping_") {
			if frame.ErrorCode == nil || *frame.ErrorCode != 0 {
				return errors.New("wecom heartbeat rejected")
			}
			continue
		}
		w.ackMu.Lock()
		ack := w.acks[frame.Headers.RequestID]
		w.ackMu.Unlock()
		if ack != nil && frame.Command == "" {
			select {
			case ack <- frame.ErrorCode != nil && *frame.ErrorCode == 0:
			default:
			}
			continue
		}
		if frame.Command == "aibot_event_callback" { // A newer client can invalidate this connection.
			var event struct {
				Event struct {
					Type string `json:"eventtype"`
				} `json:"event"`
			}
			_ = json.Unmarshal(frame.Body, &event)
			if event.Event.Type == "disconnected_event" {
				return errors.New("wecom connection replaced")
			}
		}
		message, valid := weComCommand(frame, cfg.AppID)
		if !valid || !router.admit(message) {
			continue
		}
		requestID := frame.Headers.RequestID
		queue.add(func() {
			reply := router.processAdmitted(message, time.Now())
			if reply == "" {
				return
			}
			if w.reply(ctx, requestID, reply) != nil {
				emitHelperEvent("reply_failed")
			} else {
				emitHelperEvent("replied")
			}
		})
	}
	return ctx.Err()
}
