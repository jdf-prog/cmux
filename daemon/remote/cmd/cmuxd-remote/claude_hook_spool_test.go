package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

const (
	spoolTestWorkspace = "11111111-1111-4111-8111-111111111111"
	spoolTestSurface   = "22222222-2222-4222-8222-222222222222"
	spoolTestRelayID   = "relay-test"
	spoolTestToken     = "00112233445566778899aabbccddeeff"
)

// hookTestRelay is an authenticated relay whose answers a test controls. An
// empty answer closes the connection without one.
type hookTestRelay struct {
	addr     string
	mu       sync.Mutex
	requests []map[string]any
	answer   func(req map[string]any) string
}

func (r *hookTestRelay) setAnswer(answer func(map[string]any) string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.answer = answer
}

// hooks lists the received hook events as "subcommand/session_id".
func (r *hookTestRelay) hooks() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var result []string
	for _, req := range r.requests {
		if req["method"] != "agent.hook.enqueue" {
			continue
		}
		p := req["params"].(map[string]any)
		var payload map[string]any
		_ = json.Unmarshal([]byte(p["payload"].(string)), &payload)
		result = append(result, fmt.Sprintf("%v/%v", p["subcommand"], payload["session_id"]))
	}
	return result
}

func (r *hookTestRelay) lastParams() map[string]any {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.requests[len(r.requests)-1]["params"].(map[string]any)
}

func answerOK(map[string]any) string { return `{"ok":true,"result":{"queued":true}}` }

func answerError(code string) func(map[string]any) string {
	return func(map[string]any) string {
		return fmt.Sprintf(`{"ok":false,"error":{"code":%q,"message":"test"}}`, code)
	}
}

func startHookTestRelay(t *testing.T) *hookTestRelay {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("CMUX_RELAY_ID", spoolTestRelayID)
	t.Setenv("CMUX_RELAY_TOKEN", spoolTestToken)
	t.Setenv("CMUX_WORKSPACE_ID", spoolTestWorkspace)
	t.Setenv("CMUX_SURFACE_ID", spoolTestSurface)
	t.Setenv("CMUX_CLAUDE_HOOKS_DISABLED", "")
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	relay := &hookTestRelay{addr: listener.Addr().String(), answer: answerOK}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer conn.Close()
				reader := bufio.NewReader(conn)
				if !serveMockRelayHandshake(conn, reader, spoolTestRelayID, mustHex(t, spoolTestToken)) {
					return
				}
				line, err := reader.ReadBytes('\n')
				if err != nil {
					return
				}
				var req map[string]any
				if json.Unmarshal(line, &req) != nil {
					return
				}
				relay.mu.Lock()
				relay.requests = append(relay.requests, req)
				response := relay.answer(req)
				relay.mu.Unlock()
				if response != "" {
					fmt.Fprintln(conn, response)
				}
			}()
		}
	}()
	return relay
}

func runSpoolTestHook(t *testing.T, addr, subcommand, session string) {
	t.Helper()
	var stdout strings.Builder
	input := strings.NewReader(fmt.Sprintf(`{"session_id":%q}`, session))
	if code := runClaudeHookRelay(addr, []string{subcommand}, nil, input, &stdout); code != 0 || strings.TrimSpace(stdout.String()) != "{}" {
		t.Fatalf("hook exit %d stdout %q", code, stdout.String())
	}
}

func spoolTestDir(addr string) string {
	return hookSpoolDir(addr, map[string]any{"surface_id": spoolTestSurface})
}

func expectHooks(t *testing.T, relay *hookTestRelay, want ...string) {
	t.Helper()
	if got := relay.hooks(); strings.Join(got, " ") != strings.Join(want, " ") {
		t.Fatalf("delivered %v, want %v", got, want)
	}
}

// answerConnected answers the status question as a connected workspace.
func answerConnected(map[string]any) string {
	return `{"ok":true,"result":{"remote":{"connected":true}}}`
}

// TestHookSpoolReplaysInOrderAfterReconnect drops the relay, records a turn, and replays it once.
func TestHookSpoolReplaysInOrderAfterReconnect(t *testing.T) {
	relay := startHookTestRelay(t)
	relay.setAnswer(answerError("remote_relay_workspace_denied"))
	runSpoolTestHook(t, relay.addr, "prompt-submit", "a")
	runSpoolTestHook(t, relay.addr, "notification", "a")
	runSpoolTestHook(t, relay.addr, "stop", "a")
	if count := len(hookSpoolFiles(spoolTestDir(relay.addr))); count != 3 {
		t.Fatalf("kept %d events, want 3", count)
	}

	relay.mu.Lock()
	relay.requests = nil
	relay.mu.Unlock()
	relay.setAnswer(answerConnected)
	runClaudeHookReplay(relay.addr)
	// The question was followed by the end of the turn, so it is not asked late.
	expectHooks(t, relay, "prompt-submit/a", "stop/a")
	if last := relay.lastParams(); last["replayed"] != true || last["uncertain"] != nil || last["missed_before"] != nil {
		t.Fatalf("replay markers = %v", last)
	}
	runClaudeHookReplay(relay.addr)
	expectHooks(t, relay, "prompt-submit/a", "stop/a")
}

