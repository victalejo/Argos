package backend

import (
	"context"
	"errors"
	"strings"
	"testing"
)

type fake struct{ last Request }

func (f *fake) Do(_ context.Context, q Request) (Response, error) {
	f.last = q
	switch q.Op {
	case "boom":
		return Response{}, errors.New("kaput")
	case "agent_read":
		return Response{}, ErrNoAgent
	}
	return Response{Transcript: "ok " + q.Project}, nil
}

// Remote → ssh → Serve(Local) round trip, with ssh replaced by a direct call.
func TestRemoteRoundTrip(t *testing.T) {
	f := &fake{}
	var gotArgs []string
	r := &Remote{Target: "victor@100.64.0.1", KeyFile: "/k", KnownHosts: "/kh",
		Exec: func(ctx context.Context, args []string, stdin []byte) ([]byte, error) {
			gotArgs = args
			return Serve(ctx, f, stdin), nil
		}}
	resp, err := r.Do(context.Background(), Request{Op: "projects", Project: "pamela ñ"})
	if err != nil || resp.Transcript != "ok pamela ñ" || f.last.Project != "pamela ñ" {
		t.Fatalf("%+v %v", resp, err)
	}
	joined := strings.Join(gotArgs, " ")
	for _, want := range []string{"StrictHostKeyChecking=yes", "UserKnownHostsFile=/kh", "IdentitiesOnly=yes", "BatchMode=yes", "victor@100.64.0.1 argosd-rpc"} {
		if !strings.Contains(joined, want) {
			t.Errorf("ssh args lack %q: %s", want, joined)
		}
	}
	if _, err := r.Do(context.Background(), Request{Op: "boom"}); err == nil || err.Error() != "kaput" {
		t.Fatalf("remote error: %v", err)
	}
	if _, err := r.Do(context.Background(), Request{Op: "agent_read"}); !errors.Is(err, ErrNoAgent) {
		t.Fatalf("no-agent: %v", err)
	}
}

func TestServeRejectsGarbage(t *testing.T) {
	out := string(Serve(context.Background(), &fake{}, []byte("rm -rf /")))
	if !strings.Contains(out, "bad request") {
		t.Fatal(out)
	}
}
