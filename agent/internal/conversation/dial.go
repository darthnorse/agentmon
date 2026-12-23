package conversation

import (
	"context"
	"net"

	"github.com/gorilla/websocket"
)

// Dial connects to the conversation on a socket. Its first message is the
// state with the latest items.
func Dial(ctx context.Context, path string) (*websocket.Conn, error) {
	dialer := websocket.Dialer{
		NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return new(net.Dialer).DialContext(ctx, "unix", path)
		},
	}
	conn, _, err := dialer.DialContext(ctx, "ws://conversation/", nil)
	return conn, err
}
