package conversation

import (
	"context"
	"net"
	"time"

	"github.com/gorilla/websocket"
)

// handshakeTimeout is needed because a cancelled context does not end a
// handshake with a program that hangs. It is a variable for the tests.
var handshakeTimeout = 5 * time.Second

// Dial connects to the conversation on a socket. Its first message is the
// state with the latest items.
func Dial(ctx context.Context, path string) (*websocket.Conn, error) {
	dialer := websocket.Dialer{
		HandshakeTimeout: handshakeTimeout,
		NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return new(net.Dialer).DialContext(ctx, "unix", path)
		},
	}
	conn, _, err := dialer.DialContext(ctx, "ws://conversation/", nil)
	return conn, err
}

// Quit tells the conversation on a socket to close its program, and returns what
// to start another one with. The error is a Refusal if the program goes on.
func Quit(ctx context.Context, path string, stop bool) (Start, error) {
	conn, err := Dial(ctx, path)
	if err != nil {
		return Start{}, err
	}
	defer conn.Close()
	defer context.AfterFunc(ctx, func() { conn.Close() })()
	if err := conn.WriteJSON(FromApp{T: "quit", Stop: stop}); err != nil {
		return Start{}, err
	}
	for {
		var m struct {
			T      string `json:"t"`
			Reason string `json:"reason"`
			Start
		}
		if err := conn.ReadJSON(&m); err != nil {
			return Start{}, err
		}
		switch m.T {
		case "quit":
			return m.Start, nil
		case "refused":
			return Start{}, Refusal(m.Reason)
		}
	}
}