// TestHookSpoolKeepsEventsWhenRelayIsGone covers a refused connection.
func TestHookSpoolKeepsEventsWhenRelayIsGone(t *testing.T) {
	startHookTestRelay(t)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	listener.Close()
	runSpoolTestHook(t, addr, "stop", "a")
	names := hookSpoolFiles(spoolTestDir(addr))
	if len(names) != 1 {
		t.Fatalf("kept %v, want one event", names)
	}
	info, err := os.Stat(filepath.Join(spoolTestDir(addr), names[0]))
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("event file mode = %v, %v", info.Mode(), err)
	}
}

// TestHookSpoolLiveEventJoinsTheLine keeps a new event behind older ones.
func TestHookSpoolLiveEventJoinsTheLine(t *testing.T) {
	relay := startHookTestRelay(t)
	relay.setAnswer(answerError("queue_full"))
	runSpoolTestHook(t, relay.addr, "prompt-submit", "old")
	relay.setAnswer(answerOK)
	runSpoolTestHook(t, relay.addr, "stop", "new")
	expectHooks(t, relay, "prompt-submit/old", "prompt-submit/old", "stop/new")
}

// TestHookSpoolMarksUnansweredEvents lets the app tell a repeat from a first delivery.
func TestHookSpoolMarksUnansweredEvents(t *testing.T) {
	relay := startHookTestRelay(t)
	relay.setAnswer(func(map[string]any) string { return "" })
	runSpoolTestHook(t, relay.addr, "stop", "a")
	relay.setAnswer(answerConnected)
	runClaudeHookReplay(relay.addr)
	if last := relay.lastParams(); last["uncertain"] != true {
		t.Fatalf("an unanswered event must be marked: %v", last)
	}
}

// TestHookSpoolDropsRefusedEvents keeps a refused event from blocking the rest.
func TestHookSpoolDropsRefusedEvents(t *testing.T) {
	relay := startHookTestRelay(t)
	relay.setAnswer(answerError("remote_relay_surface_denied"))
	runSpoolTestHook(t, relay.addr, "stop", "a")
	if names := hookSpoolFiles(spoolTestDir(relay.addr)); len(names) != 0 {
		t.Fatalf("a refused event was kept: %v", names)
	}

	relay.setAnswer(answerError("queue_full"))
	runSpoolTestHook(t, relay.addr, "stop", "b")
	relay.setAnswer(answerError("remote_relay_surface_denied"))
	runClaudeHookReplay(relay.addr)
	if names := hookSpoolFiles(spoolTestDir(relay.addr)); len(names) != 0 {
		t.Fatalf("a refused replay was kept: %v", names)
	}
}

// TestHookSpoolReportsWhatItCouldNotKeep bounds the spool and counts the loss.
func TestHookSpoolReportsWhatItCouldNotKeep(t *testing.T) {
	relay := startHookTestRelay(t)
	dir := spoolTestDir(relay.addr)
	for index := 0; index < hookSpoolMaximumEvents+3; index++ {
		event := hookSpoolEvent{Params: map[string]any{
			"subcommand": "stop", "payload": fmt.Sprintf(`{"session_id":"%d"}`, index),
			"workspace_id": spoolTestWorkspace, "surface_id": spoolTestSurface,
		}}
		if err := writeHookSpoolEvent(dir, event); err != nil {
			t.Fatal(err)
		}
	}
	stale := filepath.Join(dir, fmt.Sprintf("%020d-stale.json", time.Now().Add(-2*hookSpoolMaximumAge).UnixNano()))
	if err := writeHookSpoolFile(stale, hookSpoolEvent{Params: map[string]any{"subcommand": "stop"}}); err != nil {
		t.Fatal(err)
	}
	relay.setAnswer(answerConnected)
	runClaudeHookReplay(relay.addr)
	hooks := relay.hooks()
	if len(hooks) != hookSpoolMaximumEvents || hooks[0] != "stop/3" {
		t.Fatalf("delivered %d events starting at %v", len(hooks), hooks[0])
	}
	relay.mu.Lock()
	defer relay.mu.Unlock()
	var reported []any
	for _, req := range relay.requests {
		if missed, ok := req["params"].(map[string]any)["missed_before"]; ok {
			reported = append(reported, missed)
		}
	}
	if len(reported) != 1 || reported[0] != float64(4) {
		t.Fatalf("missed_before = %v, want one report of 4", reported)
	}
}
