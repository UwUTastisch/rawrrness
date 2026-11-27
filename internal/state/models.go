package state

import (
	"encoding/json"
	"fmt"
	"net/http"
	"sort"
	"time"

	"rawrrness/internal/attr"
)

// Model is one model a server on the host offers.
type Model struct {
	Ref string // what opencode and rawrr call it: llm-7000/qwen3-coder
	ID  string // what the server calls it
}

// Models asks every model server in LLM_PORTS for its models (GET /v1/models), the same way
// sessions do at start. Servers that don't answer are reported, the others still listed.
func Models(ports []int) ([]Model, []error) {
	client := http.Client{Timeout: 3 * time.Second}
	var out []Model
	var errs []error
	for _, port := range ports {
		ids, err := serverModels(client, port)
		if err != nil {
			errs = append(errs, fmt.Errorf("model server on port %d: %w", port, err))
			continue
		}
		for _, id := range ids {
			out = append(out, Model{Ref: attr.ModelRef(port, id), ID: id})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Ref < out[j].Ref })
	return out, errs
}

func serverModels(client http.Client, port int) ([]string, error) {
	resp, err := client.Get(fmt.Sprintf("http://127.0.0.1:%d/v1/models", port))
	if err != nil {
		return nil, fmt.Errorf("not reachable (is the tunnel up?)")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("answered %s", resp.Status)
	}
	var body struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return nil, fmt.Errorf("not an OpenAI-style model list: %v", err)
	}
	var ids []string
	for _, m := range body.Data {
		if m.ID != "" {
			ids = append(ids, m.ID)
		}
	}
	return ids, nil
}
