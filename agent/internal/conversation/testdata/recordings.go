// Package testdata holds the recordings that agentmon-standin plays, so that
// it finds them without this repository.
package testdata

import "embed"

//go:embed */*.ndjson
var Recordings embed.FS
