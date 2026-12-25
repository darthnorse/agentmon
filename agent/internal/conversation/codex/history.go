package codex

import (
	"encoding/json"
	"slices"
	"strings"
	"time"

	"agentmon/agent/internal/conversation"
)

// open begins a thread, or resumes one and gives its history to the
// conversation. With shown, that has the thread's items already.
func (r *run) open(s conversation.Start, resume, shown bool, patience time.Duration) error {
	err := r.call(patience, patience, "initialize", map[string]any{
		"clientInfo":   map[string]any{"name": "agentmon", "title": "AgentMon", "version": "1"},
		"capabilities": map[string]any{"experimentalApi": true},
	}, func(json.RawMessage) {})
	if err != nil {
		return err
	}
	if err := r.process.Write(patience, map[string]any{"method": "initialized"}); err != nil {
		return err
	}

	history, err := r.openThread(s, resume, patience, patience)
	if err != nil {
		return err
	}
	r.c.Update(func(state *conversation.State) { state.ID = r.thread })
	if resume {
		turns, err := r.history(history == "paginated", patience)
		if err != nil {
			return err
		}
		items := past(turns)
		if shown && history != "paginated" {
			// The replies have other ids here than they had live.
			items = slices.DeleteFunc(items, func(item conversation.Item) bool { return item.Kind != "user" })
		}
		r.c.Restore(items)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.Reason != "" {
		return errNoAnswer
	}
	r.Opened = true
	if r.turn == "" {
		r.c.SetStatus(conversation.StatusIdle)
	}
	return nil
}

// openThread returns how Codex keeps the thread's history.
func (r *run) openThread(s conversation.Start, resume bool, toWrite, toAnswer time.Duration) (history string, err error) {
	// Otherwise the host's settings can let a model approve requests.
	params := map[string]any{"approvalsReviewer": "user"}
	if s.Model != "" {
		params["model"] = s.Model
	}
	if s.Effort != "" {
		params["config"] = map[string]any{effortSetting: s.Effort}
	}
	if policy, sandbox, ok := startMode(s.Mode); ok {
		params["approvalPolicy"], params["sandbox"] = policy, sandbox
	}
	method := "thread/start"
	if resume {
		method, params["threadId"], params["excludeTurns"] = "thread/resume", s.ID, true
	} else {
		params["cwd"] = s.Folder
	}
	err = r.call(toWrite, toAnswer, method, params, func(result json.RawMessage) {
		var now struct {
			reported
			Thread struct {
				ID      string `json:"id"`
				History string `json:"historyMode"`
			} `json:"thread"`
		}
		json.Unmarshal(result, &now)
		r.thread, history = now.Thread.ID, now.Thread.History
		before := r.unplanned
		r.settled(now.reported)
		if s.Mode == plansOnly {
			if before != "" {
				r.choose(before)
			}
			r.choose(plansOnly)
		} else if s.Mode != "" && r.plans {
			r.plans = false
			r.showMode()
		}
		if resume && now.Folder != "" {
			r.c.Update(func(state *conversation.State) { state.Folder = now.Folder })
		}
		r.recorded = resume
	})
	return history, err
}

// askWhatCanBeChosen does not wait for the answers. If it fails Codex has ended,
// and the user is told why.
func (r *run) askWhatCanBeChosen(folder string, patience time.Duration) {
	r.post(patience, "model/list", map[string]any{}, func(result json.RawMessage, _ error) {
		var list struct {
			Data []struct {
				ID     string `json:"model"`
				Name   string `json:"displayName"`
				Detail string `json:"description"`
				Hidden bool   `json:"hidden"`
				Levels []struct {
					Effort string `json:"reasoningEffort"`
				} `json:"supportedReasoningEfforts"`
			} `json:"data"`
		}
		json.Unmarshal(result, &list)
		r.c.Update(func(state *conversation.State) {
			state.Models = nil
			for _, m := range list.Data {
				if m.Hidden {
					continue
				}
				model := conversation.Model{ID: m.ID, Name: m.Name, Detail: m.Detail}
				for _, level := range m.Levels {
					// These two do more than think harder.
					if level.Effort != "ultra" && level.Effort != "persistent" {
						model.Efforts = append(model.Efforts, level.Effort)
					}
				}
				state.Models = append(state.Models, model)
			}
		})
	})
	r.post(patience, "skills/list", map[string]any{"cwds": []string{folder}}, func(result json.RawMessage, _ error) {
		var list struct {
			Data []struct {
				Skills []struct {
					Name    string `json:"name"`
					Path    string `json:"path"`
					Detail  string `json:"description"`
					Short   string `json:"shortDescription"`
					Enabled bool   `json:"enabled"`
				} `json:"skills"`
			} `json:"data"`
		}
		json.Unmarshal(result, &list)
		r.c.Update(func(state *conversation.State) {
			state.Commands = []conversation.Command{{Name: "clear", Detail: "Start over with an empty context"}}
			for _, folder := range list.Data {
				for _, s := range folder.Skills {
					if !s.Enabled {
						continue
					}
					if s.Short != "" {
						s.Detail = s.Short
					}
					r.skills[s.Name] = s.Path
					state.Commands = append(state.Commands, conversation.Command{Name: s.Name, Detail: s.Detail})
				}
			}
		})
	})
}

// readLimits gets no answer with an API key.
func (r *run) readLimits(patience time.Duration) {
	r.post(patience, "account/rateLimits/read", map[string]any{}, func(result json.RawMessage, _ error) {
		var p params
		json.Unmarshal(result, &p)
		r.limited(p.Limits)
	})
}

type pastTurn struct {
	turn
	Items []item `json:"items"`
}

// history reads the turns of the thread. Codex keeps a thread in one of two
// ways, and gives each in its own way only.
func (r *run) history(inPages bool, patience time.Duration) (turns []pastTurn, err error) {
	if !inPages {
		var answer struct {
			Thread struct {
				Turns []pastTurn `json:"turns"`
			} `json:"thread"`
		}
		err := r.call(patience, patience, "thread/read", map[string]any{"threadId": r.thread, "includeTurns": true}, func(result json.RawMessage) {
			json.Unmarshal(result, &answer)
		})
		return answer.Thread.Turns, err
	}
	turns, err = pages[pastTurn](r, "thread/turns/list", map[string]any{"itemsView": "notLoaded"}, patience)
	if err != nil {
		return nil, err
	}
	type row struct {
		Turn string `json:"turnId"`
		Item item   `json:"item"`
	}
	rows, err := pages[row](r, "thread/items/list", map[string]any{}, patience)
	if err != nil {
		return nil, err
	}
	at := map[string]int{}
	for i, t := range turns {
		at[t.ID] = i
	}
	for _, row := range rows {
		i, known := at[row.Turn]
		if !known {
			i = len(turns)
			at[row.Turn] = i
			turns = append(turns, pastTurn{})
		}
		turns[i].Items = append(turns[i].Items, row.Item)
	}
	return turns, nil
}

func pages[T any](r *run, method string, params map[string]any, patience time.Duration) (all []T, err error) {
	params["threadId"], params["sortDirection"], params["limit"] = r.thread, "asc", 100
	for {
		var page struct {
			Data []T    `json:"data"`
			Next string `json:"nextCursor"`
		}
		err := r.call(patience, patience, method, params, func(result json.RawMessage) { json.Unmarshal(result, &page) })
		if err != nil {
			return nil, err
		}
		all = append(all, page.Data...)
		if page.Next == "" {
			return all, nil
		}
		params["cursor"] = page.Next
	}
}

// past puts turns into items, in the way that run does with a running one.
func past(turns []pastTurn) (out []conversation.Item) {
	s := newItems(conversation.Collect(&out))
	for _, t := range turns {
		for _, i := range t.Items {
			switch {
			case i.asks(), i.Type == "plan" && strings.TrimSpace(i.Text) != "":
				s.steps.CloseGroup()
				s.put(conversation.Item{ID: conversation.CardID(i.ID), Kind: "text", Text: i.Text})
			case i.Type == "userMessage" && isCard(i.ClientID):
				if answers, found := strings.CutPrefix(textOf(i.Content), answersHeader); found {
					s.put(conversation.Item{ID: i.ClientID, Kind: "text", Text: answers})
				}
			default:
				s.completed(t.ID, i)
			}
		}
		switch {
		case t.Status == "failed":
			s.notice(noticeID(t.turn), failure(t.turn), "terminal")
		case t.Status == "interrupted" && t.Completed != 0:
			s.notice(noticeID(t.turn), "Stopped", "")
		}
		s.steps.CloseGroup()
	}
	s.steps.EndAll()
	return out
}
