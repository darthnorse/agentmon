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
