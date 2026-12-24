package tmux

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"agentmon/shared"
)

const conversationSocket = "agentmon-conversation-test"

// ownTmux gives a test a tmux server of its own, which has not started yet.
func ownTmux(t *testing.T) (home string) {
	t.Helper()
	requireTmux(t)
	home = t.TempDir()
	t.Setenv("HOME", home)
	kill := func() { exec.Command("tmux", "-L", conversationSocket, "kill-server").Run() }
	kill()
	t.Cleanup(kill)
	return home
}

func TestAConversationIsMarked(t *testing.T) {
	home := ownTmux(t)
	ctx := context.Background()
	for _, name := range []string{"talk-2", "talking"} {
		if err := CreateSession(ctx, ExecRunner, conversationSocket, name, home, "sleep 600"); err != nil {
			t.Fatal(err)
		}
	}
	mark := Mark{Agent: "claude", Socket: filepath.Join(home, "it's a", "1.sock")}
	if err := CreateConversation(ctx, ExecRunner, conversationSocket, "talk", home, "sleep 600", mark); err != nil {
		t.Fatal(err)
	}
	if err := CreateConversation(ctx, ExecRunner, conversationSocket, "talking", home, "sleep 600", mark); !errors.Is(err, ErrSessionExists) {
		t.Errorf("a name in use gives %v", err)
	}

	found, err := DiscoverDetailed(ctx, ExecRunner, DiscoverOpts{SocketName: conversationSocket})
	if err != nil || len(found.Sessions) != 3 {
		t.Fatalf("found %+v, %v", found, err)
	}
	want := map[string]Mark{}
	for _, session := range found.Sessions {
		pane := session.Windows[0].Panes[0]
		agent := ""
		if session.Name == "talk" {
			agent, want[pane.ID] = "claude", mark
		}
		if pane.Conversation != agent {
			t.Errorf("%s: conversation = %q, want %q", session.Name, pane.Conversation, agent)
		}
	}
	if !maps.Equal(found.Conversations, want) {
		t.Errorf("conversations = %v, want %v", found.Conversations, want)
	}
}

func TestCreateConversationArguments(t *testing.T) {
	var got []string
	mark := Mark{Agent: "codex", Socket: "/s/1.sock"}
	if err := CreateConversation(context.Background(), recordRunner(nil, nil, &got), "mysock", "talk", "/w", "run", mark); err != nil {
		t.Fatal(err)
	}
	want := []string{"-L", "mysock", "new-session", "-d", "-s", "talk", "-c", "/w", "--", "run",
		";", "set-option", "-p", "-t", "=talk:", "@agentmon_conversation", "codex",
		";", "set-option", "-p", "-t", "=talk:", "@agentmon_socket", "/s/1.sock"}
	if !slices.Equal(got, want) {
		t.Errorf("args = %q, want %q", got, want)
	}
}

func TestPanesOfATmuxWithoutTheMarks(t *testing.T) {
	run := fakeRunner(t, p("$1", "proj")+"\n", map[string]string{
		"$1": p("@1", "0", "main", "1", "%0", "zsh", "/srv", "1", "80", "24", "", "") + "\n",
	}, nil)
	found, err := DiscoverDetailed(context.Background(), run, DiscoverOpts{})
	if err != nil || found.Partial || len(found.Conversations) != 0 {
		t.Fatalf("found %+v, %v", found, err)
	}
	want := shared.Pane{ID: "%0", Command: "zsh", Cwd: "/srv", Width: 80, Height: 24}
	if got := found.Sessions[0].Windows[0].Panes[0]; got != want {
		t.Errorf("pane = %+v, want %+v", got, want)
	}
}

