package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

func notifyUsers(ctx context.Context, httpClient *http.Client, apiBase string, cfg config, secret, event, messageText string) error {
	message := ""
	if event == "report" || event == "status" || event == "security" {
		if strings.TrimSpace(messageText) == "" {
			return errors.New("notification message is empty")
		}
		host, err := os.Hostname()
		if err != nil || host == "" {
			host = "Mac"
		}
		message = notificationEnvelope(host, messageText, time.Now())
	} else {
		var err error
		message, err = notificationMessage(event)
		if err != nil {
			return err
		}
	}
	staffIDs := uniqueStaffIDs(cfg.AllowedStaffID)
	if len(staffIDs) == 0 {
		return errors.New("no notification recipients configured")
	}

	var token struct {
		AccessToken string `json:"accessToken"`
	}
	err := postDingTalkJSON(ctx, httpClient, apiBase+"/v1.0/oauth2/accessToken", "", map[string]string{
		"appKey": cfg.ClientID, "appSecret": secret,
	}, &token)
	if err != nil {
		return fmt.Errorf("get access token: %w", err)
	}
	if token.AccessToken == "" {
		return errors.New("get access token: empty token")
	}

	msgParam, err := json.Marshal(map[string]string{"content": message})
	if err != nil {
		return err
	}
	for start := 0; start < len(staffIDs); start += 100 {
		end := start + 100
		if end > len(staffIDs) {
			end = len(staffIDs)
		}
		var response struct {
			InvalidStaffIDList        []string `json:"invalidStaffIdList"`
			FlowControlledStaffIDList []string `json:"flowControlledStaffIdList"`
		}
		err = postDingTalkJSON(ctx, httpClient, apiBase+"/v1.0/robot/oToMessages/batchSend", token.AccessToken, map[string]any{
			"robotCode": cfg.ClientID,
			"userIds":   staffIDs[start:end],
			"msgKey":    "sampleText",
			"msgParam":  string(msgParam),
		}, &response)
		if err != nil {
			return fmt.Errorf("send robot message: %w", err)
		}
		if len(response.InvalidStaffIDList) > 0 || len(response.FlowControlledStaffIDList) > 0 {
			return errors.New("some recipients were invalid or rate limited")
		}
	}
	return nil
}

func readMessageInput(reader io.Reader) (string, string, error) {
	data, err := io.ReadAll(io.LimitReader(reader, 16*1024+1))
	if err != nil {
		return "", "", err
	}
	if len(data) > 16*1024 {
		return "", "", errors.New("notification input is too large")
	}
	secretLine, messageLine, found := bytes.Cut(data, []byte{10})
	if !found {
		return "", "", errors.New("notification message is missing")
	}
	secret := strings.TrimSpace(string(secretLine))
	if secret == "" {
		return "", "", errors.New("empty secret")
	}
	var message string
	if err := json.Unmarshal(bytes.TrimSpace(messageLine), &message); err != nil {
		return "", "", fmt.Errorf("decode notification message: %w", err)
	}
	if strings.TrimSpace(message) == "" {
		return "", "", errors.New("notification message is empty")
	}
	return secret, message, nil
}

func notificationMessage(event string) (string, error) {
	host, err := os.Hostname()
	if err != nil || host == "" {
		host = "Mac"
	}
	body, err := lifecycleNotificationBody(event)
	if err != nil {
		return "", err
	}
	return notificationEnvelope(host, body, time.Now()), nil
}

func notificationEnvelope(host, body string, at time.Time) string {
	host = strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return ' '
		}
		return r
	}, host)
	if len([]rune(host)) > 100 {
		host = string([]rune(host)[:100])
	}
	title, rest, _ := strings.Cut(strings.TrimSpace(body), "\n")
	message := title + "\n设备：" + host + "\n通知时间：" + at.Format("2006-01-02 15:04:05 -07:00")
	if rest = strings.TrimSpace(rest); rest != "" {
		message += "\n\n" + rest
	}
	return message + "\n\n— ScreenGuard"
}

func lifecycleNotificationBody(event string) (string, error) {
	var title, detail string
	switch event {
	case "pause":
		title = "⏸ 自动控制已暂停"
		detail = "自动熄屏/锁屏：已暂停\n系统安全监测：继续运行\n远程命令：不受暂停开关影响"
	case "resume":
		title = "▶️ 自动控制已恢复"
		detail = "自动熄屏/锁屏：已恢复\n执行策略：以本机设置为准"
	case "exit":
		title = "⚪ ScreenGuard 即将退出"
		detail = "影响：系统安全监测和远程命令即将停止\n恢复方式：重新运行 ScreenGuard"
	case "launch":
		title = "🟢 ScreenGuard 已启动"
		detail = "本机监控：已启动\n远程命令：正在连接，以连接状态为准\n查询：连接就绪后发送“状态”或“安全”"
	case "test":
		title = "🧪 主动通知测试"
		detail = "用途：验证机器人主动通知通道\n收到此消息表示当前账号可以接收主动通知"
	case "helper-stopped":
		title = "⚠️ 钉钉私信接收已中断"
		detail = "远程命令：暂不可用\n处理：正在自动重连\n本机监控：继续运行"
	case "helper-recovered":
		title = "🟢 钉钉私信接收已恢复"
		detail = "远程命令：可用\n查询：发送“状态”或“安全”"
	default:
		return "", fmt.Errorf("unsupported notification event %q", event)
	}
	return title + "\n\n" + detail, nil
}

func uniqueStaffIDs(ids []string) []string {
	result := make([]string, 0, len(ids))
	seen := make(map[string]struct{}, len(ids))
	for _, id := range ids {
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		if _, exists := seen[id]; exists {
			continue
		}
		seen[id] = struct{}{}
		result = append(result, id)
	}
	return result
}

func postDingTalkJSON(ctx context.Context, httpClient *http.Client, endpoint, token string, body, result any) error {
	data, err := json.Marshal(body)
	if err != nil {
		return err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(data))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/json")
	if token != "" {
		request.Header.Set("x-acs-dingtalk-access-token", token)
	}

	response, err := httpClient.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	responseData, err := io.ReadAll(io.LimitReader(response.Body, 64*1024))
	if err != nil {
		return err
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		var failure struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		}
		_ = json.Unmarshal(responseData, &failure)
		if failure.Code != "" {
			return fmt.Errorf("HTTP %d: %s", response.StatusCode, failure.Code)
		}
		return fmt.Errorf("HTTP %d", response.StatusCode)
	}
	return json.Unmarshal(responseData, result)
}
