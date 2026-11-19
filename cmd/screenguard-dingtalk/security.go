package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// Persist message hashes before executing commands, including across helper restarts.
type replayGuard struct {
	mu   sync.Mutex
	path string
	seen map[string]time.Time
}

func newReplayGuard(path string) (*replayGuard, error) {
	guard := &replayGuard{path: path, seen: make(map[string]time.Time)}
	if path == "" {
		return guard, nil
	}
	data, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return guard, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, &guard.seen); err != nil {
		return nil, err
	}
	if guard.seen == nil {
		guard.seen = make(map[string]time.Time)
	}
	return guard, nil
}

func (g *replayGuard) remember(messageID string, now time.Time) (bool, error) {
	if messageID == "" {
		return false, errors.New("missing message id")
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	for key, expiry := range g.seen {
		if !expiry.After(now) {
			delete(g.seen, key)
		}
	}
	hash := sha256.Sum256([]byte(messageID))
	key := hex.EncodeToString(hash[:])
	if _, exists := g.seen[key]; exists {
		return true, nil
	}
	if len(g.seen) >= 10000 {
		return false, errors.New("replay cache full")
	}
	g.seen[key] = now.Add(24 * time.Hour)
	if g.path != "" {
		if err := g.save(); err != nil {
			delete(g.seen, key)
			return false, err
		}
	}
	return false, nil
}

func (g *replayGuard) save() error {
	data, err := json.Marshal(g.seen)
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(g.path), ".replay-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(data); err != nil {
		file.Close()
		return err
	}
	if err := file.Sync(); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), g.path)
}

func isReadCommand(command string) bool {
	switch command {
	case "devices", "apps daily", "apps weekly", "apps monthly", "guard report", "guard last", "status", "report daily", "report weekly", "report monthly", "audit", "security", "security events", "security logins", "security local-logins", "security connections":
		return true
	default:
		return false
	}
}

func messageIsFresh(sent, started, now time.Time) bool {
	return !sent.IsZero() && !sent.Before(started) && now.Sub(sent) <= 5*time.Minute && !sent.After(now.Add(30*time.Second))
}
