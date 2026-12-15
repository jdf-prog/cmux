package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Hook events that could not be delivered while the SSH relay was down wait in
// ~/.cmux/hook-spool/<relay port>/<surface>/, one private file per event, and
// are sent again in order once the relay is back. The spool is bounded: what
// falls out of it is counted and reported, never silently forgotten.
const (
	hookSpoolMaximumEvents = 64
	hookSpoolMaximumAge    = 24 * time.Hour
	// How long `claude-hook replay` waits for the app to call the workspace
	// connected. Delivered earlier, a status would be cleared by the connect.
	hookReplayConnectWait = 45 * time.Second
	hookReplayPoll        = 500 * time.Millisecond
	hookReplayTimeBudget  = 2 * time.Minute
)

var hookSpoolSurfacePattern = regexp.MustCompile(`^[A-Za-z0-9-]{1,64}$`)

type hookSpoolEvent struct {
	Params map[string]any `json:"params"`
	// Uncertain marks an event that was written to the relay without an
	// answer: the app may already have it and has to check.
	Uncertain bool `json:"uncertain,omitempty"`
}

// hookDeliveryOutcome says what a failed delivery means for the event.
type hookDeliveryOutcome int

const (
	hookDelivered hookDeliveryOutcome = iota
	hookNotDelivered
	hookDeliveryUncertain
	hookRejected
)

func classifyHookDelivery(err error) hookDeliveryOutcome {
	if err == nil {
		return hookDelivered
	}
	var server *relayServerError
	if errors.As(err, &server) {
		switch server.code {
		// The app is reachable but not ready: its queue is full, or the
		// reconnecting workspace has not taken over the new connection yet.
		case "queue_full", "remote_relay_workspace_denied", "remote_relay_authentication_failed":
			return hookNotDelivered
		}
		return hookRejected
	}
	var unanswered *relayUnansweredError
	if errors.As(err, &unanswered) {
		return hookDeliveryUncertain
	}
	return hookNotDelivered
}

// hookSpoolRelayDir is the spool for one relay port, or "" when the address is
// not an SSH relay.
func hookSpoolRelayDir(socketPath string) string {
	if strings.HasPrefix(socketPath, "/") {
		return ""
	}
	_, port, err := net.SplitHostPort(socketPath)
	if err != nil {
		return ""
	}
	if number, err := strconv.Atoi(port); err != nil || number <= 0 {
		return ""
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, ".cmux", "hook-spool", port)
}

func hookSpoolDir(socketPath string, params map[string]any) string {
	surface, _ := params["surface_id"].(string)
	relayDir := hookSpoolRelayDir(socketPath)
	if relayDir == "" || !hookSpoolSurfacePattern.MatchString(surface) {
		return ""
	}
	return filepath.Join(relayDir, surface)
}

func hookSpoolFiles(dir string) []string {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var names []string
	for _, entry := range entries {
		if strings.HasSuffix(entry.Name(), ".json") {
			names = append(names, entry.Name())
		}
	}
	sort.Strings(names)
	return names
}

func writeHookSpoolEvent(dir string, event hookSpoolEvent) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	return writeHookSpoolFile(filepath.Join(dir, fmt.Sprintf("%020d-%s.json", time.Now().UnixNano(), randomHex(4))), event)
}

func writeHookSpoolFile(path string, event hookSpoolEvent) error {
	data, err := json.Marshal(event)
	if err != nil {
		return err
	}
	temporary := path + ".tmp"
	if err := os.WriteFile(temporary, data, 0o600); err != nil {
		return err
	}
	return os.Rename(temporary, path)
}

// deliverClaudeHook sends one event now, or keeps it for later. When older
// events are waiting it joins the end of the line so order is preserved.
func deliverClaudeHook(socketPath string, params map[string]any, refreshAddr func() string, deadline time.Time) {
	dir := hookSpoolDir(socketPath, params)
	if dir != "" && len(hookSpoolFiles(dir)) > 0 {
		if err := writeHookSpoolEvent(dir, hookSpoolEvent{Params: params}); err == nil {
			drainHookSpool(socketPath, dir, refreshAddr, deadline)
			return
		}
	}
	_, err := socketRoundTripV2Until(socketPath, "agent.hook.enqueue", params, refreshAddr, deadline)
	outcome := classifyHookDelivery(err)
	if outcome == hookDelivered {
		return
	}
	if outcome != hookRejected && dir != "" {
		event := hookSpoolEvent{Params: params, Uncertain: outcome == hookDeliveryUncertain}
		if spoolErr := writeHookSpoolEvent(dir, event); spoolErr == nil {
			logClaudeHookDrop("%v: relay %s did not accept the event: %v (kept for replay)", params["subcommand"], socketPath, err)
			pruneHookSpoolIfIdle(dir)
			return
		}
	}
	logClaudeHookDrop("%v: relay %s did not accept the event: %v", params["subcommand"], socketPath, err)
}