func TestLoginShellRunsAQuotedPath(t *testing.T) {
	folder := filepath.Join(t.TempDir(), `it's a "$HOME" folder`)
	if err := os.Mkdir(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	program := filepath.Join(folder, "program")
	if err := os.WriteFile(program, []byte("#!/bin/sh\nprintf '%s|' \"$@\"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"bash", "zsh"} {
		t.Run(name, func(t *testing.T) {
			shell, err := exec.LookPath(name)
			if err != nil {
				t.Skip(name + " is not installed")
			}
			cmd := exec.Command(shell, "-c", LoginShell(Quote(program, "it's", "", "a  b")))
			cmd.Env = []string{"HOME=" + t.TempDir(), "SHELL=" + shell, "PATH=/usr/bin:/bin"}
			// A system-wide profile may print a greeting before the command.
			if out, err := cmd.Output(); err != nil || !strings.HasSuffix("\n"+string(out), "\nit's||a  b|") {
				t.Errorf("got %q, %v", out, err)
			}
		})
	}
}

func TestDefaultShell(t *testing.T) {
	home := ownTmux(t)
	ctx := context.Background()
	if err := os.WriteFile(filepath.Join(home, ".tmux.conf"), []byte("set -g default-shell /bin/sh\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if shell, err := DefaultShell(ctx, ExecRunner, conversationSocket); err != nil || shell != "/bin/sh" {
		t.Errorf("without a server: %q, %v", shell, err)
	}
	if err := CreateSession(ctx, ExecRunner, conversationSocket, "s", home, "sleep 600"); err != nil {
		t.Fatal(err)
	}
	if out, err := ExecRunner(ctx, "-L", conversationSocket, "set-option", "-g", "default-shell", "/bin/bash"); err != nil {
		t.Fatalf("%v: %s", err, out)
	}
	if shell, err := DefaultShell(ctx, ExecRunner, conversationSocket); err != nil || shell != "/bin/bash" {
		t.Errorf("with a server: %q, %v", shell, err)
	}
}

func TestRespawnKeepsThePane(t *testing.T) {
	home := ownTmux(t)
	ctx := context.Background()
	folder := filepath.Join(home, "it's a folder")
	if err := os.Mkdir(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"talk", "talking"} {
		if err := CreateSession(ctx, ExecRunner, conversationSocket, name, home, "sleep 600"); err != nil {
			t.Fatal(err)
		}
	}
	panes := func() (list string, marks map[string]Mark) {
		t.Helper()
		found, err := DiscoverDetailed(ctx, ExecRunner, DiscoverOpts{SocketName: conversationSocket})
		if err != nil {
			t.Fatal(err)
		}
		for _, session := range found.Sessions {
			list += session.Name + session.Windows[0].Panes[0].ID + "\n"
		}
		return list, found.Conversations
	}
	started := func(pane string) string {
		t.Helper()
		out, err := ExecRunner(ctx, "-L", conversationSocket, "display-message", "-p", "-t", pane, "#{pane_start_command} in #{pane_start_path}")
		if err != nil {
			t.Fatal(err)
		}
		return strings.ReplaceAll(strings.TrimSpace(string(out)), `"`, "")
	}
	before, _ := panes()
	for _, mark := range []*Mark{{Agent: "claude", Socket: "/s/1.sock"}, {Agent: "claude", Socket: "/s/2.sock"}, nil, nil} {
		if err := Respawn(ctx, ExecRunner, conversationSocket, "%0", folder, "sleep 601", mark); err != nil {
			t.Fatal(err)
		}
		want := map[string]Mark{}
		if mark != nil {
			want["%0"] = *mark
		}
		if now, marks := panes(); now != before || !maps.Equal(marks, want) {
			t.Errorf("panes are %s with %v, want %s with %v", now, marks, before, want)
		}
		if got := started("%0"); got != "sleep 601 in "+folder {
			t.Errorf("%%0 runs %s", got)
		}
		if got := started("%1"); got != "sleep 600 in "+home {
			t.Errorf("the other pane runs %s", got)
		}
	}
	if err := Respawn(ctx, ExecRunner, conversationSocket, "%9", folder, "sleep 601", nil); err == nil {
		t.Error("a pane that is not there gives no error")
	}
}

func TestFoldersThatTmuxWouldChange(t *testing.T) {
	home := ownTmux(t)
	ctx := context.Background()
	mark := Mark{Agent: "claude", Socket: "/s/1.sock"}
	for _, name := range []string{"C#Projects", "a##b", "#{pane_id}", "#[bold]", "##[bold]", "semi;", "dbl;;", `back\;`, "#;"} {
		folder, session := filepath.Join(home, name), fmt.Sprintf("s%x", name)
		if err := os.Mkdir(folder, 0o755); err != nil {
			t.Fatal(err)
		}
		for how, start := range map[string]func(string) error{
			"CreateSession": func(command string) error {
				return CreateSession(ctx, ExecRunner, conversationSocket, session, folder, command)
			},
			"CreateConversation": func(command string) error {
				return CreateConversation(ctx, ExecRunner, conversationSocket, session+"-talk", folder, command, mark)
			},
			"Respawn": func(command string) error {
				if err := CreateSession(ctx, ExecRunner, conversationSocket, session+"-again", home, "sleep 600"); err != nil {
					return err
				}
				return Respawn(ctx, ExecRunner, conversationSocket, "="+session+"-again:", folder, command, nil)
			},
		} {
			file := folder + "." + how
			if err := start("pwd >" + Quote(file) + "; sleep 601"); err != nil {
				t.Errorf("%s in %s: %v", how, name, err)
				continue
			}
			var got []byte
			for deadline := time.Now().Add(5 * time.Second); len(got) == 0 && time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
				got, _ = os.ReadFile(file)
			}
			if filepath.Base(strings.TrimSpace(string(got))) != name {
				t.Errorf("%s started in %q, want %q", how, got, folder)
			}
		}
	}
}

func TestPaneProcesses(t *testing.T) {
	home := ownTmux(t)
	ctx := context.Background()
	for _, name := range []string{"s", "other"} {
		if err := CreateSession(ctx, ExecRunner, conversationSocket, name, home, "sleep 600 & sleep 601 & echo $! $$ >"+name+"; wait"); err != nil {
			t.Fatal(err)
		}
	}
	var last, shell int
	for deadline := time.Now().Add(10 * time.Second); shell == 0 && time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		data, _ := os.ReadFile(filepath.Join(home, "s"))
		fmt.Sscan(string(data), &last, &shell)
	}
	got, err := PaneProcesses(ctx, ExecRunner, conversationSocket, "%0")
	if err != nil || len(got) != 3 || !slices.Contains(got, last) || !slices.Contains(got, shell) {
		t.Errorf("got %v, %v, want three with %d and %d", got, err, last, shell)
	}
	if got, err := PaneProcesses(ctx, ExecRunner, conversationSocket, "%9"); err == nil {
		t.Errorf("a pane that is not there gives %v", got)
	}
}
