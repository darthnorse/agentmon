package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"

	"agentmon/agent/internal/conversation"
	claudecode "agentmon/agent/internal/conversation/claude"
)

// claudeInTerminal takes an id that Claude would refuse for a new one.
func claudeInTerminal(args []string) {
	c := newClaude(args)
	hook := func(event, mode string) {
		runHooks(filepath.Join(claudecode.Home(), "settings.json"), event, c.session, c.model, mode)
	}
	var said []string
	for _, record := range records(c.history) {
		if m, _ := record["message"].(message); m != nil {
			said = append(said, prompt(record["type"] == "user")+textOf(m["content"]))
		}
	}
	hook("SessionStart", "")
	inTerminal(args, said, func(text, reply string) {
		hook("UserPromptSubmit", c.mode)
		c.keep(message{"type": "user", "uuid": conversation.NewID(), "message": message{"role": "user", "content": text}})
		c.keep(message{"type": "assistant", "uuid": conversation.NewID(), "message": message{
			"id": "msg_" + conversation.NewID(), "role": "assistant", "model": c.model, "content": []any{message{"type": "text", "text": reply}},
		}})
		hook("Stop", c.mode)
	})
	hook("SessionEnd", "")
}

// codexInTerminal, like Codex, runs no hook before the first message, nor when it
// ends.
func codexInTerminal(args []string) {
	c := newCodex()
	thread := conversation.NewID()
	started := false
	if len(args) > 1 && args[0] == "resume" {
		thread = args[1]
	}
	c.open(thread)
	options := message{}
	for name, option := range map[string]string{"model": "-m", "approvalPolicy": "-a", "sandbox": "-s"} {
		if given := value(args, option); given != "" {
			options[name] = given
		}
	}
	c.settle(options)
	hook := func(event string) {
		runHooks(filepath.Join(codexHome(), "hooks.json"), event, c.thread, fmt.Sprint(c.settings["model"]), "default")
	}
	var said []string
	for _, record := range c.stored("item") {
		switch item := record["item"].(message); item["type"] {
		case "userMessage":
			said = append(said, prompt(true)+textOf(item["content"]))
		case "agentMessage":
			said = append(said, fmt.Sprint(item["text"]))
		}
	}
	inTerminal(args, said, func(text, reply string) {
		if !started {
			started = true
			hook("SessionStart")
		}
		hook("UserPromptSubmit")
		id := conversation.NewID()
		c.keep(message{"turnId": id, "item": userItem(message{"input": []any{message{"type": "text", "text": text}}})})
		c.keep(message{"turnId": id, "item": message{"type": "agentMessage", "id": "msg_" + id, "text": reply}})
		c.keep(message{"turn": turn(id, "completed")})
		hook("Stop")
	})
}

func prompt(user bool) string {
	if user {
		return "> "
	}
	return ""
}

func inTerminal(args, said []string, answer func(text, reply string)) {
	fmt.Println(strings.Join(slices.Concat([]string{strings.Join(args, " ")}, said), "\n"))
	eachLine(func(line []byte) {
		if text := string(line); strings.TrimSpace(text) != "" {
			reply := "You wrote: " + text
			answer(text, reply)
			fmt.Println(reply)
		}
	})
}

// runHooks runs what `agentmon-agent hooks install` has put in a settings file.
func runHooks(settings, event, id, model, mode string) {
	data, _ := os.ReadFile(settings)
	var s struct {
		Hooks map[string][]struct {
			Hooks []struct{ Command string }
		}
	}
	json.Unmarshal(data, &s)
	about := message{"hook_event_name": event, "session_id": id, "model": model}
	if mode != "" {
		about["permission_mode"] = mode
	}
	input, _ := json.Marshal(about)
	for _, group := range s.Hooks[event] {
		for _, hook := range group.Hooks {
			cmd := exec.Command("sh", "-c", hook.Command)
			cmd.Stdin = bytes.NewReader(input)
			cmd.Run()
		}
	}
}