// drainHookSpool sends the waiting events of one surface in order and reports
// whether none are left. One process drains at a time; it lists again after
// each event, so events added meanwhile are included.
func drainHookSpool(socketPath, dir string, refreshAddr func() string, deadline time.Time) bool {
	unlock, ok := lockHookSpool(dir, deadline)
	if !ok {
		return false
	}
	defer unlock()
	for time.Now().Before(deadline) {
		pruneHookSpoolLocked(dir)
		names := hookSpoolFiles(dir)
		if len(names) == 0 {
			return true
		}
		path := filepath.Join(dir, names[0])
		var event hookSpoolEvent
		data, err := os.ReadFile(path)
		if err != nil || json.Unmarshal(data, &event) != nil || event.Params == nil {
			addHookSpoolMissed(dir, 1)
			if os.Remove(path) != nil {
				return false
			}
			continue
		}
		// A prompt for attention that something already followed is over;
		// showing it now would ask the person about a past moment.
		if subcommand, _ := event.Params["subcommand"].(string); len(names) > 1 &&
			(subcommand == "notification" || subcommand == "pre-tool-use") {
			if os.Remove(path) != nil {
				return false
			}
			continue
		}
		params := make(map[string]any, len(event.Params)+3)
		for key, value := range event.Params {
			params[key] = value
		}
		params["replayed"] = true
		if event.Uncertain {
			params["uncertain"] = true
		}
		missed := readHookSpoolMissed(dir)
		if missed > 0 {
			params["missed_before"] = missed
		}
		_, err = socketRoundTripV2Until(socketPath, "agent.hook.enqueue", params, refreshAddr, deadline)
		switch classifyHookDelivery(err) {
		case hookDelivered:
			_ = os.Remove(filepath.Join(dir, "missed"))
		case hookRejected:
			logClaudeHookDrop("%v: relay %s refused a kept event: %v", params["subcommand"], socketPath, err)
		case hookDeliveryUncertain:
			event.Uncertain = true
			_ = writeHookSpoolFile(path, event)
			return false
		case hookNotDelivered:
			return false
		}
		if os.Remove(path) != nil {
			return false
		}
	}
	return false
}

func lockHookSpool(dir string, deadline time.Time) (func(), bool) {
	file, err := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, false
	}
	for {
		if err := syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err == nil {
			return func() { file.Close() }, true
		}
		if !time.Now().Add(20 * time.Millisecond).Before(deadline) {
			file.Close()
			return nil, false
		}
		time.Sleep(20 * time.Millisecond)
	}
}

// pruneHookSpoolIfIdle keeps the spool bounded while the relay stays down. A
// running drain prunes for itself.
func pruneHookSpoolIfIdle(dir string) {
	if unlock, ok := lockHookSpool(dir, time.Now()); ok {
		pruneHookSpoolLocked(dir)
		unlock()
	}
}

func pruneHookSpoolLocked(dir string) {
	names := hookSpoolFiles(dir)
	cutoff := fmt.Sprintf("%020d", time.Now().Add(-hookSpoolMaximumAge).UnixNano())
	dropped := 0
	for index, name := range names {
		if len(names)-index <= hookSpoolMaximumEvents && name >= cutoff {
			break
		}
		if os.Remove(filepath.Join(dir, name)) == nil {
			dropped++
		}
	}
	addHookSpoolMissed(dir, dropped)
}

func readHookSpoolMissed(dir string) int {
	data, err := os.ReadFile(filepath.Join(dir, "missed"))
	if err != nil {
		return 0
	}
	count, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || count < 0 {
		return 0
	}
	return count
}

func addHookSpoolMissed(dir string, count int) {
	if count > 0 {
		total := min(readHookSpoolMissed(dir)+count, 1_000_000)
		_ = os.WriteFile(filepath.Join(dir, "missed"), []byte(strconv.Itoa(total)), 0o600)
	}
}

// runClaudeHookReplay implements `cmux claude-hook replay`. The app starts it
// once after each reconnect; it exits when nothing is waiting.
func runClaudeHookReplay(socketPath string) int {
	relayDir := hookSpoolRelayDir(socketPath)
	if relayDir == "" {
		return 0
	}
	entries, err := os.ReadDir(relayDir)
	if err != nil {
		return 0
	}
	deadline := time.Now().Add(hookReplayTimeBudget)
	connectDeadline := time.Now().Add(hookReplayConnectWait)
	for _, entry := range entries {
		if !entry.IsDir() || !hookSpoolSurfacePattern.MatchString(entry.Name()) {
			continue
		}
		dir := filepath.Join(relayDir, entry.Name())
		names := hookSpoolFiles(dir)
		if len(names) == 0 {
			continue
		}
		var event hookSpoolEvent
		if data, err := os.ReadFile(filepath.Join(dir, names[len(names)-1])); err == nil {
			_ = json.Unmarshal(data, &event)
		}
		workspace, _ := event.Params["workspace_id"].(string)
		if workspace != "" && !waitForHookWorkspace(socketPath, workspace, connectDeadline) {
			continue
		}
		drainHookSpool(socketPath, dir, nil, deadline)
	}
	return 0
}

// waitForHookWorkspace reports whether the app calls the workspace connected
// before the deadline.
func waitForHookWorkspace(socketPath, workspaceID string, deadline time.Time) bool {
	for {
		attempt := time.Now().Add(2 * time.Second)
		result, err := socketRoundTripV2Until(socketPath, "workspace.remote.status",
			map[string]any{"workspace_id": workspaceID}, nil, attempt)
		if err == nil {
			var status struct {
				Remote struct {
					Connected bool `json:"connected"`
				} `json:"remote"`
			}
			if json.Unmarshal([]byte(result), &status) == nil && status.Remote.Connected {
				return true
			}
		} else if classifyHookDelivery(err) == hookRejected {
			// A workspace this relay does not own never becomes ready, and
			// the relay refuses its events the same way, which clears them.
			return true
		}
		if !time.Now().Add(hookReplayPoll).Before(deadline) {
			return false
		}
		time.Sleep(hookReplayPoll)
	}
}
